# The native supervisor owns the filesystem layout upstream. On NixOS make
# initialization a prerequisite of every process that touches the objects.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.fluxer;
  inherit (lib) mkOption types;
  filesystem = cfg.storage.backend == "filesystem";
  consumers = lib.filter (name: cfg.${name}.enable) [
    "api"
    "worker"
    "mediaProxy"
  ];
  root = "/var/lib/fluxer-objects";
in
{
  options.services.fluxer = {
    storage.backend = mkOption {
      type = types.enum [
        "s3"
        "filesystem"
      ];
      default = "s3";
      description = ''
        Store objects in S3, or in /var/lib/fluxer-objects on one host.
        Changing this option does not copy data between backends.
      '';
    };
    storage.uploadsTtl = mkOption {
      type = types.strMatching "off|[0-9]+[mhdwMy]";
      default = "1d";
      description = "Lifetime of unattached filesystem uploads, or off to keep them.";
    };
    kvMode = mkOption {
      type = types.enum [
        "standalone"
        "cluster"
        "postgres"
      ];
      default = "standalone";
      description = ''
        Use Valkey, an external Redis cluster, or the main PostgreSQL database
        for key-value data. Changing modes does not migrate existing keys.
      '';
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = filesystem -> !cfg.s3.seaweedfs.enable && cfg.s3.publicEndpoint == null;
          message = "services.fluxer.storage.backend = filesystem cannot use SeaweedFS or an S3 public endpoint.";
        }
        {
          assertion = cfg.kvMode != "postgres" || cfg.settings.FLUXER_DATABASE_BACKEND == "postgres";
          message = "services.fluxer.kvMode = postgres requires the PostgreSQL database backend.";
        }
        {
          assertion = cfg.kvMode == "standalone" || !cfg.valkey.createLocally;
          message = "services.fluxer.valkey.createLocally requires kvMode = standalone.";
        }
        {
          assertion =
            cfg.kvMode != "postgres"
            || (
              cfg.valkey.passwordFile == null && !(cfg.secrets ? FLUXER_KV_URL) && !(cfg.settings ? FLUXER_KV_URL)
            );
          message = "Remove services.fluxer.valkey.passwordFile and FLUXER_KV_URL for kvMode = postgres.";
        }
      ];
      services.fluxer.settings.FLUXER_KV_MODE = lib.mkDefault cfg.kvMode;
    }
    (lib.mkIf filesystem {
      services.fluxer.settings = lib.mapAttrs (_: lib.mkDefault) {
        FLUXER_STORAGE_BACKEND = "filesystem";
        FLUXER_STORAGE_ROOT = root;
        FLUXER_STORAGE_UPLOADS_TTL = cfg.storage.uploadsTtl;
        FLUXER_MEDIA_PROXY_STORAGE_ROOT = root;
      };
      systemd.services = lib.mkIf (consumers != [ ]) (
        {
          fluxer-objects = {
            description = "Check Fluxer object storage layout";
            partOf = [ "fluxer.target" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              User = cfg.user;
              Group = cfg.group;
              Slice = "system-fluxer.slice";
              StateDirectory = "fluxer-objects";
              StateDirectoryMode = "0700";
              WorkingDirectory = root;
              UMask = "0077";
            };
            script = ''
              # Never stamp an existing object tree with a new layout version.
              if [ -z "$(ls -A)" ]; then
                echo '{"v":1}' > .layout
              fi
              if ! ${lib.getExe pkgs.jq} -e '.v == 1' .layout >/dev/null; then
                echo "Missing or incompatible Fluxer object layout in ${root}" >&2
                exit 1
              fi
              mkdir -p .meta .staging/{tmp,multipart,trash}
            '';
          };
        }
        //
          lib.genAttrs (map (n: if n == "mediaProxy" then "fluxer-media-proxy" else "fluxer-${n}") consumers)
            (_: {
              after = [ "fluxer-objects.service" ];
              requires = [ "fluxer-objects.service" ];
              serviceConfig.ReadWritePaths = [ root ];
              # Both upstream writers create setgid directories with mode 02770.
              serviceConfig.RestrictSUIDSGID = false;
            })
      );
    })
  ];
}
