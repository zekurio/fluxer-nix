# Build and test the flake

From a checkout, use `nix build .#fluxer-web` for one package or
`nix run .` for the desktop client. The module supplies the service
configuration, state directories and credentials a server needs.

| Output | Contents |
| --- | --- |
| `default`, `fluxer-desktop` | Stable Linux tarball, patched for Nix |
| `fluxer-api` | TypeScript API bundled with esbuild and the worker executable |
| `fluxer-operator` | Node wrapper for the API's privileged JSON relay |
| `fluxer-gateway` | Gleam and Erlang release, Rust NIF and control tool |
| `fluxer-web` | Web client and precompressed assets |
| `fluxer-static` | Avatars, badges, emoji, artwork licenses and spellcheck dictionaries |
| `fluxer-app-proxy`, `fluxer-admin` | Web server and admin panel |
| `fluxer-media-proxy` | Media service with FFmpeg, libvips, libheif and libyuv |
| `fluxer-push`, `fluxer-gifs`, `fluxer-messages`, `fluxer-snowflakes`, `fluxer-unfurl`, `fluxer-users` | Rust services |

Every executable package has an app. `fluxer-worker` and
`fluxer-gateway-ctl` use the API and gateway package paths. On a
configured gateway use the system's `sudo fluxer-gateway-ctl` wrapper
so it finds the node and cookie. The two asset packages have no executable.
The overlay exposes the named packages on your own nixpkgs.

## Check the cache

```sh
./scripts/cache-status.sh
nix build --dry-run .#fluxer-desktop
```

The script queries the binary cache for the exact package paths on both Linux
architectures. It groups aliases. `signed` means the matching narinfo
lists a signature under the name `zekurio`. Nix verifies the signature
when substituting with the [configured public key](../README.md#binary-cache).
The script doesn't test every dependency. A dry run also accounts for
your local store and configured substituters.

[CI](../.github/workflows/ci.yml) builds every package through `checks`
on both architectures. The runtime check requires every app launcher to
live in a package output. A trusted build on main pushes the non-upstream
paths from the checked output closures directly to Cloudflare R2 over S3
multipart upload. This step must succeed even if the build used existing
store paths. Pull requests don't get the upload credentials.

A package listed in CI can still miss the cache. Check the revision,
architecture and nixpkgs lock. Overriding a package or building through
the overlay can change its hash. A locally generated NixOS configuration
also has its own paths, including wrappers with host settings.

## Pins and offline builds

The [server pin](../pkgs/fluxer/release.json) records one upstream commit,
its source hash and the hashes of Cargo, pnpm, Gleam and dictionary inputs.
The [desktop pin](../pkgs/fluxer-desktop/sources.json) records the stable
version and a tarball hash per platform. Fetchers need network access
on a cold store. The package builds use those fixed inputs inside the
sandbox. Rust release builds use full LTO.

```sh
nix build -j1 --cores 2 --no-link .#fluxer-desktop
nix build -j1 --cores 2 --offline --rebuild --no-link .#fluxer-desktop
```

The second command asks Nix to rebuild and compare the output. It needs
the source and build tools locally. Substituting a finished package alone
won't populate all of them.

To update the flake itself, run the relevant command from a checkout.

```sh
bash pkgs/fluxer/update.sh
bash pkgs/fluxer-desktop/update.sh
nix flake update nixpkgs
```

For a particular server release, set `FLUXER_VERSION` to the numeric
version before running its script. The updater resolves the tag and
builds the dependency fetchers in a temporary copy. It replaces the pin
after collecting every hash. The desktop script checks that the two
stable feeds agree and compares each digest with the GitHub asset.
Both scripts reject changes to the identity of an already pinned release.

Review the new revision's `fluxer_native/internal/children`, `edge`,
`spec` and `secrets` against the module. In particular, check the
[per-service secret lists](../modules/services.nix), the API and gateway
patches and `fluxer_desktop/PACKAGING.md`. A new secret can require a
change to both the module and the two-host example.

The [daily workflow](../.github/workflows/update.yml) updates each pin on
a separate branch, in sequence. It passes the exact commit to CI and
fast-forwards main only after both jobs pass. On failure it leaves the
branch for inspection. The next run rebuilds it from main.

## Tests

```sh
nix fmt -- --ci
nix flake check --no-build
nix flake check -j1 --cores 2 -L
nix build -j1 --cores 2 -L --no-link .#checks.x86_64-linux.multi-host
```

Use a host with KVM for the VM checks. The last command runs just one.
The ARM runner skips the VMs and builds the packages, `eval` and `runtime`.

- `eval` checks module defaults, overrides, dependencies, credential
  routing, firewall rules and errors for invalid configurations.
- `runtime` checks launchers, desktop metadata, the headless debug report,
  eight native Electron addons, web version and compressed assets.
- `instance` boots the [one-host example](../examples/one-host.nix).
  `filesystem` repeats it with local objects and PostgreSQL key-value
  storage. Both check Caddy, discovery, private routes, service health,
  registration, login, a gateway message, a PNG upload, push subscription
  management and LiveKit signalling. They read the message and image with
  the saved session after a restart and test recovery of a missing key.
- `multi-host` runs the [two-host example](../examples/two-hosts.nix)
  over WireGuard. Two sessions for one account connect to different
  gateways and receive the same message. It checks remote uploads,
  backing service access and a new connection after one gateway stops.
- `livekit` checks a standalone server's media ports, key reload, systemd
  credentials and the signature and body digest of a real room webhook.
  It also checks that a WebRTC subscriber receives audio and video packets
  from a simulated publisher.

The [test client](../tests/client.mjs) uses HTTP and WebSockets with a
private CA and CAPTCHA turned off in the guest. The tests don't cover
browser rendering, desktop tray interaction, a call between two Fluxer users,
notification delivery, external mail or public TLS issuance.
