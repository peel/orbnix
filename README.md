# orbnix

Declarative NixOS machines for nix-darwin, running on [OrbStack](https://orbstack.dev).
The nix-darwin counterpart of NixOS's `containers.<name>`: you describe a NixOS
system in your darwin configuration and it runs as an OrbStack machine.

```nix
{
  imports = [inputs.orbnix.darwinModules.default];

  virtualisation.machines.database = {
    memory = 4096; # MiB
    config = {pkgs, ...}: {
      services.postgresql.enable = true;
      services.postgresql.enableTCPIP = true;
      networking.firewall.allowedTCPPorts = [5432];
    };
  };
}
```

## Status

Early. The `orbnix` CLI and the manifest it consumes are tested end to end against
OrbStack 2.3.0 (`tests/e2e.sh`). The nix-darwin module is tested by evaluation
(`nix flake check`) and has been activated by hand on one Mac, where the launchd
agent created one machine. Updating, removing and running several machines through
the agent are not yet tested.

## How it works

1. **Evaluate on the Mac.** Each machine's NixOS system is evaluated as part of your
   darwin configuration. Evaluation needs no Linux builder. The result is a manifest
   that names each system's derivation without building it.
2. **Build in Linux.** `orbnix apply MANIFEST` copies the derivation into an OrbStack
   machine and builds it there.
3. **Create by import.** For a machine that does not exist, the build happens in a
   small Alpine helper machine (`orbnix-builder`, created on demand). The result is
   packed as an OrbStack machine image and brought in with `orb import`, so the
   machine's first boot is already your configuration.
4. **Update in place.** For a machine that exists, the build happens in the machine
   itself, followed by `switch-to-configuration switch`. State on the machine's disk
   is kept.

The darwin module installs `orbnix` and a launchd user agent that runs
`orbnix apply` with the current manifest. It is a user agent because OrbStack
belongs to the logged-in user, while nix-darwin activates as root.

## Options

| Option | Default | Meaning |
|---|---|---|
| `virtualisation.machines.<name>.config` | `{}` | NixOS configuration of the machine |
| `virtualisation.machines.<name>.autoStart` | `true` | Start the machine on apply if it is stopped |
| `virtualisation.machines.<name>.cpus` | `null` | CPU core limit |
| `virtualisation.machines.<name>.memory` | `null` | Memory limit in MiB |
| `virtualisation.machines.<name>.backend` | `"orbstack"` | Only OrbStack is implemented |
| `virtualisation.orbstack.user` | `system.primaryUser` | macOS user that runs OrbStack |
| `virtualisation.orbstack.uid` | `501` | That user's UID |
| `virtualisation.orbstack.onRemove` | `"stop"` | What happens to a machine that is no longer declared: `keep`, `stop` or `delete` |
| `virtualisation.orbstack.builder` | `"orbnix-builder"` | Name of the Alpine helper machine |
| `virtualisation.orbstack.orbPath` | `"/usr/local/bin"` | Directory containing `orb` |

Machine names must match `[a-z0-9]([a-z0-9-]*[a-z0-9])?`.

## Using it without nix-darwin

```sh
nix build .#orbnix
manifest=$(nix build --impure .#e2e.v1 --no-link --print-out-paths)
./result/bin/orbnix apply "$manifest"
./result/bin/orbnix status "$manifest"
```

`lib.mkManifest` builds a manifest from a set of machines; see `tests/default.nix`.

## Removing a machine

`orbnix` keeps a record of the machines it created, in
`~/.local/state/orbnix/<scope>.json`. When a machine in that record is no longer
declared, `virtualisation.orbstack.onRemove` decides what happens:

- `stop` (default): the machine is stopped and its disk is kept, as with a removed
  NixOS container. Declaring it again brings it back with its data.
- `keep`: nothing happens.
- `delete`: the machine is deleted together with its data.

A machine that `orbnix` did not create is never stopped or deleted, even if it has
the name of one that was. If the record is lost, existing machines are simply left
alone.

### What is left behind

With the default `stop`, a removed machine still shows in `orb list` as `stopped`,
and so does a machine you only commented out. That is deliberate: removing a line
from your configuration should not destroy a database. To free the disk, delete
the machine yourself:

```sh
orb delete -f <name>
```

Deleting by hand is safe. `orbnix` drops the machine from its record on the next
apply, and a later machine with the same name is created from scratch.

To have removed machines deleted for you, set:

```nix
virtualisation.orbstack.onRemove = "delete";
```

The helper machine `orbnix-builder` also stays, stopped, so that the next machine
is created faster. It holds nothing you need: delete it whenever you like, and it
is created again when a new machine has to be built. `tests/e2e.sh` leaves its own
helper, `orbnix-e2e-builder`, unless run with `--clean`.

## Using a machine

### After a switch

`darwin-rebuild switch` returns before the machine is ready: the launchd agent does
the work in the background. Follow it with:

```sh
tail -f /tmp/orbnix-$USER.log
```

It is done when the log says `1 of 1 machines in sync`. Creating a machine takes a
few minutes, because its system is built first. `orb list` then shows it running.

### Getting in

```sh
orb -m database             # shell as your user
orb -m database psql        # run one command
orb -m database -u root     # shell as root
ssh database@orb            # OrbStack's SSH endpoint
```

The default user has your macOS name and UID, and passwordless `sudo`. The Mac's
files are at `/mnt/mac` in the machine, and `mac <command>` runs a command on the
Mac.

### Reaching its services

A service listening in the machine is at `<name>.orb.local` from the Mac, for
example `psql -h database.orb.local`. Open its port in the machine's configuration
with `networking.firewall.allowedTCPPorts`. The machine's IP is in `orb list`.

On OrbStack 2.2.5 the `.orb.local` name stops answering for one to five minutes
after a machine restarts; 2.3.0 fixes that.

### Changing it

Edit the machine's `config` and switch again. The agent builds the new system in
the machine and switches it in place; data on its disk is kept. Changes made by
hand in the machine, such as `nix-env -i` or edits under `/etc`, are not part of
the configuration and can be lost on the next switch.

### Stopping it

`orb stop <name>` and `orb start <name>` work as usual. With `autoStart = true`
(the default), the agent starts a stopped machine again on the next switch or
login. To take a machine away, see [Removing a machine](#removing-a-machine).

## Known limits

- **Depends on an undocumented format.** Creation imitates the file layout of
  `orb export`, read off OrbStack 2.3.0. A future OrbStack can change it. The
  supported route, `orb create nixos`, fails on 2.3.0
  ([orbstack/orbstack#2855](https://github.com/orbstack/orbstack/issues/2855)).
- **The guest module is a copy.** `modules/guest.nix` reproduces the configuration
  OrbStack 2.3.0 generates for a NixOS machine. It can drift when OrbStack changes.
- **Host CA certificates are not copied.** OrbStack adds the Mac's custom CA
  certificates to machines it creates itself; this module does not.
- **aarch64 guests only.**
- **Each machine has its own Nix store** and builds its own system.

## Development

```sh
direnv allow          # or: nix develop --impure
nix flake check       # CLI lint and module evaluation checks
tests/e2e.sh          # creates and deletes the machine orbnix-e2e on your OrbStack
```
