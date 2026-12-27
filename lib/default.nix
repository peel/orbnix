{nixpkgs}: let
  inherit (nixpkgs) lib;

  namePattern = "[a-z0-9]([a-z0-9-]*[a-z0-9])?";
in rec {
  validName = name: builtins.match namePattern name != null;

  # Evaluate a NixOS guest. Evaluation is platform-independent, so this works on
  # macOS without a Linux builder; nothing here is built.
  mkGuest = {
    name,
    user,
    uid ? 501,
    system ? "aarch64-linux",
    modules ? [],
  }:
    import "${nixpkgs}/nixos/lib/eval-config.nix" {
      system = null;
      modules =
        [
          ../modules/guest.nix
          {
            nixpkgs.hostPlatform = system;
            networking.hostName = lib.mkDefault name;
            orbstack.guest = {inherit user uid;};
          }
        ]
        ++ modules;
    };

  # The manifest `orbnix apply` consumes. It references each guest's .drv file but
  # not its outputs, so building the manifest instantiates the guests without
  # building them.
  mkManifest = {
    pkgs,
    user,
    uid ? 501,
    builder ? "orbnix-builder",
    # Separates the record of created machines between independent manifests.
    scope ? "default",
    # What `orbnix apply` does to a machine it created once it is no longer
    # listed: "keep" it running, "stop" it (data kept), or "delete" it.
    onRemove ? "stop",
    machines,
  }: let
    mkEntry = name: m: let
      toplevel =
        (mkGuest {
          inherit name user uid;
          modules =
            lib.toList (m.config or {})
            ++ lib.optional (m.isolated or false) ../modules/isolated.nix;
        }).config.system.build.toplevel;
    in
      assert lib.assertMsg (validName name)
      "orbnix: machine name '${name}' must match ${namePattern}";
      assert lib.assertMsg ((m.isolateNetwork or false) -> (m.isolated or false))
      "orbnix: machine '${name}' sets isolateNetwork without isolated; OrbStack only isolates the network of an isolated machine"; {
        drv = builtins.unsafeDiscardOutputDependency toplevel.drvPath;
        out = builtins.unsafeDiscardStringContext toplevel.outPath;
        autoStart = m.autoStart or true;
        cpus = m.cpus or null;
        memoryMiB = m.memory or null;
        isolated = m.isolated or false;
        isolateNetwork = m.isolateNetwork or false;
      };
  in
    assert lib.assertMsg (validName builder)
    "orbnix: builder name '${builder}' must match ${namePattern}";
    assert lib.assertMsg (validName scope)
    "orbnix: scope '${scope}' must match ${namePattern}";
    assert lib.assertMsg (lib.elem onRemove ["keep" "stop" "delete"])
    "orbnix: onRemove is '${onRemove}', expected keep, stop or delete";
      pkgs.writeText "orbnix-manifest.json" (builtins.toJSON {
        version = 1;
        inherit user uid builder scope onRemove;
        machines = lib.mapAttrs mkEntry machines;
      });
}
