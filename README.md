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

**Status: early.** Tested against OrbStack 2.3.0 on one Mac. Updating a machine
through the launchd agent, and running more than one machine, are not tested yet.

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
- **The user** has your macOS name and UID, with passwordless `sudo` unless you turn
  it off; see [Isolating a machine](#isolating-a-machine).

## Changing a machine

Edit its `config` and switch again. The machine is updated in place and keeps its
data.

Changes made by hand inside the machine, such as `nix-env -i` or edits under
`/etc`, can be lost on the next switch.

## Isolating a machine

By default a machine can read and write your Mac files and run commands on your Mac.
To run something you do not trust, cut it off:

```nix
virtualisation.machines.sandbox = {
  isolated = true;                      # no Mac files, `mac` command or SSH agent
  isolateNetwork = true;                # no Mac addresses or other machines
  config.orbstack.guest.admin = false;  # no `sudo` for the machine's user
};
```

The internet stays reachable. Changing `isolated` or `isolateNetwork` restarts a
running machine, because OrbStack only applies them at the next start.

Two limits:

- All machines share OrbStack's Linux kernel, so this is weaker than a virtual
  machine for each of them.
- Nix builds inside an isolated machine run without Nix's own build sandbox, because
  OrbStack gives such a machine no kernel namespaces.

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
| `isolated` | `false` | Cut the machine off from the Mac |
| `isolateNetwork` | `false` | Also block the Mac's addresses and other machines; needs `isolated` |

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

Each machine includes `modules/guest.nix`, the settings OrbStack applies to the
NixOS machines it creates itself (default user, networking, integration). OrbStack
generates those settings inside a machine, so orbnix carries its own version in
order to evaluate a machine before it exists. `tests/upstream-create.sh` reports
when OrbStack's version changes.

## Known limits

- **aarch64 guests only.**
- **Each machine has its own Nix store** and builds its own system.
- **The Mac's custom CA certificates are not copied** into machines.

## Development

```sh
direnv allow                # or: nix develop --impure
nix flake check             # lint and module evaluation
tests/e2e.sh                # creates and deletes machines on your OrbStack
tests/upstream-create.sh    # after an OrbStack update; see below
```

`tests/upstream-create.sh` checks two things on the installed OrbStack. First,
whether `orb create nixos` works; on 2.3.0 it does not
([orbstack/orbstack#2855](https://github.com/orbstack/orbstack/issues/2855)), which
is why orbnix creates machines with `orb import`. Second, whether the NixOS
configuration OrbStack generates still matches the one `modules/guest.nix` was
written from.

`orbnix apply MANIFEST` also works without nix-darwin; `lib.mkManifest` builds the
manifest. See `tests/default.nix`.
