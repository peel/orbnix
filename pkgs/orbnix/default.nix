{
  lib,
  writeShellApplication,
  coreutils,
  gnugrep,
  gnused,
  jq,
  nix,
}:
writeShellApplication {
  name = "orbnix";

  # `orb` is deliberately not provided: it must be the one belonging to the
  # installed OrbStack app, so it is taken from PATH (or ORBNIX_ORB).
  runtimeInputs = [coreutils gnugrep gnused jq nix];

  text = builtins.replaceStrings ["@packImage@"] ["${./pack-image.sh}"] (builtins.readFile ./orbnix.sh);

  # The single-quoted strings are sent to a shell inside the machine, so their
  # variables are meant to stay unexpanded here.
  excludeShellChecks = ["SC2016"];

  meta = {
    description = "Reconcile OrbStack machines with a manifest of NixOS systems";
    platforms = lib.platforms.darwin;
    mainProgram = "orbnix";
  };
}
