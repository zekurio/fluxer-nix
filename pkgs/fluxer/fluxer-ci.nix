# Upstream's build tool. The web app build calls it through tools/ci/run.sh,
# which would otherwise build it with cargo on every run.
{
  rustPlatform,
  fluxerRelease,
}:

rustPlatform.buildRustPackage {
  pname = "fluxer-ci";
  inherit (fluxerRelease) version src cargoDeps;

  cargoBuildFlags = [
    "-p"
    "fluxer-ci"
    "--no-default-features"
  ];
  doCheck = false;

  meta.mainProgram = "fluxer-ci";
}
