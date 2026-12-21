#!/usr/bin/env bash
# Probe for orbstack/orbstack#2855: does `orb create nixos` work on the installed
# OrbStack? Run it after each OrbStack update:
#
#   tests/upstream-create.sh
#
# Creates and deletes the machine `orbnix-probe` once per case.
# Exit 0: every case created a working NixOS machine. Exit 1: at least one case
# failed. Exit 2: the probe could not run.
set -uo pipefail

M="orbnix-probe"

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
  else
    failed+=("$label")
    echo "probe: [$label] FAIL: $reason" >&2
  fi

  orb delete -f "$M" > /dev/null 2>&1
  exists "$M" && refuse "could not delete '$M' after case '$label'"
done

echo "probe: $passed of $total cases created a working NixOS machine" >&2
[ "$passed" -eq "$total" ] && exit 0
echo "probe: failed cases: ${failed[*]}" >&2
exit 1
