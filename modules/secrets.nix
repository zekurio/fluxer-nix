# Generates the secrets of a single-host instance that the configuration does
# not supply, the way upstream's compose instructions do.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.fluxer;
  dir = "/var/lib/fluxer-secrets";
  missing = removeAttrs cfg.generate (lib.attrNames cfg.secrets);

  openssl = lib.getExe pkgs.openssl;

  # Each recipe writes the secret to "$out".
  recipes = {
    hex32 = "${openssl} rand -hex 32 >\"$out\"";
    hex16 = "${openssl} rand -hex 16 >\"$out\"";
    base64-32 = "${openssl} rand -base64 32 >\"$out\"";
    rsa-der-base64 = ''
      ${openssl} genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -outform DER \
        | base64 -w0 >"$out"
    '';
    # The web push key pair, base64url without padding. Both halves come from
    # one key, generated when the private half is missing.
    vapid-private = ''
      ${openssl} ecparam -name prime256v1 -genkey -noout -out "$tmp/vapid.pem"
      ${openssl} ec -in "$tmp/vapid.pem" -outform DER 2>/dev/null | tail -c +8 | head -c 32 \
        | base64 | tr '/+' '_-' | tr -d '=\n' >"$out"
      ${openssl} ec -in "$tmp/vapid.pem" -pubout -outform DER 2>/dev/null | tail -c 65 \
        | base64 | tr '/+' '_-' | tr -d '=\n' >"$tmp/public"
      test -s "$tmp/public"
      mv "$tmp/public" FLUXER_VAPID_PUBLIC_KEY
    '';
    vapid-public = ":";
  };

  # The private VAPID key writes the public one too, so it goes first.
  order = lib.sort (a: b: a == "FLUXER_VAPID_PRIVATE_KEY" && b != a) (lib.attrNames missing);
in
{
  config = lib.mkIf cfg.generateSecrets {
    assertions = [
      {
        assertion = (cfg.secrets ? FLUXER_VAPID_PRIVATE_KEY) == (cfg.secrets ? FLUXER_VAPID_PUBLIC_KEY);
        message = "Supply both FLUXER_VAPID_PRIVATE_KEY and FLUXER_VAPID_PUBLIC_KEY or let Fluxer generate the pair.";
      }
    ];
    systemd.services.fluxer-secrets = {
      description = "Generate Fluxer secrets";
      wantedBy = [ "fluxer.target" ];
      partOf = [ "fluxer.target" ];
      path = [ pkgs.coreutils ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Slice = "system-fluxer.slice";
        StateDirectory = "fluxer-secrets";
        StateDirectoryMode = "0700";
        UMask = "0077";
        WorkingDirectory = dir;
      };
      script = ''
        set -o pipefail
        tmp=$(mktemp -d .generate.XXXXXXXX)
        trap 'rm -rf "$tmp"' EXIT
      ''
      + lib.optionalString (missing ? FLUXER_VAPID_PRIVATE_KEY) ''
        if { [ -e FLUXER_VAPID_PRIVATE_KEY ] && [ ! -e FLUXER_VAPID_PUBLIC_KEY ]; } ||
           { [ -e FLUXER_VAPID_PUBLIC_KEY ] && [ ! -e FLUXER_VAPID_PRIVATE_KEY ]; }; then
          echo "Incomplete VAPID key pair in ${dir}. Restore both keys from backup." >&2
          exit 1
        fi
      ''
      + lib.concatMapStrings (name: ''
        if [ ! -e ${name} ]; then
          if [ -e .generated-${name} ]; then
            echo "Missing ${dir}/${name}. Restore the secret from backup." >&2
            exit 1
          fi
          out="$tmp/${name}"
          ${recipes.${missing.${name}}}
          test -s "$out"
          mv "$out" ${name}
        elif [ ! -s ${name} ]; then
          echo "Empty ${dir}/${name}. Restore the secret from backup." >&2
          exit 1
        fi
        touch .generated-${name}
      '') order;
    };
  };
}
