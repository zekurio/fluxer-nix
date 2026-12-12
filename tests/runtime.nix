{
  pkgs,
  packages,
  apps,
}:
let
  inherit (pkgs) lib;
  desktop = packages.fluxer-desktop;
  web = packages.fluxer-web;
  # CI builds packages through checks. Reject apps which introduce a
  # different store output, even if a test happens to pull it in.
  packagePrograms = map (p: "${p}/bin/") (lib.attrValues packages);
  checkApp =
    name: app:
    assert lib.assertMsg (lib.any (
      prefix: lib.hasPrefix prefix app.program
    ) packagePrograms) "Add the launcher for ${name} to packages so CI caches it";
    "test -x ${lib.escapeShellArg app.program}";
in
pkgs.runCommand "fluxer-runtime"
  {
    nativeBuildInputs = [
      pkgs.desktop-file-utils
      pkgs.jq
      pkgs.brotli
    ];
  }
  ''
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList checkApp apps)}
    entry=${desktop}/share/applications/app.fluxer.FluxerDesktop.desktop
    desktop-file-validate "$entry"
    grep -Fx 'Exec=fluxer-desktop %U' "$entry"
    grep -F 'x-scheme-handler/fluxer' "$entry"
    grep -F -- --fluxer-disable-module-updates ${apps.default.program}

    # Ubuntu runners restrict user namespaces. Only the offline debug probe
    # inside the Nix build sandbox may skip Chromium's nested sandbox.
    if grep -Fq -- --no-sandbox ${apps.default.program}; then
      echo "The installed desktop launcher must keep Chromium sandboxing enabled" >&2
      exit 1
    fi
    export HOME=$TMPDIR
    ${apps.default.program} --no-sandbox --ozone-platform=headless --disable-gpu --fluxer-debug-info > "$TMPDIR/debug" 2>&1 || {
      cat "$TMPDIR/debug"
      exit 1
    }
    grep -F "Stable Desktop ${desktop.version}" "$TMPDIR/debug"
    grep -F 'disableModuleUpdates=true' "$TMPDIR/debug"

    # Load the native addons in the shipped Electron, without a display.
    cd ${desktop}/opt/fluxer-desktop/resources/app.asar.unpacked/node_modules/@fluxer
    ELECTRON_RUN_AS_NODE=1 ../../../../fluxer -e '
      for (const file of process.argv.slice(1)) require(file);
    ' "$PWD"/{linux-audio-capture,linux-portals,linux-notifications,linux-evdev,linux-input-hook,system-hunspell,platform-info,webauthn}/*.node

    cd ${web}
    jq -e --arg version ${web.version} '.version == $version' version.json
    for file in index.html manifest.json; do
      brotli -dc "$file.br" | cmp - "$file"
    done
    test -s sw.js
    test -s ${packages.fluxer-static}/web/favicon-32x32.png
    touch "$out"
  ''
