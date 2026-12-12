<img src="docs/icon.svg" align="right" width="108" alt="">

# fluxer-nix

Run [Fluxer](https://fluxer.app) on Linux. This community flake packages
the desktop client and runs a self-hosted instance as NixOS services.
It targets `x86_64-linux` and `aarch64-linux`.

[Desktop](docs/desktop.md) · [Services and secrets](docs/configuration.md) · [Several hosts](docs/hosts.md) · [Upgrades and troubleshooting](docs/operations.md) · [Builds and tests](docs/builds.md)

## Try the desktop client

```sh
nix run github:zekurio/fluxer-nix
```

Choose your instance on the sign-in screen and enter its hostname. The
default app and `#fluxer-desktop` launch the same stable Linux build.
[Install it in your profile](docs/desktop.md) if you use autostart or
`fluxer://` links.

## Start a server

Point a hostname at the server. Forward TCP 80 and 443 to Caddy and, for
voice, TCP 7881 and UDP 7882 to LiveKit. If you build on a different
machine, configure the [binary cache](#binary-cache) there first. Compiling
the web client and Rust services takes a while.

Add the input to your system flake and include `fluxer-nix` in the
arguments to `outputs`.

```nix
inputs.fluxer-nix.url = "github:zekurio/fluxer-nix";
```

Add the module and [host settings](examples/one-host.nix) to your existing
host. Replace `chat.example.com` with your hostname.

```nix
modules = [
  ./configuration.nix
  fluxer-nix.nixosModules.default
  {
    services.fluxer = {
      enable = true;
      domain = "chat.example.com";
      edge.openFirewall = true;
      livekit.openFirewall = true;
    };
  }
];
```

Rebuild the host. Once the API starts, run these commands on the server.

```sh
curl -fsS https://chat.example.com/api/_health
sudo cat /run/credentials/fluxer-api.service/FLUXER_SETUP_TOKEN
```

Open `https://chat.example.com` and enter the token. Choose username or
email sign-in before creating the first admin. Fluxer locks that choice
once you create the account. Open `/admin` to configure registration,
email and push notifications.

**Back up `/var/lib/fluxer-secrets` with the database and uploaded files.**
The module generates missing secrets on first start. The
[backup guide](docs/operations.md) lists the state each service owns.

## A smaller installation

For a new instance on one machine, add these options inside
`services.fluxer` to skip SeaweedFS and Valkey.

```nix
storage.backend = "filesystem";
kvMode = "postgres";
```

The API, worker and media proxy share `/var/lib/fluxer-objects`.
PostgreSQL also holds key-value data. Existing installations keep S3 and
Valkey by default. **Changing these options does not migrate data.**

If you don't need calls, set `livekit.enable = false;` and remove
`livekit.openFirewall`. To move services off the machine, start with the
[two-host example](docs/hosts.md).

## Binary cache

Add the following to the NixOS machine that builds your system. Rebuild
it once before adding Fluxer.

```nix
nix.settings = {
  extra-substituters = [ "https://cache.zekurio.me/zekurio" ];
  extra-trusted-public-keys = [ "zekurio:G+JTWo2guoIkJkulhc/yIuW5iP2HSihgqxYWofoTISg=" ];
};
```

The module uses packages built with this flake's locked nixpkgs. Keep
that pin for cache hits. The overlay and `inputs.nixpkgs.follows` can
produce different store paths. CI publishes signed outputs on trusted
builds. [Check the exact paths](docs/builds.md#check-the-cache) before
counting on a hit.

## Upgrade

Back up the instance and commit your system's lock file. Run
`nix flake update fluxer-nix` in your system flake and rebuild every host
with the same lock. Fluxer migrates the database on startup. A NixOS
rollback leaves that database in place. See the [upgrade procedure](docs/operations.md).

## What the tests cover

The x86 Linux VMs create an account, sign in, send and receive a message,
upload an image, register a Web Push subscription and start a LiveKit
signalling session. They use a private CA and turn off CAPTCHA in the test
instance. They also check that the session and image survive a restart.

A separate LiveKit VM sends audio and video between simulated participants.
A call between two Fluxer clients, push delivery and the desktop GUI
still need manual testing. ARM CI skips the VMs.
See [test details](docs/builds.md#tests) for the other checks.
