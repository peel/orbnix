# orbnix

NixOS machines declared in your nix-darwin configuration, running on
[OrbStack](https://orbstack.dev). Like NixOS's `containers.<name>`, for the Mac.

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

**Status: early.** Tested against OrbStack 2.3.0 on one Mac. See
[Known limits](#known-limits).

## Setup

Add the flake input, import the module as above, and switch:

```nix
inputs.orbnix.url = "github:peel/orbnix";
```

`darwin-rebuild switch` returns before the machine is ready, because a background
agent builds it. Creating a machine takes a few minutes. Watch it with:

```sh
tail -f /tmp/orbnix-$USER.log   # done at "1 of 1 machines in sync"
```

## Using a machine

```sh
orb -m database             # shell as your user
orb -m database psql        # run one command
orb -m database -u root     # shell as root
ssh database@orb
```

- **Services** are at `<name>.orb.local` from the Mac, for example
  `psql -h database.orb.local`. Open the port in the machine's firewall first.
- **Mac files** are at `/mnt/mac` in the machine. `mac <command>` runs a command on
  the Mac.
- **The user** has your macOS name and UID, with passwordless `sudo`.

## Changing a machine

Edit its `config` and switch again. The machine is updated in place and keeps its
data.

Changes made by hand inside the machine, such as `nix-env -i` or edits under
`/etc`, can be lost on the next switch.

## Removing a machine

Remove it from your configuration, or comment it out, and switch. By default the
machine is **stopped and its disk is kept**, so a deleted line cannot destroy a
database. Declaring it again brings it back with its data.

To free the disk, delete it yourself. This is safe at any time:

```sh
orb delete -f <name>
```

`virtualisation.orbstack.onRemove` changes the default:

| Value | A machine that is no longer declared is |
|---|---|
| `"stop"` (default) | stopped, disk kept |
| `"keep"` | left running |
| `"delete"` | deleted with its data |

Only machines that orbnix created are ever stopped or deleted. It tracks them in
`~/.local/state/orbnix/`.

The helper machine `orbnix-builder` also stays in `orb list`, stopped. It builds new
machines, holds nothing you need, and is recreated if you delete it.

## Options

Per machine, under `virtualisation.machines.<name>`:

| Option | Default | Meaning |
|---|---|---|
| `config` | `{}` | NixOS configuration of the machine |
| `autoStart` | `true` | Start the machine on switch and login if it is stopped |
| `cpus` | `null` | CPU core limit |
| `memory` | `null` | Memory limit in MiB |

For all machines, under `virtualisation.orbstack`:

| Option | Default | Meaning |
|---|---|---|
| `onRemove` | `"stop"` | See [Removing a machine](#removing-a-machine) |
| `user` | `system.primaryUser` | macOS user that runs OrbStack |
| `uid` | `501` | That user's UID |
| `builder` | `"orbnix-builder"` | Name of the helper machine |
| `orbPath` | `"/usr/local/bin"` | Directory containing `orb` |

Machine names use lowercase letters, digits and hyphens.

## How it works

1. Your darwin configuration evaluates each machine's NixOS system. This needs no
   Linux builder, and nothing is built on the Mac.
2. A launchd user agent runs `orbnix apply` after each switch and at login.
3. A new machine is built in the Alpine helper machine and brought in with
   `orb import`, so its first boot is already your configuration.
4. An existing machine builds its new system itself and switches to it.

## Known limits

- **Creation relies on an undocumented format**, the layout of `orb export` on
  OrbStack 2.3.0. The supported route, `orb create nixos`, fails on 2.3.0
  ([orbstack/orbstack#2855](https://github.com/orbstack/orbstack/issues/2855), fixed
  for the next version).
- **`modules/guest.nix` copies the configuration OrbStack generates** for a NixOS
  machine, and can drift when OrbStack changes.
- **Updating a machine in place is tested in `tests/e2e.sh`**, but not yet through
  the launchd agent. **More than one machine** is not tested at all.
- **The Mac's custom CA certificates are not copied** into machines.
- **aarch64 guests only**, each with its own Nix store.
- **On OrbStack 2.2.5**, `<name>.orb.local` stops answering for one to five minutes
  after a machine restarts. 2.3.0 fixes that.

## Development

```sh
direnv allow                # or: nix develop --impure
nix flake check             # lint and module evaluation
tests/e2e.sh                # creates and deletes machines on your OrbStack
tests/upstream-create.sh    # does `orb create nixos` work on this OrbStack?
```

`orbnix apply MANIFEST` also works without nix-darwin; `lib.mkManifest` builds the
manifest. See `tests/default.nix`.
