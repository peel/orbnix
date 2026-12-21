{
  description = "Development-only inputs of orbnix. The top-level flake uses them in its `dev` partition; they do not appear in consumers' lock files.";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    devenv.url = "github:cachix/devenv";
    # A local checkout: the dev shell only works on a machine that has it.
    ai-devtools.url = "path:/Users/peel/wrk/ai-devtools";
    # Used by the checks, to evaluate the darwin module.
    nix-darwin.url = "github:nix-darwin/nix-darwin";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
  };

  # This flake is only used for its inputs.
  outputs = _: {};
}
