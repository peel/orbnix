# nix-darwin module: declarative NixOS machines on OrbStack.
#
# Evaluation of each guest happens here, on the Mac. Building and switching is done
# by `orbnix apply`, run from a launchd user agent, because OrbStack belongs to the
# logged-in user and nix-darwin activates as root.
{orbLib}: {
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkOption types;

  cfg = config.virtualisation;
  orbCfg = cfg.orbstack;

  orbstackMachines = lib.filterAttrs (_: m: m.backend == "orbstack") cfg.machines;

  orbnix = pkgs.callPackage ../pkgs/orbnix {nix = config.nix.package;};

  manifest = orbLib.mkManifest {
    inherit pkgs;
    inherit (orbCfg) user uid builder onRemove;
    scope = "nix-darwin";
    machines = orbstackMachines;
  };

  machineModule = {
    options = {
      backend = mkOption {
        type = types.enum ["orbstack"];
        default = "orbstack";
        description = "Virtualisation backend that runs this machine. Only OrbStack is implemented.";
      };
      autoStart = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Whether `orbnix apply` starts the machine when it is stopped. A stopped
          machine with this off is left alone, and so is not updated.
        '';
      };
      cpus = mkOption {
        type = types.nullOr types.ints.positive;
        default = null;
        description = "CPU core limit. `null` leaves OrbStack's setting untouched.";
      };
      memory = mkOption {
        type = types.nullOr types.ints.positive;
        default = null;
        example = 4096;
        description = "Memory limit in MiB. `null` leaves OrbStack's setting untouched.";
      };
      isolated = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Whether the machine is cut off from the Mac: no files under `/mnt/mac`, no
          `mac` command and no SSH agent. Changing this restarts a running machine.
        '';
      };
      isolateNetwork = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Whether an isolated machine is also blocked from the Mac's addresses and from
          other machines. The internet stays reachable. Needs `isolated`. Changing this
          restarts a running machine.
        '';
      };
      config = mkOption {
        type = types.deferredModule;
        default = {};
        example = lib.literalExpression ''
          { pkgs, ... }: {
            services.postgresql.enable = true;
          }
        '';
        description = "NixOS configuration of the machine.";
      };
    };
  };
in {
  options.virtualisation = {
    machines = mkOption {
      type = types.attrsOf (types.submodule machineModule);
      default = {};
      description = ''
        NixOS machines to run on this Mac. What happens to a machine that is
        removed from this set is decided by
        {option}`virtualisation.orbstack.onRemove`.
      '';
    };

    orbstack = {
      user = mkOption {
        type = types.str;
        default = config.system.primaryUser;
        defaultText = lib.literalExpression "config.system.primaryUser";
        description = "macOS user that runs OrbStack. Becomes the default user of each machine.";
      };
      uid = mkOption {
        type = types.int;
        default = 501;
        description = "UID of that user on macOS.";
      };
      builder = mkOption {
        type = types.str;
        default = "orbnix-builder";
        description = ''
          Name of the Alpine machine used to build the image of a machine that does
          not exist yet. It is created on demand and kept.
        '';
      };
      onRemove = mkOption {
        type = types.enum ["keep" "stop" "delete"];
        default = "stop";
        description = ''
          What happens to a machine that this module created once it is no longer
          declared in {option}`virtualisation.machines`:

          - `keep`: nothing; it keeps running.
          - `stop`: it is stopped and its disk is kept, like a removed NixOS
            container. Declaring it again brings it back with its data.
          - `delete`: it is deleted together with its data.

          Machines that were not created by this module are never stopped or
          deleted, whatever their name.
        '';
      };
      orbPath = mkOption {
        type = types.str;
        default = "/usr/local/bin";
        description = "Directory containing the `orb` command of the installed OrbStack app.";
      };
      manifest = mkOption {
        type = types.package;
        readOnly = true;
        description = "The manifest `orbnix apply` is run with.";
      };
    };
  };

  # Not conditional on machines being declared: removing the last machine must
  # still run `orbnix apply`, or it would never be stopped or deleted. With no
  # machines declared and none created earlier, apply does nothing and does not
  # start OrbStack.
  config = {
    virtualisation.orbstack.manifest = manifest;

    environment.systemPackages = [orbnix];

    # The agent's definition changes whenever the manifest does, so nix-darwin
    # reloads it on activation and RunAtLoad applies the new manifest.
    launchd.user.agents.orbnix = {
      serviceConfig = {
        ProgramArguments = ["${orbnix}/bin/orbnix" "apply" "${manifest}"];
        RunAtLoad = true;
        ProcessType = "Background";
        EnvironmentVariables.PATH = "${orbCfg.orbPath}:/usr/bin:/bin";
        StandardOutPath = "/tmp/orbnix-${orbCfg.user}.log";
        StandardErrorPath = "/tmp/orbnix-${orbCfg.user}.log";
      };
    };
  };
}
