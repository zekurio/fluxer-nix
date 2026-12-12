{
  description = "Fluxer desktop client and self-hosted services for Nix";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      overlays.default = final: _prev: import ./pkgs { pkgs = final; };

      packages = forAllSystems (
        pkgs:
        let
          packages = import ./pkgs { inherit pkgs; };
        in
        packages // { default = packages.fluxer-desktop; }
      );

      # Point at package outputs directly. A separate launcher derivation
      # would also need to be built and published by CI.
      apps = forAllSystems (
        pkgs:
        let
          packages = self.packages.${pkgs.stdenv.hostPlatform.system};
          app = package: program: {
            type = "app";
            inherit program;
            meta.description = package.meta.description;
          };
        in
        lib.mapAttrs (_: p: app p (lib.getExe p)) (
          removeAttrs packages [
            "fluxer-static"
            "fluxer-web"
          ]
        )
        // {
          fluxer-worker = app packages.fluxer-api (lib.getExe' packages.fluxer-api "fluxer-worker");
          fluxer-gateway-ctl = app packages.fluxer-gateway (
            lib.getExe' packages.fluxer-gateway "fluxer-gateway-ctl"
          );
        }
      );

      nixosModules.default =
        { pkgs, ... }:
        {
          imports = [ ./modules ];
          # The packages the service options default to, built with this
          # flake's nixpkgs.
          _module.args.fluxerPackages = lib.mkDefault self.packages.${pkgs.stdenv.hostPlatform.system};
        };

      checks = forAllSystems (
        pkgs:
        let
          system = pkgs.stdenv.hostPlatform.system;
          packages = self.packages.${system};
        in
        packages
        // {
          runtime = import ./tests/runtime.nix {
            inherit pkgs packages;
            apps = self.apps.${system};
          };
          eval = import ./tests/eval.nix {
            inherit lib pkgs;
            inherit (nixpkgs.lib) nixosSystem;
            module = self.nixosModules.default;
          };
          multi-host = import ./tests/multi-host.nix {
            inherit pkgs;
            module = self.nixosModules.default;
          };
          instance = import ./tests/instance.nix {
            inherit pkgs;
            module = self.nixosModules.default;
          };
          filesystem = import ./tests/instance.nix {
            inherit pkgs;
            module = self.nixosModules.default;
            filesystem = true;
          };
          livekit = import ./tests/livekit.nix {
            inherit pkgs;
            module = self.nixosModules.default;
          };
        }
      );

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
    };
}
