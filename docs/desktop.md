# Desktop

Install the flake's default package for your user, or add it to NixOS.

```sh
nix profile add github:zekurio/fluxer-nix
```

```nix
# In a module in your flake's outputs, with fluxer-nix in scope
{ pkgs, ... }:
{
  environment.systemPackages = [
    fluxer-nix.packages.${pkgs.stdenv.hostPlatform.system}.fluxer-desktop
  ];
}
```

The client can write an autostart entry on first launch. That entry runs
`fluxer-desktop` on your PATH, so an upgrade can't strand it on an old store
path. A one-off `nix run` leaves no command on PATH. Turn off autostart in
the app if you only wanted to try it.

## Options

Use `.override` on the package above. With `fluxer-nix.overlays.default`
in your overlays, the same arguments work on `pkgs.fluxer-desktop`.

```nix
pkgs.fluxer-desktop.override {
  hunspellDictionaries = [ pkgs.hunspellDicts.en_US ];
  commandLineArgs = [ "--fluxer-disable-gpu" ];
}
```

| Argument | Default | Effect |
| --- | --- | --- |
| `disableUpdates` | `true` | Pass the shell's `--fluxer-disable-module-updates` flag. |
| `hunspellDictionaries` | `[ ]` | Add system dictionaries to `HUNSPELL_DICT_DIR`. The client also checks `$XDG_DATA_DIRS/hunspell`. |
| `withTTS` | `true` | Enable speech-dispatcher. |
| `commandLineArgs` | `""` | Pass extra switches. A list quotes each argument separately. Strings keep shell syntax. |

The official tarball includes Fluxer's patched Electron. The package uses
Nix libraries for WebAuthn, the Vulkan loader and the tray indicator.
Chromium needs user namespaces or a configured Chromium sandbox. Screen
sharing needs a session bus and a working desktop portal. Check PipeWire
if the picture works but audio is missing.

## Updates and diagnosis

With updates disabled the client won't fetch optional CJK fonts, code
grammars, dictionaries, noise suppression or camera effects on demand.
Previously downloaded modules can still take priority. Quit the client
and move the `modules` directory under its user data directory aside to
test the bundled renderer. Keep the rest of the profile.

```sh
fluxer-desktop --fluxer-debug-info
fluxer-desktop --fluxer-safe-mode
```

The first command reports the build, profile location and launch flags.
For a machine without a display, use
`nix run github:zekurio/fluxer-nix -- --ozone-platform=headless --fluxer-debug-info`.
The second command starts a troubleshooting session. For Wayland IME
and window decorations, try `NIXOS_OZONE_WL=1 fluxer-desktop`.
