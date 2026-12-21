{
  description = "orb-containers.nix — declarative NixOS machines for nix-darwin, backed by OrbStack";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    devenv.url = "github:cachix/devenv";
    flake-parts.url = "github:hercules-ci/flake-parts";
    ai-devtools.url = "path:/Users/peel/wrk/ai-devtools";
    # Only used by the checks, to evaluate the darwin module.
    nix-darwin.url = "github:nix-darwin/nix-darwin";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
  };

  nixConfig = {
    extra-trusted-public-keys = [
      "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw="
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
    ];
    extra-substituters = [
      "https://devenv.cachix.org"
      "https://cache.numtide.com"
    ];
  };

  outputs = inputs @ {
    flake-parts,
    nixpkgs,
    nix-darwin,
    ...
  }: let
    orbLib = import ./lib {inherit nixpkgs;};
    darwinModule = import ./modules/darwin.nix {inherit orbLib;};
  in
    flake-parts.lib.mkFlake {inherit inputs;} {
      # Darwin hosts the machines; the Linux systems are the guests.
      systems = ["aarch64-darwin" "aarch64-linux" "x86_64-linux"];

      imports = [
        inputs.devenv.flakeModule
        inputs.ai-devtools.flakeModules.ai-tools
      ];

      flake = {
        lib = orbLib;
        darwinModules.default = darwinModule;
        nixosModules.orbstack-guest = ./modules/guest.nix;
      };

      perSystem = {
        pkgs,
        lib,
        system,
        ...
      }: let
        isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
        tests = import ./tests {inherit pkgs orbLib nix-darwin darwinModule;};
      in {
        ai-tools.enable = true;

        packages = lib.optionalAttrs isDarwin {
          orbnix = pkgs.callPackage ./pkgs/orbnix {};
          default = pkgs.callPackage ./pkgs/orbnix {};
        };

        # Manifests the end-to-end test applies; see tests/e2e.sh.
        legacyPackages = lib.optionalAttrs isDarwin {inherit (tests) e2e;};

        checks = lib.optionalAttrs (system == "aarch64-darwin") tests.checks;

        devenv.shells.default = {
          packages = [
            pkgs.alejandra
            pkgs.deadnix
            pkgs.statix
            pkgs.nixd
            pkgs.shellcheck
            pkgs.gh
            pkgs.jq
          ];
          difftastic.enable = true;
          # prek >= 0.6 registers hooks in git config rather than writing
          # .git/hooks shims, which devenv's installer then rejects as
          # "did not create every expected hook". pre-commit still writes shims.
          git-hooks.package = pkgs.pre-commit;
          git-hooks.hooks = {
            alejandra.enable = true;
            deadnix.enable = true;
          };
        };
      };
    };
}
