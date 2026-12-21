# The `dev` partition: dev shell, checks and end-to-end test manifests. Evaluated
# only when one of those outputs is asked for, with the inputs of ./flake.nix.
{inputs, ...}: {
  imports = [
    inputs.devenv.flakeModule
    inputs.ai-devtools.flakeModules.ai-tools
  ];

  perSystem = {
    pkgs,
    lib,
    system,
    ...
  }: let
    tests = import ../tests {
      inherit pkgs;
      inherit (inputs) nix-darwin;
      orbLib = inputs.self.lib;
      darwinModule = inputs.self.darwinModules.default;
    };
  in {
    ai-tools.enable = true;

    # Manifests the end-to-end test applies; see tests/e2e.sh.
    legacyPackages = lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {inherit (tests) e2e;};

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
}
