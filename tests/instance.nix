# A whole instance on one host, with generated secrets, checked through its
# health endpoints and the edge.
{
  pkgs,
  module,
  filesystem ? false,
}:
let
  client = import ./client.nix;
in

pkgs.testers.runNixOSTest {
  name = if filesystem then "fluxer-filesystem" else "fluxer-instance";

  nodes.server =
    { lib, ... }:
    {
      imports = [
        module
        ../examples/one-host.nix
      ];

      virtualisation = {
        memorySize = 6144;
        cores = 4;
        diskSize = 8192;
      };

      services.fluxer = {
        domain = lib.mkForce "chat.example.test";
        storage.backend = if filesystem then "filesystem" else "s3";
        kvMode = if filesystem then "postgres" else "standalone";
        # The test network has no STUN server.
        livekit.useExternalIP = false;
      };

      # No ACME in the test network: Caddy signs with its own CA.
      services.caddy.globalConfig = lib.mkAfter "local_certs";
      networking.hosts."127.0.0.1" = [ "chat.example.test" ];

      environment.etc."fluxer-client.mjs".source = ./client.mjs;
      environment.systemPackages = [
        pkgs.curl
        pkgs.nodejs_26
      ];
    };

  testScript =
    { nodes, ... }:
    let
      gateway = nodes.server.services.fluxer.gateway;
    in
    ''
      import json
      import re

      server.wait_for_unit("fluxer-secrets.service")
      server.succeed("test \"$(stat -c %a /var/lib/fluxer-secrets)\" = 700")

      with subtest("backing services"):
          storage_units = ${
            if filesystem then
              ''["fluxer-objects"]''
            else
              ''["redis-fluxer", "fluxer-seaweedfs", "fluxer-seaweedfs-init"]''
          }
          for unit in ["postgresql.service", "nats.service", "meilisearch.service", "livekit.service"] + [
              name + ".service" for name in storage_units
          ]:
              server.wait_for_unit(unit)

      def health(port, path="/_health"):
          server.wait_until_succeeds(f"curl -fsS http://127.0.0.1:{port}{path}", timeout=300)

      with subtest("internal services"):
          for name, port in [("gifs", 8091), ("messages", 8092), ("snowflakes", 8093),
                             ("unfurl", 8094), ("users", 8095)]:
              server.wait_for_unit(f"fluxer-{name}.service")
              health(port)

      with subtest("api and worker"):
          server.wait_for_unit("fluxer-api.service")
          health(8080)
          server.wait_for_unit("fluxer-worker.service")

      with subtest("gateway"):
          server.wait_for_unit("fluxer-gateway.service")
          health(8081, "/_health/ready")

      with subtest("media proxy, push, admin, web app"):
          server.wait_for_unit("fluxer-media-proxy.service")
          health(8083)
          server.wait_for_unit("fluxer-push.service")
          server.wait_for_unit("fluxer-admin.service")
          health(8084)
          server.wait_for_unit("fluxer-app-proxy.service")
          health(8085, "/_ready")

      with subtest("edge"):
          server.wait_for_unit("caddy.service")
          edge = "curl -fsSk --resolve chat.example.test:443:127.0.0.1 https://chat.example.test"
          server.wait_until_succeeds(f"{edge}/_health", timeout=120)
          server.succeed(f"{edge}/api/_health")
          server.succeed(f"{edge}/avatars/0.png -o /dev/null")
          server.succeed(f"{edge}/ -o /tmp/index.html")
          server.succeed("grep -qi '<html' /tmp/index.html")
          discovery = json.loads(server.succeed(f"{edge}/.well-known/fluxer"))
          assert discovery["endpoints"]["gateway"] == "wss://chat.example.test/gateway"
          assert discovery["features"]["voice_enabled"]
          assert discovery["version"] == "${nodes.server.services.fluxer.api.package.version}"
          server.succeed("cat /run/credentials/fluxer-api.service/FLUXER_SETUP_TOKEN | cmp - /var/lib/fluxer-secrets/FLUXER_SETUP_TOKEN")
          assert "sudo cat /run/credentials/fluxer-api.service/FLUXER_SETUP_TOKEN" in json.dumps(discovery)
          script = re.search(r"/assets/[0-9a-f]+[.]js", server.succeed("cat /tmp/index.html"))
          assert script
          server.succeed(f"{edge}{script.group()} -H 'Accept-Encoding: br' -D - -o /dev/null | grep -i 'content-encoding: br'")
          server.succeed(f"{edge}/LICENSE | grep 'Fluxer artwork license'")
          for path in ["/api/internal", "/api/v1/_ready", "/media/_health", "/gateway/_health", "/web/.hidden"]:
              code = server.succeed("curl -ks -o /dev/null -w '%{http_code}' https://chat.example.test" + path)
              assert code == "404", (path, code)

      with subtest("sign up, sign in, chat, start voice signalling, subscribe and upload"):
          server.succeed("${client "instance"}")
          server.wait_until_succeeds("journalctl -u livekit | grep 'starting RTC session'")
          server.succeed("sha256sum /var/lib/fluxer-secrets/* > /root/secret-hashes")

      with subtest("services listen on loopback only"):
          for port in [7880, 8080, 8081, 8082, ${toString gateway.distributionPort}]:
              server.succeed(f"ss -Htln 'sport = :{port}' | grep -q '127.0.0.1:{port}'")
              server.fail(f"ss -Htln 'sport = :{port}' | grep -Eq '(0\\.0\\.0\\.0|\\[::\\]|\\*):{port}'")
          # No epmd: the release gives the node its distribution port.
          server.fail("ss -Htln 'sport = :4369' | grep -q .")

      with subtest("the Erlang cookie stays off command lines"):
          cookie = "/var/lib/fluxer-secrets/FLUXER_ERLANG_COOKIE"
          # -f keeps the cookie out of grep's own command line.
          server.fail(f"grep -qaFf {cookie} /proc/[0-9]*/cmdline")
          server.fail(f"grep -qaFf {cookie} /proc/$(systemctl show -P MainPID fluxer-gateway)/environ")
          server.succeed("test \"$(stat -c %a /run/fluxer-gateway/.erlang.cookie)\" = 600")
          # The release's own tools still find the node, with the cookie file.
          pong = server.succeed("fluxer-gateway-ctl ping")
          assert "pong" in pong, pong

      with subtest("statement statistics"):
          server.succeed("runuser -u fluxer -- psql -d fluxer -tAc 'SELECT count(*) FROM pg_stat_statements'")

      with subtest("no startup warnings"):
          for unit, line in [
              ("fluxer-app-proxy", "ignoring invalid app proxy environment value"),
              ("fluxer-api", "could not enable pg_stat_statements"),
              ("fluxer-worker", "could not enable pg_stat_statements"),
              ("fluxer-push", "internal rpc retrying"),
              ("fluxer-gateway", "failed to fetch from API"),
          ]:
              server.fail(f"journalctl -b -u {unit} | grep -i '{line}'")

      # How a backup or a changed secret handles the instance: through
      # fluxer.target, which leaves the host's shared PostgreSQL alone.
      members = ["fluxer-api", "fluxer-worker", "fluxer-gateway", "fluxer-users",
                 "nats", "meilisearch", "livekit"] + storage_units

      def invocations():
          return {u: server.succeed(f"systemctl show -P InvocationID {u}.service").strip()
                  for u in members + ["postgresql"]}

      def instance_up():
          for unit in members:
              server.wait_for_unit(f"{unit}.service")
          for port in [8080, 8081, 8095]:
              health(port)
          server.wait_until_succeeds(f"{edge}/api/_health", timeout=120)

      with subtest("restarting fluxer.target restarts the instance"):
          before = invocations()
          server.succeed("systemctl restart fluxer.target")
          instance_up()
          server.succeed("sha256sum -c /root/secret-hashes")
          health(8083)
          server.succeed("${client "resume"}")
          after = invocations()
          assert all(before[u] != after[u] for u in members), (before, after)
          assert before["postgresql"] == after["postgresql"], (before, after)

      with subtest("stopping fluxer.target stops the instance, starting it starts it again"):
          server.succeed("systemctl stop fluxer.target")
          for unit in members:
              server.wait_until_fails(f"systemctl is-active --quiet {unit}.service", timeout=60)
          server.succeed("systemctl is-active --quiet postgresql.service")
          server.succeed("systemctl start fluxer.target")
          instance_up()

      with subtest("refuse to silently replace a lost generated secret"):
          server.succeed("systemctl stop fluxer.target fluxer-secrets.service")
          server.succeed("mv /var/lib/fluxer-secrets/FLUXER_SUDO_MODE_SECRET /root/saved")
          server.fail("systemctl start fluxer-secrets.service")
          server.fail("test -e /var/lib/fluxer-secrets/FLUXER_SUDO_MODE_SECRET")
          server.succeed("mv /root/saved /var/lib/fluxer-secrets/FLUXER_SUDO_MODE_SECRET")
          server.succeed("systemctl start fluxer-secrets.service")
          server.succeed("sha256sum -c /root/secret-hashes")
    '';
}
