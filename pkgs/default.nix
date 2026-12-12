{ pkgs }:

let
  fluxerRelease = pkgs.callPackage ./fluxer/release.nix { };
  callFluxer = path: args: pkgs.callPackage path ({ inherit fluxerRelease; } // args);
  rustService = callFluxer ./fluxer/rust-service.nix { };
  api = callFluxer ./fluxer-api/package.nix { };
in
{
  fluxer-desktop = pkgs.callPackage ./fluxer-desktop/package.nix { };

  fluxer-web = callFluxer ./fluxer-web/package.nix { };
  fluxer-static = callFluxer ./fluxer-static/package.nix { };
  fluxer-api = api;
  fluxer-operator = pkgs.writeShellApplication {
    name = "fluxer-operator";
    meta.description = "Fluxer operator socket JSON relay";
    text = ''
      export BUILD_VERSION=${api.version}
      exec ${pkgs.lib.getExe pkgs.nodejs_26} ${api}/lib/fluxer/fluxer_api/bin/operator-relay.mjs "$@"
    '';
  };
  fluxer-gateway = callFluxer ./fluxer-gateway/package.nix { };

  fluxer-admin = rustService {
    pname = "fluxer-admin";
    crate = "fluxer_admin";
    description = "Fluxer admin panel";
    # build.rs compiles the stylesheet with the Tailwind CLI.
    nativeBuildInputs = [ pkgs.tailwindcss_4 ];
  };

  fluxer-app-proxy = rustService {
    pname = "fluxer-app-proxy";
    crate = "fluxer_app_proxy";
    description = "Fluxer web app server";
  };

  fluxer-media-proxy = rustService {
    pname = "fluxer-media-proxy";
    crate = "fluxer-media-proxy";
    description = "Fluxer media proxy: uploads, thumbnails and transcoding";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = with pkgs; [
      curl
      ffmpeg_9-headless
      lcms2
      libheif
      libwebp
      libyuv
      vips
    ];
  };

  fluxer-push = rustService {
    pname = "fluxer-push";
    crate = "fluxer-push";
    description = "Fluxer push notification service";
  };

  fluxer-gifs = rustService {
    pname = "fluxer-gifs";
    crate = "fluxer-gifs";
    description = "Fluxer GIF search service";
  };

  fluxer-messages = rustService {
    pname = "fluxer-messages";
    crate = "fluxer-messages";
    features = [ "scylla" ];
    description = "Fluxer message storage service";
  };

  fluxer-snowflakes = rustService {
    pname = "fluxer-snowflakes";
    crate = "fluxer-snowflakes";
    description = "Fluxer ID allocation service";
  };

  fluxer-unfurl = rustService {
    pname = "fluxer-unfurl";
    crate = "fluxer-unfurl";
    description = "Fluxer link preview service";
  };

  fluxer-users = rustService {
    pname = "fluxer-users";
    crate = "fluxer-users";
    features = [ "scylla" ];
    description = "Fluxer user service";
  };
}
