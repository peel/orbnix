#!/usr/bin/env bash
# Probe the installed OrbStack. Run it after each OrbStack update:
#
#   tests/upstream-create.sh
#
# 1. Does `orb create nixos` work (orbstack/orbstack#2855)?
# 2. Has the NixOS configuration OrbStack generates changed since
#    modules/guest.nix was written from it? The generated files are compared, with
#    your user name and UID normalised, against the hashes in
#    tests/orbstack-generated.sha256. The files are saved to ./orbstack-generated/
#    so a change can be diffed and carried into modules/guest.nix.
#
# Creates and deletes the machine `orbnix-probe` once per case.
# Exit 0: every case created a working NixOS machine and the generated files are
# unchanged. Exit 1: a case failed, or the files changed. Exit 2: the probe could
# not run.
set -uo pipefail

M="orbnix-probe"
here=$(cd "$(dirname "$0")" && pwd)
baseline="$here/orbstack-generated.sha256"
saved="$PWD/orbstack-generated"
generated=(orbstack-defaults.nix orbstack.nix)

# Replace the values OrbStack fills in from the Mac, so the hash is the same for
# every user.
normalise() {
  U="$USER" I="$(id -u)" perl -pe 's/\b\Q$ENV{U}\E\b/\@USER\@/g; s/\buid = \Q$ENV{I}\E;/uid = \@UID\@;/g'
}

drift=unchecked
check_drift() {
  local f want got changed=()
  rm -rf "$saved"
  mkdir -p "$saved"
  for f in "${generated[@]}"; do
    orb -m "$M" cat "/etc/nixos/$f" 2> /dev/null | normalise > "$saved/$f"
    [ -s "$saved/$f" ] || {
      drift="could not read /etc/nixos/$f"
      return
    }
    want=$(awk -v f="$f" '$2 == f { print $1 }' "$baseline")
    [ -n "$want" ] || refuse "no hash for $f in $baseline"
    got=$(shasum -a 256 "$saved/$f" | cut -d' ' -f1)
    [ "$got" = "$want" ] || changed+=("$f")
  done
  if [ ${#changed[@]} -eq 0 ]; then
    drift=unchanged
  else
    drift="changed: ${changed[*]}"
  fi
}

refuse() {
  echo "probe: refuse: $*" >&2
  exit 2
}

exists() { orb list -f json | jq -e --arg n "$1" 'any(.[]; .name == $n)' > /dev/null; }
state() { orb list -f json | jq -r --arg n "$1" '.[] | select(.name == $n) | .state'; }

command -v orb > /dev/null || refuse "orb not found"
command -v jq > /dev/null || refuse "jq not found"
[ "$(orb status)" = Running ] || refuse "OrbStack is not running"
exists "$M" && refuse "machine '$M' already exists; delete it first with: orb delete -f $M"

work=$(mktemp -d)
trap 'orb delete -f "$M" > /dev/null 2>&1; rm -rf "$work"' EXIT

cat > "$work/configuration.nix" << 'EOF'
{pkgs, ...}: {
  imports = [/etc/nixos/orbstack-defaults.nix];
  environment.systemPackages = [pkgs.hello];
  environment.etc."orbnix-probe".text = "probe\n";
}
EOF

# One case per line: label, then the arguments of `orb create` before the name.
cases=(
  "default|nixos"
  "26.11|nixos:26.11"
  "unstable|nixos:unstable"
  "config|nixos --config $work/configuration.nix"
)

echo "probe: $(orb version | tr '\n' ' ')" >&2

total=${#cases[@]}
passed=0
failed=()
for c in "${cases[@]}"; do
  label=${c%%|*}
  # shellcheck disable=SC2206 # the arguments are split on purpose
  args=(${c#*|})
  log="$work/$label.log"
  echo "probe: [$label] orb create ${args[*]} $M" >&2

  reason=""
  if ! orb create "${args[@]}" "$M" > "$log" 2>&1; then
    reason="orb create failed: $(grep -v '^$' "$log" | tail -n 1)"
  elif [ "$(state "$M")" != running ]; then
    reason="machine state is '$(state "$M")', expected running"
  elif ! orb -m "$M" cat /etc/os-release 2> /dev/null | grep -q '^ID=nixos$'; then
    reason="machine is not NixOS"
  elif [ "$(orb -m "$M" id -un 2> /dev/null)" != "$USER" ]; then
    reason="default user is not '$USER'"
  elif [ "$label" = config ] && ! orb -m "$M" test -e /etc/orbnix-probe; then
    reason="--config was not applied"
  fi

  if [ -z "$reason" ]; then
    passed=$((passed + 1))
    echo "probe: [$label] ok" >&2
    [ "$label" = default ] && check_drift
  else
    failed+=("$label")
    echo "probe: [$label] FAIL: $reason" >&2
  fi

  orb delete -f "$M" > /dev/null 2>&1
  exists "$M" && refuse "could not delete '$M' after case '$label'"
done

echo "probe: $passed of $total cases created a working NixOS machine" >&2
[ ${#failed[@]} -eq 0 ] || echo "probe: failed cases: ${failed[*]}" >&2

case "$drift" in
  unchanged) echo "probe: generated NixOS configuration unchanged; modules/guest.nix is current" >&2 ;;
  unchecked) echo "probe: generated NixOS configuration not checked: the default case did not create a machine" >&2 ;;
  *) echo "probe: generated NixOS configuration $drift; compare $saved with modules/guest.nix, then update tests/orbstack-generated.sha256" >&2 ;;
esac

[ "$passed" -eq "$total" ] && [ "$drift" = unchanged ] && exit 0
exit 1
