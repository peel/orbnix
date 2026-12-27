# Settings for a machine that OrbStack isolates from the Mac.
{lib, ...}: {
  # OrbStack gives an isolated machine no kernel namespaces, which Nix's build
  # sandbox needs.
  nix.settings.sandbox = lib.mkDefault false;

  # Mounting it is refused, and a failed unit makes every switch fail.
  systemd.suppressedSystemUnits = ["sys-kernel-debug.mount"];
}
