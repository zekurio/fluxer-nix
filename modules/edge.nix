# The public entry point: Caddy with the routes of upstream's edge Caddyfile.
# It also serves the static assets, which upstream runs as a second Caddy.
{
  config,
  lib,
  fluxerPackages,
  ...
}:

let
  inherit (lib)
    literalExpression
    mkIf
    mkOption
    types
    ;

  cfg = config.services.fluxer;
  inherit (cfg) edge;
  base = cfg.admin.basePath;

  proxy = targets: "import fluxer_upstream ${lib.concatStringsSep " " (lib.toList targets)}";
in
{
  options.services.fluxer = {
    edge = {
      enable = mkOption {
        type = types.bool;
        default = cfg.enable;
        defaultText = literalExpression "config.services.fluxer.enable";
        description = ''
          Serve the instance on services.fluxer.domain with Caddy, which gets
          its certificate itself. To use another reverse proxy, turn this off
          and copy the routes from this module.
        '';
      };
      staticPackage = mkOption {
        type = types.package;
        default = fluxerPackages.fluxer-static;
        defaultText = literalExpression "fluxer-nix.packages.\${system}.fluxer-static";
        description = "The static assets to serve.";
      };
      trustedProxies = mkOption {
        type = types.listOf types.str;
        default = [ "private_ranges" ];
        description = "Proxy ranges trusted by Caddy for client IPs. Use an empty list for a directly connected edge. Applies to all Caddy sites.";
      };
      openFirewall = mkOption {
        type = types.bool;
        default = false;
        description = "Open TCP ports 80 and 443, and UDP port 443 for HTTP/3.";
      };
    };

    endpoints = {
      gateway = mkOption {
        type = types.coercedTo types.str lib.singleton (types.nonEmptyListOf types.str);
        default = "http://${cfg.localAddress}:${toString cfg.gateway.port}";
        defaultText = lib.literalMD "`services.fluxer.gateway.port` on `services.fluxer.listenAddress`, or on loopback for a wildcard address";
        example = [
          "http://10.0.0.2:8081"
          "http://10.0.0.3:8081"
        ];
        description = "Where the edge reaches the gateway. With several, it spreads connections over them.";
      };
      admin = mkOption {
        type = types.str;
        default = "http://${cfg.localAddress}:${toString cfg.admin.port}";
        defaultText = lib.literalMD "`services.fluxer.admin.port` on `services.fluxer.listenAddress`, or on loopback for a wildcard address";
        description = "Where the edge reaches the admin panel.";
      };
      appProxy = mkOption {
        type = types.str;
        default = "http://${cfg.localAddress}:${toString cfg.appProxy.port}";
        defaultText = lib.literalMD "`services.fluxer.appProxy.port` on `services.fluxer.listenAddress`, or on loopback for a wildcard address";
        description = "Where the edge reaches the web app.";
      };
      livekit = mkOption {
        type = types.nullOr types.str;
        default = if cfg.livekit.enable then "http://127.0.0.1:${toString cfg.livekit.port}" else null;
        defaultText = literalExpression "LiveKit on this host, if it runs here";
        description = "Where the edge sends /livekit. Null serves no such path.";
      };
    };
  };

  config = mkIf edge.enable {
    assertions = [
      {
        assertion = cfg.domain != null;
        message = "services.fluxer.edge needs services.fluxer.domain.";
      }
      {
        assertion = builtins.match "/[a-zA-Z0-9_~-]+(/[a-zA-Z0-9_~-]+)*" base != null;
        message = "services.fluxer.admin.basePath must start with / and have no trailing slash.";
      }
    ];

    # The edge sets X-Forwarded-For, so the services trust it.
    services.fluxer.settings.FLUXER_TRUST_CLIENT_IP_HEADER = lib.mkDefault true;

    services.caddy = {
      enable = true;
      globalConfig = lib.optionalString (edge.trustedProxies != [ ]) ''
        servers {
          trusted_proxies static ${lib.concatStringsSep " " edge.trustedProxies}
          trusted_proxies_strict
        }
      '';
      extraConfig = ''
        (fluxer_upstream) {
          reverse_proxy {args[:]} {
            # Tries another upstream, or the same one again, if it cannot connect.
            lb_try_duration 5s
            stream_close_delay 5m
            header_up X-Forwarded-For {client_ip}
            header_up X-Real-IP {client_ip}
            header_up -Forwarded
          }
        }
      '';
      virtualHosts = mkIf (cfg.domain != null) {
        ${cfg.domain}.extraConfig = ''
          encode zstd gzip

          # Match before handle_path strips the public prefix. Caddy otherwise
          # sorts literal paths ahead of named matchers.
          route {
            @internal {
              path_regexp (?i)^/+(api(/+(\.|v[0-9]+))*/+(_|internal(/|$)|test(/|$))|media/+_|gateway/+_)
              not path_regexp (?i)^/+api(/+(\.|v[0-9]+))*/+_health$
            }
            respond @internal 404

            @hidden {
              path */.*
              not path /.well-known/* /api/* /media/*
            }
            respond @hidden 404

            @licenses path /LICENSE /THIRD_PARTY_LICENSES.md
            handle @licenses {
              root * ${edge.staticPackage}
              header Content-Type "text/plain; charset=utf-8"
              file_server
            }

            handle /_health {
              header Cache-Control no-store
              respond "OK" 200
            }

            handle_path /api/* {
              ${proxy cfg.endpoints.api}
            }

            handle /gateway {
              rewrite * /
              ${proxy cfg.endpoints.gateway}
            }

            handle_path /gateway/* {
              ${proxy cfg.endpoints.gateway}
            }

            handle_path /media/* {
              ${proxy cfg.endpoints.mediaProxy}
            }

            ${lib.optionalString (cfg.endpoints.livekit != null) ''
              handle_path /livekit/* {
                ${proxy cfg.endpoints.livekit}
              }
            ''}

            handle ${base} {
              rewrite * /
              ${proxy cfg.endpoints.admin}
            }

            handle_path ${base}/* {
              ${proxy cfg.endpoints.admin}
            }

            # Upstream's static Caddyfile.
            @staticAssets path /web/* /emoji/* /libs/* /avatars/* /badges/* /desktop/*
            handle @staticAssets {
              root * ${edge.staticPackage}
              header {
                X-Content-Type-Options nosniff
                Referrer-Policy strict-origin-when-cross-origin
                X-Frame-Options DENY
                Permissions-Policy "accelerometer=(), camera=(), geolocation=(), gyroscope=(), magnetometer=(), microphone=(), payment=(), usb=()"
                Access-Control-Allow-Origin *
                Cache-Control "public, max-age=3600, must-revalidate"
                -Server
              }
              @hashedBadges path_regexp ^/badges/[0-9a-f]{16}\.(webp|png)$
              header @hashedBadges {
                defer
                Cache-Control "public, max-age=31536000, immutable"
              }
              file_server
            }

            handle /.well-known/fluxer {
              ${proxy cfg.endpoints.api}
            }

            handle /.well-known/webfinger {
              ${proxy cfg.endpoints.api}
            }

            handle {
              ${proxy cfg.endpoints.appProxy}
            }
          }
        '';
      };
    };

    networking.firewall = mkIf edge.openFirewall {
      allowedTCPPorts = [
        80
        443
      ];
      allowedUDPPorts = [ 443 ];
    };
  };
}
