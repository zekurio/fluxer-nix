# Import the same file on both hosts. Supply the same WireGuard public keys
# on both machines and install the matching private key on each.
{
  domain,
  primaryEndpoint,
  primaryKey,
  secondaryKey,
  privateKeyFile,
  cookieFile,
  secretDir,
}:
let
  primary = "10.77.0.1";
  secondary = "10.77.0.2";
  shared = name: {
    services.fluxer = {
      inherit domain;
      listenAddress = if name == "primary" then primary else secondary;
      secrets.FLUXER_ERLANG_COOKIE = cookieFile;
      tunnel.wireguard = {
        enable = true;
        inherit name privateKeyFile;
        hosts = {
          primary = {
            address = primary;
            publicKey = primaryKey;
            endpoint = primaryEndpoint;
          };
          secondary = {
            address = secondary;
            publicKey = secondaryKey;
          };
        };
      };
      gateway.cluster = {
        enable = true;
        peers = [
          primary
          secondary
        ];
        openFirewall = true;
      };
    };
  };
in
{
  primary = {
    imports = [ (shared "primary") ];
    services.fluxer = {
      enable = true;
      edge.openFirewall = true;
      livekit.enable = false;
      backingServices.clients = [ secondary ];
      worker.enable = false;
      push.enable = false;
      mediaProxy.enable = false;
      endpoints = {
        mediaProxy = "http://${secondary}:8083";
        gateway = [
          "http://${primary}:8081"
          "http://${secondary}:8081"
        ];
      };
    };
    networking.firewall.interfaces.wg-fluxer.allowedTCPPorts = [ 8080 ];
  };

  secondary = { lib, ... }: {
    imports = [ (shared "secondary") ];
    services.fluxer = {
      gateway.enable = true;
      worker.enable = true;
      mediaProxy.enable = true;
      push.enable = true;
      # Provision these files from the primary. Keep setup and ActivityPub
      # keys on the primary, where the API and unfurl service use them.
      secrets = lib.genAttrs [
        "FLUXER_ADDRESS_HASH_SECRET"
        "FLUXER_ADMIN_OAUTH_CLIENT_SECRET"
        "FLUXER_ADMIN_SECRET_KEY_BASE"
        "FLUXER_CONNECTION_INITIATION_SECRET"
        "FLUXER_GATEWAY_RPC_AUTH_TOKEN"
        "FLUXER_MEDIA_PROXY_SECRET_KEY"
        "FLUXER_MEDIA_PROXY_UPLOAD_RELAY_SECRET_BASE64"
        "FLUXER_NATS_AUTH_TOKEN"
        "FLUXER_POSTGRES_PASSWORD"
        "FLUXER_PROFILE_PSEUDONYM_SECRET"
        "FLUXER_S3_SECRET_ACCESS_KEY"
        "FLUXER_SEARCH_API_KEY"
        "FLUXER_SUDO_MODE_SECRET"
        "FLUXER_VAPID_PRIVATE_KEY"
        "FLUXER_VAPID_PUBLIC_KEY"
      ] (key: "${secretDir}/${key}");
      postgres.host = primary;
      valkey = {
        url = "redis://${primary}:6379/0";
        passwordFile = "${secretDir}/FLUXER_KV_PASSWORD";
      };
      nats.url = "nats://${primary}:4222";
      search.url = "http://${primary}:7700";
      s3.endpoint = "http://${primary}:8333";
      endpoints.api = "http://${primary}:8080";
    };
    networking.firewall.interfaces.wg-fluxer.allowedTCPPorts = [
      8081
      8083
    ];
  };
}
