# NixOS module for a guest running as an OrbStack machine.
#
# This reproduces what OrbStack 2.3.0 generates in /etc/nixos/orbstack-defaults.nix
# and /etc/nixos/orbstack.nix, so a system can be evaluated on the Mac before the
# machine exists. Those generated files are host-specific and OrbStack says it will
# overwrite them, so this copy can drift: compare against a fresh machine when
# OrbStack is upgraded.
{
  config,
  lib,
  modulesPath,
  ...
}: let
  cfg = config.orbstack.guest;

  # Units whose watchdog OrbStack disables, because the machine can be frozen
  # while the Mac sleeps.
  watchdogUnits = [
    "systemd-oomd"
    "systemd-userdbd"
    "systemd-udevd"
    "systemd-timesyncd"
    "systemd-timedated"
    "systemd-portabled"
    "systemd-nspawn@"
    "systemd-machined"
    "systemd-localed"
    "systemd-logind"
    "systemd-journald@"
    "systemd-journald"
    "systemd-journal-remote"
    "systemd-journal-upload"
    "systemd-importd"
    "systemd-hostnamed"
    "systemd-homed"
  ];
in {
  imports = ["${modulesPath}/virtualisation/lxc-container.nix"];

  options.orbstack.guest = {
    user = lib.mkOption {
      type = lib.types.str;
      description = "Default user of the machine. OrbStack expects it to match the macOS user.";
    };
    uid = lib.mkOption {
      type = lib.types.int;
      default = 501;
      description = "UID of the default user. Must match the macOS UID for shared files to be writable.";
    };
    admin = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether the default user is in `wheel`, and so may use sudo. From the Mac,
        `orb -m <machine> -u root` works either way.
      '';
    };
  };

  config = {
    users = {
      users.${cfg.user} = {
        inherit (cfg) uid;
        extraGroups = lib.optional cfg.admin "wheel" ++ ["orbstack" "audio"];
        # isNormalUser would reject a UID below 1000.
        isSystemUser = true;
        group = "users";
        createHome = true;
        home = "/home/${cfg.user}";
        homeMode = "700";
        useDefaultShell = true;
      };
      groups.orbstack.gid = 67278;
      # OrbStack's generated config warns that `true` here "leads to a few nasty bugs".
      mutableUsers = lib.mkDefault false;
    };

    security.sudo.wheelNeedsPassword = lib.mkDefault false;

    networking = {
      dhcpcd.enable = lib.mkDefault false;
      useDHCP = lib.mkDefault false;
      useHostResolvConf = lib.mkDefault false;
      resolvconf.enable = false;
      # OrbStack uses SLAAC exclusively.
      dhcpcd.extraConfig = ''
        noarp
        noipv6
      '';
    };

    systemd = {
      network = {
        enable = lib.mkDefault true;
        networks."50-eth0" = {
          matchConfig.Name = "eth0";
          networkConfig = {
            DHCP = "ipv4";
            IPv6AcceptRA = true;
          };
          linkConfig.RequiredForOnline = "routable";
        };
      };

      # `orb -m <machine> <cmd>` runs with a generic FHS PATH on an imported
      # machine, with no NixOS directories in it. These two entries are on that
      # PATH and unused on NixOS.
      tmpfiles.rules = [
        "L+ /usr/local/bin - - - - /run/current-system/sw/bin"
        "L+ /usr/local/sbin - - - - /run/wrappers/bin"
      ];

      services =
        lib.genAttrs watchdogUnits (_: {serviceConfig.WatchdogSec = 0;})
        // {
          systemd-networkd.serviceConfig.WatchdogSec = lib.mkIf config.systemd.network.enable 0;
        };
    };

    services = {
      resolved.enable = false;
      # OrbStack provides its own SSH endpoint. lxc-instance-common.nix enables
      # sshd with mkDefault, so this has to outrank that while staying overridable.
      openssh.enable = lib.mkOverride 900 false;
    };

    programs.ssh.extraConfig = ''
      Include /opt/orbstack-guest/etc/ssh_config
    '';

    environment = {
      etc."resolv.conf".source = "/opt/orbstack-guest/etc/resolv.conf";
      etc."orbnix-managed".text = "managed by orbnix\n";

      # Puts OrbStack's guest tools (`mac`, `open`, ...) on PATH in login shells.
      shellInit = ''
        if [ -e /opt/orbstack-guest/etc/profile-early ]; then
          . /opt/orbstack-guest/etc/profile-early
          . /opt/orbstack-guest/etc/profile-late
        fi
      '';
    };

    nix.settings = {
      # OrbStack runs x86 binaries through Rosetta.
      extra-platforms = ["x86_64-linux" "i686-linux"];
      experimental-features = ["nix-command" "flakes"];
    };

    system.stateVersion = lib.mkDefault config.system.nixos.release;
  };
}
