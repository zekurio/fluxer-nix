# An instance on two hosts, over the module's WireGuard tunnel. The server
# shares its backing services and runs the API, a gateway and the edge; node2
# runs a second gateway, clustered with the first, and the instance's worker,
# against the server's backing services. node2 has no endpoint, as for a host
# behind NAT.
{ pkgs, module }:

let
  inherit (pkgs) lib;
  domain = "chat.example.test";
  client = import ./client.nix;
  keys = import (pkgs.path + "/nixos/tests/wireguard/snakeoil-keys.nix");
  tunnel = {
    server = {
      address = "10.77.0.1";
      key = keys.peer0;
    };
    node2 = {
      address = "10.77.0.2";
      key = keys.peer1;
    };
  };
  ip = name: tunnel.${name}.address;

  shared =
    role:
    { nodes, config, ... }:
    let
      example = import ../examples/two-hosts.nix {
        inherit domain;
        primaryKey = lib.trim keys.peer0.publicKey;
        secondaryKey = lib.trim keys.peer1.publicKey;
        primaryEndpoint = "${nodes.server.networking.primaryIPAddress}:51820";
        privateKeyFile = "/etc/fluxer/wireguard-key";
        cookieFile = "/etc/fluxer/FLUXER_ERLANG_COOKIE";
        secretDir = "/var/lib/fluxer-secrets";
      };
    in
    {
      imports = [
        module
        example.${role}
      ];
      environment.etc = {
        "fluxer/FLUXER_ERLANG_COOKIE" = {
          text = "cookie-shared-by-both-gateways";
          mode = "0400";
        };
        "fluxer/wireguard-key" = {
          text = tunnel.${config.networking.hostName}.key.privateKey;
          mode = "0400";
        };
      };
      environment.systemPackages = [ pkgs.curl ];
    };
in
pkgs.testers.runNixOSTest {
  name = "fluxer-multi-host";

  nodes.server =
    { ... }:
    {
      imports = [ (shared "primary") ];
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 8192;
      };

      environment.systemPackages = [ pkgs.nodejs_26 ];
      environment.etc."fluxer-client.mjs".source = ./client.mjs;
      services.caddy.globalConfig = lib.mkAfter "local_certs";
      networking.hosts."127.0.0.1" = [ domain ];
    };

  nodes.node2 =
    { ... }:
    {
      imports = [ (shared "secondary") ];
      virtualisation = {
        memorySize = 2560;
        cores = 2;
      };

      # Started by the test once the secrets are here.
      systemd.services =
        lib.genAttrs [ "fluxer-gateway" "fluxer-worker" "fluxer-kv-url" "fluxer-media-proxy" "fluxer-push" ]
          (_: {
            wantedBy = lib.mkForce [ ];
          });

    };

  testScript =
    { nodes, ... }:
    ''
      ips = {
          server: "${ip "server"}",
          node2: "${ip "node2"}",
      }
      server_ip = ips[server]

      start_all()

      with subtest("the hosts reach each other through the tunnel"):
          server.wait_for_unit("fluxer-api.service")
          node2.wait_for_unit("multi-user.target")
          node2.wait_until_succeeds(f"ping -c 1 -W 2 {server_ip}", timeout=60)
          server.succeed(f"ping -c 1 -W 2 {ips[node2]}")
          # The shared ports open on the tunnel only.
          rules = server.succeed("iptables -S nixos-fw | grep -F -- '--dport 6379'").splitlines()
          assert rules and all("-i wg-fluxer" in r and "${ip "node2"}/32" in r for r in rules), rules
          # Nothing is shared on the plain network.
          node2.fail("curl -s -o /dev/null --max-time 5 http://${nodes.server.networking.primaryIPAddress}:8333")

      with subtest("the server's backing services refuse clients without credentials"):
          node2.succeed(
              f"timeout 5 bash -c 'exec 3<>/dev/tcp/{server_ip}/4222; head -c 2048 <&3'"
              " | grep -F '\"auth_required\":true'"
          )
          node2.succeed(
              f"timeout 5 bash -c 'exec 3<>/dev/tcp/{server_ip}/6379; printf \"PING\\r\\n\" >&3; head -n 1 <&3'"
              " | grep -F NOAUTH"
          )
          # Only S3 is shared, not the SeaweedFS master.
          node2.succeed(f"curl -s -o /dev/null --max-time 5 http://{server_ip}:8333")
          node2.fail(f"curl -s -o /dev/null --max-time 5 http://{server_ip}:9333")

      with subtest("node2 gets the server's secrets"):
          node2.succeed("install -d -m 700 /var/lib/fluxer-secrets")
          for name in ${
            builtins.toJSON (
              lib.attrNames (
                lib.filterAttrs (
                  _: path: lib.hasPrefix "/var/lib/fluxer-secrets/" path
                ) nodes.node2.services.fluxer.secrets
              )
              ++ [ "FLUXER_KV_PASSWORD" ]
            )
          }:
              value = server.succeed(f"base64 -w0 /var/lib/fluxer-secrets/{name}").strip()
              node2.succeed(f"(umask 077; echo {value} | base64 -d >/var/lib/fluxer-secrets/{name})")
          node2.succeed("systemctl start fluxer-kv-url.service fluxer-gateway.service fluxer-worker.service fluxer-media-proxy.service fluxer-push.service")

      with subtest("the worker on node2 uses the server's backing services"):
          node2.wait_until_succeeds("journalctl -u fluxer-worker | grep 'Cron scheduler started'", timeout=300)
          node2.succeed("test \"$(systemctl show -P NRestarts fluxer-worker)\" = 0")

      with subtest("both gateways run"):
          for machine, ip in ips.items():
              machine.wait_for_unit("fluxer-gateway.service")
              machine.wait_until_succeeds(f"curl -fsS http://{ip}:8081/_health", timeout=300)

      with subtest("the gateways join each other"):
          for machine, other in [(server, node2), (node2, server)]:
              machine.wait_until_succeeds(
                  f"fluxer-gateway-ctl rpc erlang nodes | grep -F 'fluxer_gateway@{ips[other]}'",
                  timeout=120,
              )

              # A connected Erlang peer spends ten seconds in Joining before
              # it can own a guild. Wait for Fluxer membership on both sides.
              machine.wait_until_succeeds(
                  f"journalctl -u fluxer-gateway | grep -F 'peer fluxer_gateway@{ips[other]} is now up'",
                  timeout=90,
              )
              machine.wait_until_succeeds("fluxer-gateway-ctl rpc fluxer_gateway@app@health peek_readiness | grep 200")

      with subtest("distribution listens on the cluster address only"):
          for machine, ip in ips.items():
              machine.succeed(f"ss -Htln 'sport = :9100' | grep -q '{ip}:9100'")
              machine.fail("ss -Htln 'sport = :9100' | grep -Eq '(0\\.0\\.0\\.0|\\[::\\]|\\*):9100'")
              machine.fail("ss -Htln 'sport = :4369' | grep -q .")

      with subtest("both gateways deliver a message and the remote proxy handles the upload"):
          server.wait_for_unit("caddy.service")
          node2.wait_for_unit("fluxer-push.service")
          node2.wait_for_unit("fluxer-media-proxy.service")
          server.wait_until_succeeds(f"curl -fsS http://{ips[node2]}:8083/_health")
          server.succeed("${client "cluster"}")

      with subtest("the edge reaches the remaining gateway after a failure"):
          server.systemctl("stop fluxer-gateway.service")
          server.succeed("${client "failover"}")
          server.systemctl("start fluxer-gateway.service")
          node2.wait_until_succeeds(
              f"fluxer-gateway-ctl rpc erlang nodes | grep -F 'fluxer_gateway@{server_ip}'",
              timeout=120,
          )
    '';
}
