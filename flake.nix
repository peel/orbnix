{
  description = "orbnix — declarative NixOS machines for nix-darwin, backed by OrbStack";

  # Development-only inputs (devenv, nix-darwin for the checks, ...) live in
  # ./dev/flake.nix, so they stay out of consumers' lock files.
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
  };

  outputs = inputs @ {
    flake-parts,
    nixpkgs,
    ...
  }: let
    orbLib = import ./lib {inherit nixpkgs;};
  in
    flake-parts.lib.mkFlake {inherit inputs;} {
      # Darwin hosts the machines; the Linux systems are the guests.
      systems = ["aarch64-darwin" "aarch64-linux" "x86_64-linux"];

      imports = [flake-parts.flakeModules.partitions];

      partitions.dev = {
        extraInputsFlake = ./dev;
        module = ./dev/flake-module.nix;
      };
      partitionedAttrs = {
        devShells = "dev";
        checks = "dev";
        legacyPackages = "dev";
      };

      flake = {
        lib = orbLib;
        darwinModules.default = import ./modules/darwin.nix {inherit orbLib;};
        nixosModules.orbstack-guest = ./modules/guest.nix;
      };

      perSystem = {
        pkgs,
        lib,
        ...
      }: {
        packages = lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin rec {
          orbnix = pkgs.callPackage ./pkgs/orbnix {};
          default = orbnix;
        };
      };
    };
}
