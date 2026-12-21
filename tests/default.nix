{
  pkgs,
  orbLib,
  nix-darwin,
  darwinModule,
}: let
  user = "tester";

  postgres = {pkgs, ...}: {
    services.postgresql = {
      enable = true;
      package = pkgs.postgresql_17;
      enableTCPIP = true;
    };
    networking.firewall.allowedTCPPorts = [5432];
  };

  redis = {
    services.redis.servers.default = {
      enable = true;
      bind = null;
      port = 6379;
      settings.protected-mode = "no";
    };
    networking.firewall.allowedTCPPorts = [6379];
  };

  # The end-to-end manifests are built for whoever runs the test, so the machine's
  # default user matches the macOS user. This needs --impure.
  e2eUser = let
    u = builtins.getEnv "USER";
  in
    if u == ""
    then throw "orb-containers e2e manifests need --impure, to read $USER"
    else u;

  e2eBase = {
    inherit pkgs;
    user = e2eUser;
    builder = "orbnix-e2e-builder";
    scope = "e2e";
  };

  e2eManifest = modules:
    orbLib.mkManifest (e2eBase
      // {
        machines.orbnix-e2e = {
          memory = 2048;
          config.imports = modules;
        };
      });

  # The machine is no longer listed: what happens to it depends on onRemove.
  e2eRemoved = onRemove:
    orbLib.mkManifest (e2eBase
      // {
        inherit onRemove;
        machines = {};
      });

  darwin = nix-darwin.lib.darwinSystem {
    modules = [
      darwinModule
      {
        nixpkgs.hostPlatform = "aarch64-darwin";
        system.stateVersion = 6;
        system.primaryUser = user;
        virtualisation.machines = {
          db.config = postgres;
          cache = {
            autoStart = false;
            cpus = 2;
            config = redis;
          };
        };
      }
    ];
  };

  darwinNoMachines = nix-darwin.lib.darwinSystem {
    modules = [
      darwinModule
      {
        nixpkgs.hostPlatform = "aarch64-darwin";
        system.stateVersion = 6;
        system.primaryUser = user;
      }
    ];
  };

  badName = builtins.tryEval (builtins.seq
    (orbLib.mkManifest {
      inherit pkgs user;
      machines."Bad_Name".config = {};
    }).outPath
    true);

  badOnRemove = builtins.tryEval (builtins.seq
    (orbLib.mkManifest {
      inherit pkgs user;
      onRemove = "explode";
      machines = {};
    }).outPath
    true);

  agent = darwin.config.launchd.user.agents.orbnix.serviceConfig;
in {
  e2e = {
    v1 = e2eManifest [postgres];
    v2 = e2eManifest [postgres redis];
    removedKeep = e2eRemoved "keep";
    removedStop = e2eRemoved "stop";
    removedDelete = e2eRemoved "delete";
  };

  checks = {
    orbnix = pkgs.callPackage ../pkgs/orbnix {};

    # Building this instantiates both guests on macOS; it must not build them.
    manifest =
      pkgs.runCommand "orb-containers-manifest-check" {
        nativeBuildInputs = [pkgs.jq];
        manifest = darwin.config.virtualisation.orbstack.manifest;
        agentArgs = builtins.toJSON agent.ProgramArguments;
        emptyManifest = darwinNoMachines.config.virtualisation.orbstack.manifest;
        emptyAgentArgs = builtins.toJSON darwinNoMachines.config.launchd.user.agents.orbnix.serviceConfig.ProgramArguments;
        badOnRemoveRejected = builtins.toJSON (!badOnRemove.success);
        badNameRejected = builtins.toJSON (!badName.success);
      } ''
        fail() { echo "FAIL: $*" >&2; exit 1; }
        count=0
        t() { count=$((count + 1)); }

        n=$(jq '.machines | length' "$manifest")
        t
        [ "$n" = 2 ] || fail "manifest has $n machines, expected 2"

        for m in db cache; do
          drv=$(jq -r --arg m "$m" '.machines[$m].drv' "$manifest")
          sys=$(jq -r --arg m "$m" '.machines[$m].out' "$manifest")
          t
          case "$drv" in /nix/store/*-nixos-system-"$m"-*.drv) ;; *) fail "$m: drv is '$drv'" ;; esac
          t
          case "$sys" in /nix/store/*-nixos-system-"$m"-*) ;; *) fail "$m: out is '$sys'" ;; esac
        done

        # Two different configs must give two different systems. A check that
        # only looked at the shape would pass if every machine got the same one.
        t
        [ "$(jq -r '.machines.db.drv' "$manifest")" != "$(jq -r '.machines.cache.drv' "$manifest")" ] \
          || fail "db and cache evaluate to the same system"

        t
        [ "$(jq -r '.user' "$manifest")" = ${user} ] || fail "user is not ${user}"
        t
        [ "$(jq -r '.machines.db.autoStart' "$manifest")" = true ] || fail "db.autoStart should default to true"
        t
        [ "$(jq -r '.machines.cache.autoStart' "$manifest")" = false ] || fail "cache.autoStart should be false"
        t
        [ "$(jq -r '.machines.cache.cpus' "$manifest")" = 2 ] || fail "cache.cpus should be 2"
        t
        [ "$(jq -r '.machines.db.cpus' "$manifest")" = null ] || fail "db.cpus should be null"

        t
        [ "$(echo "$agentArgs" | jq -r '.[1]')" = apply ] || fail "agent does not run 'apply'"
        t
        [ "$(echo "$agentArgs" | jq -r '.[2]')" = "$manifest" ] || fail "agent is not given this manifest"

        t
        [ "$(jq -r '.scope' "$manifest")" = nix-darwin ] || fail "scope is not nix-darwin"
        t
        [ "$(jq -r '.onRemove' "$manifest")" = stop ] || fail "onRemove should default to stop"

        # With no machines declared the agent must still exist and get an empty
        # manifest, or removing the last machine would never stop or delete it.
        t
        [ "$(jq '.machines | length' "$emptyManifest")" = 0 ] || fail "empty config gives a non-empty manifest"
        t
        [ "$(echo "$emptyAgentArgs" | jq -r '.[2]')" = "$emptyManifest" ] || fail "agent is not given the empty manifest"
        t
        [ "$badOnRemoveRejected" = true ] || fail "an invalid onRemove was accepted"
        t
        [ "$badNameRejected" = true ] || fail "an invalid machine name was accepted"

        echo "$count of $count assertions passed" > $out
      '';
  };
}
