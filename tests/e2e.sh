#!/usr/bin/env bash
# End-to-end test against a real OrbStack. Run from the repository root:
#
#   tests/e2e.sh            # leaves the builder machine in place for the next run
#   tests/e2e.sh --clean    # also deletes the builder machine
#
# Creates the machine `orbnix-e2e` and the builder `orbnix-e2e-builder`, and deletes
# `orbnix-e2e` when it finishes, whether it passed or failed.
set -euo pipefail

M="orbnix-e2e"
B="orbnix-e2e-builder"
clean=no
[ "${1:-}" = --clean ] && clean=yes

steps=0
passed=0
step() {
  steps=$((steps + 1))
  echo "e2e: [$steps] $*" >&2
}
ok() { passed=$((passed + 1)); }
fail() {
  echo "e2e: FAIL at step $steps: $*" >&2
  echo "e2e: $passed of $steps steps passed" >&2
  exit 1
}
refuse() {
  echo "e2e: refuse: $*" >&2
  exit 2
}

exists() { orb list -f json | jq -e --arg n "$1" 'any(.[]; .name == $n)' > /dev/null; }
port_open() { nc -z -G 3 "$1" "$2" > /dev/null 2>&1; }
sql() { orb -m "$M" -u postgres psql -qAt -c "$1"; }

[ -f flake.nix ] && [ -d pkgs/orbnix ] || refuse "run this from the repository root"
command -v orb > /dev/null || refuse "orb not found"
[ "$(orb status)" = Running ] || refuse "OrbStack is not running"
exists "$M" && refuse "machine '$M' already exists; delete it first with: orb delete -f $M"

# A private record of created machines, so the test never reads or writes the
# record of a real setup.
ORBNIX_STATE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/orbnix-e2e-state.XXXXXX")
export ORBNIX_STATE_DIR

state_of() { orb list -f json | jq -r --arg n "$1" '[.[] | select(.name == $n)] | if length == 0 then "absent" else .[0].state end'; }
recorded() { jq -e --arg n "$1" 'has($n)' "$ORBNIX_STATE_DIR/e2e.json" > /dev/null 2>&1; }

cleanup() {
  rm -rf "$ORBNIX_STATE_DIR"
  if exists "$M"; then orb delete -f "$M" > /dev/null 2>&1 || true; fi
  if [ "$clean" = yes ] && exists "$B"; then orb delete -f "$B" > /dev/null 2>&1 || true; fi
}
trap cleanup EXIT

step "build orbnix and both manifests"
orbnix="$(nix build .#orbnix --no-link --print-out-paths)/bin/orbnix"
v1=$(nix build --impure .#e2e.v1 --no-link --print-out-paths)
v2=$(nix build --impure .#e2e.v2 --no-link --print-out-paths)
isolated=$(nix build --impure .#e2e.isolated --no-link --print-out-paths)
rm_keep=$(nix build --impure .#e2e.removedKeep --no-link --print-out-paths)
rm_stop=$(nix build --impure .#e2e.removedStop --no-link --print-out-paths)
rm_delete=$(nix build --impure .#e2e.removedDelete --no-link --print-out-paths)
[ -x "$orbnix" ] && [ -f "$v1" ] && [ -f "$v2" ] || fail "build outputs missing"
[ -f "$rm_keep" ] && [ -f "$rm_stop" ] && [ -f "$rm_delete" ] || fail "removal manifests missing"
[ "$(jq -r ".machines[\"$M\"].drv" "$v1")" != "$(jq -r ".machines[\"$M\"].drv" "$v2")" ] || fail "v1 and v2 are the same system"
ok

step "status before create reports the machine absent and exits non-zero"
if out=$("$orbnix" status "$v1" 2> /dev/null); then fail "status succeeded with no machine"; fi
[ "$(printf '%s\n' "$out" | cut -f3)" = absent ] || fail "status printed: $out"
ok

step "apply v1 creates the machine"
t0=$(date +%s)
"$orbnix" apply "$v1" || fail "apply v1 exited $?"
echo "e2e:     created in $(($(date +%s) - t0))s" >&2
[ "$(orb list -f json | jq -r --arg n "$M" '.[] | select(.name == $n) | .image.distro')" = nixos ] || fail "machine is not listed as nixos"
ok

step "the machine runs the manifest's system"
want=$(jq -r ".machines[\"$M\"].out" "$v1")
have=$(orb -m "$M" readlink -f /run/current-system)
[ "$have" = "$want" ] || fail "running $have, manifest says $want"
"$orbnix" status "$v1" > /dev/null 2>&1 || fail "status does not report in sync"
ok

step "default user, shared files and plain 'orb -m' commands work"
[ "$(orb -m "$M" whoami)" = "$USER" ] || fail "default user is not $USER"
[ "$(orb -m "$M" id -u)" = "$(id -u)" ] || fail "uid differs from the macOS uid"
orb -m "$M" test -d "/mnt/mac/Users/$USER" || fail "/mnt/mac/Users/$USER is not visible"
[ "$(orb -m "$M" bash -c 'systemctl --failed --no-legend | wc -l')" = 0 ] || fail "there are failed units"
ok

step "memory limit from the manifest is set"
[ "$(orb config show | sed -n "s/^machine\.$M\.memory_mib: //p")" = 2048 ] || fail "memory_mib is not 2048"
ok

step "postgres is reachable from macOS by IP and holds data"
ip=$(orb info "$M" | awk '/^IPv4/{print $2}')
[ -n "$ip" ] || fail "no IPv4 address"
port_open "$ip" 5432 || fail "5432 closed on $ip"
port_open "$ip" 6379 && fail "6379 is open before v2 was applied"
[ "$(sql "create table t(v text); insert into t values ('kept'); select count(*) from t;")" = 1 ] || fail "insert failed"
ok

step "applying v1 again changes nothing"
log=$("$orbnix" apply "$v1" 2>&1) || fail "second apply v1 exited $?"
printf '%s\n' "$log" | grep -q "$M: up to date" || fail "expected 'up to date', got: $log"
ok

step "apply v2 updates in place"
t0=$(date +%s)
"$orbnix" apply "$v2" || fail "apply v2 exited $?"
echo "e2e:     updated in $(($(date +%s) - t0))s" >&2
[ "$(orb -m "$M" readlink -f /run/current-system)" = "$(jq -r ".machines[\"$M\"].out" "$v2")" ] || fail "not running the v2 system"
port_open "$ip" 6379 || fail "6379 closed after v2"
[ "$(sql 'select v from t;')" = kept ] || fail "row lost in the update"
if "$orbnix" status "$v1" > /dev/null 2>&1; then fail "status says in sync with v1 after v2 was applied"; fi
ok

step "restart keeps the system and the data"
orb restart "$M" > /dev/null
for _ in $(seq 1 30); do
  port_open "$ip" 5432 && break
  sleep 1
done
port_open "$ip" 5432 || fail "5432 closed 30s after restart"
[ "$(sql 'select v from t;')" = kept ] || fail "row lost in the restart"
"$orbnix" status "$v2" > /dev/null 2>&1 || fail "status does not report in sync after restart"
ok

step "isolating a running machine takes effect and keeps its data"
orb -m "$M" bash -c 'mac true' > /dev/null 2>&1 || fail "the machine cannot run commands on the Mac before it is isolated"
orb -m "$M" id -nG | grep -qw wheel || fail "the user is not in wheel before admin is turned off"
"$orbnix" apply "$isolated" || fail "apply isolated exited $?"
orb -m "$M" test -d "/mnt/mac/Users/$USER" && fail "/mnt/mac/Users/$USER is still visible"
orb -m "$M" bash -c 'mac true' > /dev/null 2>&1 && fail "the machine can still run commands on the Mac"
orb -m "$M" id -nG | grep -qw wheel && fail "the user is still in wheel"
orb -m "$M" bash -c 'nix build --no-link --impure --expr "derivation { name = \"t\"; system = \"aarch64-linux\"; builder = \"/bin/sh\"; args = [\"-c\" \"echo \$RANDOM > \$out\"]; }"' > /dev/null 2>&1 || fail "Nix cannot build in the isolated machine"
[ "$(sql 'select v from t;')" = kept ] || fail "row lost when the machine was isolated"
"$orbnix" status "$isolated" > /dev/null 2>&1 || fail "status does not report in sync"
[ "$(orb -m "$M" bash -c 'systemctl --failed --no-legend | wc -l')" = 0 ] || fail "there are failed units in the isolated machine"
ok

step "applying the isolated manifest again does not restart the machine"
log=$("$orbnix" apply "$isolated" 2>&1) || fail "second apply isolated exited $?"
printf '%s\n' "$log" | grep -q restarting && fail "it restarted without a change: $log"
ok

step "a machine created as isolated is isolated from its first start"
orb delete -f "$M" > /dev/null
"$orbnix" apply "$isolated" || fail "apply isolated exited $?"
[ "$(orb list -f json | jq -c --arg n "$M" '.[] | select(.name == $n) | .config | [.isolated, .isolate_network, .forward_ssh_agent]')" = '[true,true,false]' ] || fail "OrbStack does not list it as isolated"
orb -m "$M" test -d "/mnt/mac/Users/$USER" && fail "/mnt/mac/Users/$USER is visible"
sql "create table t(v text); insert into t values ('kept');" || fail "insert failed"
ok

step "the created machine is recorded, the builder is not"
recorded "$M" || fail "$M is not in the record of created machines"
recorded "$B" && fail "the builder is in the record of created machines"
ok

step "removed with onRemove=keep: left running"
"$orbnix" apply "$rm_keep" || fail "apply exited $?"
[ "$(state_of "$M")" = running ] || fail "machine is $(state_of "$M"), expected running"
ok

step "removed with onRemove=stop: stopped, not deleted"
"$orbnix" apply "$rm_stop" || fail "apply exited $?"
[ "$(state_of "$M")" = stopped ] || fail "machine is $(state_of "$M"), expected stopped"
recorded "$M" || fail "a stopped machine was dropped from the record"
ok

step "declared again without isolation: comes back with its data and with the Mac"
"$orbnix" apply "$v2" || fail "apply v2 exited $?"
orb -m "$M" test -d "/mnt/mac/Users/$USER" || fail "/mnt/mac/Users/$USER is not visible again"
[ "$(state_of "$M")" = running ] || fail "machine is $(state_of "$M"), expected running"
[ "$(sql 'select v from t;')" = kept ] || fail "row lost across stop and re-declare"
ok

step "a machine orbnix did not create is never deleted"
# The builder is such a machine. Give the record a wrong id for a second one too:
# an existing machine whose id differs from the recorded one must be left alone.
jq --arg n "$B" '.[$n] = "NOT-THE-REAL-ID"' "$ORBNIX_STATE_DIR/e2e.json" > "$ORBNIX_STATE_DIR/e2e.json.new"
mv "$ORBNIX_STATE_DIR/e2e.json.new" "$ORBNIX_STATE_DIR/e2e.json"
"$orbnix" apply "$rm_delete" || fail "apply exited $?"
[ "$(state_of "$B")" != absent ] || fail "the builder was deleted although orbnix did not create it"
recorded "$B" && fail "the mismatched record for the builder was kept"
ok

step "removed with onRemove=delete: the machine orbnix created is gone"
[ "$(state_of "$M")" = absent ] || fail "machine is $(state_of "$M"), expected absent"
recorded "$M" && fail "the deleted machine is still in the record"
ok

step "nothing left to do: apply is a no-op that succeeds"
log=$("$orbnix" apply "$rm_delete" 2>&1) || fail "apply exited $?"
printf '%s\n' "$log" | grep -q "nothing to do" || fail "expected 'nothing to do', got: $log"
ok

echo "e2e: $passed of $steps steps passed" >&2
[ "$passed" -eq "$steps" ]
