# Run Fluxer on several hosts

Use the [two-host example](../examples/two-hosts.nix) to move uploads
and background work off the API host. The example runs two gateways.
Clients can reconnect to the other gateway if one stops. The API, edge,
database and object store still have one primary.

| Host | WireGuard IP | Services |
| --- | --- | --- |
| Primary | `10.77.0.1` | Caddy, API, admin, web, gateway, internal services, PostgreSQL, Valkey, NATS, Meilisearch and SeaweedFS |
| Secondary | `10.77.0.2` | Gateway, worker including cron, push and media proxy |

## Bring up both hosts

Import the example in your flake's `outputs`. Use the same input revision
and public keys for both hosts. Replace the two public key placeholders.

```nix
let
  hosts = import "${fluxer-nix}/examples/two-hosts.nix" {
    domain = "chat.example.com";
    primaryEndpoint = "chat.example.com:51820";
    primaryKey = "PRIMARY_WIREGUARD_PUBLIC_KEY";
    secondaryKey = "SECONDARY_WIREGUARD_PUBLIC_KEY";
    privateKeyFile = "/run/secrets/fluxer-wg";
    cookieFile = "/run/secrets/fluxer-cookie";
    secretDir = "/run/secrets/fluxer";
  };
in {
  nixosConfigurations.primary = nixpkgs.lib.nixosSystem {
    modules = [ ./primary.nix fluxer-nix.nixosModules.default hosts.primary ];
  };
  nixosConfigurations.secondary = nixpkgs.lib.nixosSystem {
    modules = [ ./secondary.nix fluxer-nix.nixosModules.default hosts.secondary ];
  };
}
```

1. Point the domain at the primary. Forward TCP 80 and 443 and UDP 51820
   to it. The secondary initiates the tunnel and can sit behind NAT.
2. Generate a distinct WireGuard key on each host with `wg genkey`. Use
   `wg pubkey` to derive each public key. Have your secret manager install
   the private keys at `privateKeyFile` before the interface starts.
3. Install **the same** Erlang cookie on both machines. For a new instance
   generate it once with `openssl rand -hex 32`. To split an existing
   instance, reuse its `FLUXER_ERLANG_COOKIE`. Anyone with the cookie
   and access to the distribution port can run code on the gateways.
4. Start the primary first. It generates the remaining keys under
   `/var/lib/fluxer-secrets`. Provision the files listed in the secondary's
   `secrets` block plus `FLUXER_KV_PASSWORD` under `secretDir` on the
   secondary. Preserve the names and values. Keep the setup token and
   ActivityPub signing key on the primary.
5. Start the secondary. Check `sudo wg show wg-fluxer`, then run
   `sudo fluxer-gateway-ctl ping` and
   `sudo fluxer-gateway-ctl rpc erlang nodes` on both hosts. Give the
   gateways time to join after Erlang connects. Look for `is now up` in
   `journalctl -u fluxer-gateway`. Check the public site and upload an image.

Keep the API, worker and gateway settings in sync when you change the
instance. For example, give the worker the same mail credentials as the API.
Keep exactly one cron worker. The example leaves voice off.

## Change the network

`backingServices.clients` allows the listed IPs to reach the primary's
backing services. The example also opens the API on the primary and the
gateway and media proxy on the secondary, on `wg-fluxer` only. Keep the
distribution port (TCP 9100) and all internal HTTP ports private.
`gateway.cluster.peers` controls Erlang membership. `endpoints.gateway`
tells Caddy where to send new connections. Update both lists when adding
a gateway.

To use an existing tunnel, replace `tunnel.wireguard` with
`tunnel.address` and `tunnel.interface` on each host. Update the IPs,
interface firewall rules and service URLs in the example too. For a
late interface such as Tailscale, the module defaults the host-wide
`net.ipv4.ip_nonlocal_bind` to 1 so services can bind before it appears.

## Run LiveKit separately

For a standalone voice host, give the API and LiveKit the same API key
(default `fluxer`) and secret file contents. Use a secret of at least
32 characters. On the API host set the following options. Apply the same
client settings on any separate worker host.

```nix
services.fluxer.livekit = {
  enable = false;
  url = "wss://voice.example.com";
  internalUrl = "http://10.77.0.3:7880";
  apiSecretFile = "/run/secrets/fluxer-livekit";
};
```

On the voice host import the module and enable only LiveKit. This example
assumes a working private interface at `10.77.0.3`. Allow TCP 7880 from
the API host on that interface. Point the voice hostname at this host.

```nix
services.fluxer = {
  domain = "chat.example.com";
  livekit = {
    enable = true;
    bindAddresses = [ "127.0.0.1" "10.77.0.3" ];
    apiSecretFile = "/run/secrets/fluxer-livekit";
    openFirewall = true;
  };
};
services.caddy = {
  enable = true;
  virtualHosts."voice.example.com".extraConfig = "reverse_proxy 127.0.0.1:7880";
};
networking.firewall.allowedTCPPorts = [ 80 443 ];
```

LiveKit posts signed events to
`https://chat.example.com/api/webhooks/livekit`. To use the tunnel instead,
set `livekit.webhookUrl = "http://10.77.0.1:8080/webhooks/livekit";`
and allow that connection. Forward TCP 7881 and UDP 7882 directly to the
voice host. LiveKit uses STUN by default. For a fixed public address,
set `livekit.nodeIP` and `livekit.useExternalIP = false;`.
