# The pinned Fluxer server release. See update.sh.
{
  lib,
  fetchFromGitHub,
  rustPlatform,
}:

let
  release = lib.importJSON ./release.json;
  src = fetchFromGitHub {
    owner = "fluxerapp";
    repo = "fluxer";
    inherit (release) rev;
    hash = release.hashes.src;
  };
in
{
  inherit (release) version rev hashes;
  inherit src;

  # The crates of the root Cargo workspace.
  cargoDeps = rustPlatform.fetchCargoVendor {
    name = "fluxer-cargo";
    inherit src;
    hash = release.hashes.cargoDeps;
  };

  # The crates of a Cargo workspace outside the root, with its own lockfile.
  cargoDepsFor =
    key: cargoRoot:
    rustPlatform.fetchCargoVendor {
      name = "fluxer-${key}";
      inherit src cargoRoot;
      hash = release.hashes.${key};
    };
}
