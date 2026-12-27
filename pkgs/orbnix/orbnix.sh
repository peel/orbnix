# orbnix: reconcile OrbStack machines with a manifest of NixOS systems.
#
# The manifest is produced by lib.mkManifest. For every machine it names a system
# derivation that was evaluated on the Mac and not built. orbnix copies that
# derivation into Linux, builds it there, and either imports it as a new machine or
# switches an existing machine to it.
#
# Exit status: 0 all machines in sync, 1 a machine failed, 2 refused (a precondition
# did not hold, nothing sensible could be done).

ORB="${ORBNIX_ORB:-orb}"
# PACK_IMAGE is substituted at build time.
PACK_IMAGE="${ORBNIX_PACK_IMAGE:-@packImage@}"

# `orb -m <machine> <cmd>` gives a PATH without NixOS directories, so name the
# shell absolutely and set PATH ourselves.
GUEST_SH=/run/current-system/sw/bin/bash
GUEST_PATH='export PATH=/run/wrappers/bin:/run/current-system/sw/bin:$PATH;'

log() { echo "orbnix: $*" >&2; }
refuse() {
  echo "orbnix: refuse: $*" >&2
  exit 2
}

usage() {
  cat >&2 <<'EOF'
usage: orbnix apply  MANIFEST   create or update every machine in the manifest, then
                                stop or delete machines orbnix created earlier that
                                the manifest no longer lists (per its onRemove)
       orbnix status MANIFEST   show each machine's state against the manifest
EOF
  exit 2
}

# --- manifest -----------------------------------------------------------------

MANIFEST=""

load_manifest() {
  MANIFEST="$1"
  [ -r "$MANIFEST" ] || refuse "manifest '$MANIFEST' is not readable"
  jq -e . "$MANIFEST" > /dev/null 2>&1 || refuse "manifest '$MANIFEST' is not valid JSON"
  local version
  version=$(jq -r '.version' "$MANIFEST")
  [ "$version" = 1 ] || refuse "manifest version is '$version', this orbnix understands 1"
  case "$(jq -r '.scope // ""' "$MANIFEST")" in
    "" | */* | .*) refuse "manifest scope '$(jq -r '.scope // ""' "$MANIFEST")' is not usable as a state file name" ;;
  esac
  command -v "$ORB" > /dev/null 2>&1 || refuse "'$ORB' not found on PATH; is OrbStack installed?"
}

mf() { jq -r "$1" "$MANIFEST"; }
mfield() { jq -r --arg n "$1" ".machines[\$n].$2 // empty" "$MANIFEST"; }
# A setting that a manifest of an older orbnix does not have counts as false.
mbool() { jq -r --arg n "$1" ".machines[\$n].$2 // false" "$MANIFEST"; }

machine_names() { jq -r '.machines | keys[]' "$MANIFEST"; }

# --- record of machines orbnix created ----------------------------------------
#
# One JSON object per manifest scope, mapping machine name to the OrbStack id it
# had when orbnix created it. Only machines in this record are ever stopped or
# deleted on removal. The id guards against a machine that was deleted and
# recreated by hand under the same name.

state_file() {
  printf '%s/%s.json' "${ORBNIX_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/orbnix}" "$(mf .scope)"
}

state_read() {
  local f
  f=$(state_file)
  if [ -f "$f" ]; then
    jq -e 'type == "object"' "$f" > /dev/null 2>&1 || refuse "state file '$f' is not a JSON object; fix or remove it"
    cat "$f"
  else
    echo '{}'
  fi
}

state_write() {
  local f tmp
  f=$(state_file)
  mkdir -p "$(dirname "$f")"
  tmp="$f.tmp.$$"
  cat > "$tmp"
  mv "$tmp" "$f"
}

state_record() { state_read | jq --arg n "$1" --arg id "$2" '.[$n] = $id' | state_write; }
state_forget() { state_read | jq --arg n "$1" 'del(.[$n])' | state_write; }

# Names orbnix created in this scope that the manifest no longer lists.
removed_names() {
  state_read | jq -r --slurpfile m "$MANIFEST" 'keys[] | select(. as $n | $m[0].machines | has($n) | not)'
}

# --- OrbStack -----------------------------------------------------------------

ensure_orbstack() {
  local i
  if [ "$("$ORB" status 2> /dev/null)" != Running ]; then
    log "OrbStack is not running, starting it"
    "$ORB" start > /dev/null 2>&1 || true
    for i in $(seq 1 60); do
      [ "$("$ORB" status 2> /dev/null)" = Running ] && break
      sleep 1
    done
  fi
  [ "$("$ORB" status 2> /dev/null)" = Running ] || refuse "OrbStack is not running and did not start within 60s"
}

# Prints: absent, or the state OrbStack reports (running, stopped, ...).
machine_state() {
  "$ORB" list -f json | jq -r --arg n "$1" \
    '[.[] | select(.name == $n)] | if length == 0 then "absent" else .[0].state end'
}

machine_id() {
  "$ORB" list -f json | jq -r --arg n "$1" '.[] | select(.name == $n) | .id'
}

machine_distro() {
  "$ORB" list -f json | jq -r --arg n "$1" '.[] | select(.name == $n) | .image.distro'
}

guest() {
  local m="$1"
  shift
  "$ORB" -m "$m" -u root "$GUEST_SH" -c "$GUEST_PATH $*"
}

builder_exec() {
  local m="$1"
  shift
  "$ORB" -m "$m" -u root sh -c "$*"
}

ensure_running() {
  local m="$1" state
  state=$(machine_state "$m")
  [ "$state" != absent ] || refuse "machine '$m' does not exist"
  if [ "$state" != running ]; then
    log "$m: starting (was $state)"
    "$ORB" start "$m" > /dev/null
  fi
}

# Waits until the guest's systemd has finished booting. First boot of an imported
# image also has to load the Nix database, which must be done before any Nix use.
wait_booted() {
  local m="$1" i s=""
  for i in $(seq 1 120); do
    s=$(guest "$m" 'systemctl is-system-running' 2> /dev/null || true)
    case "$s" in
      running | degraded) return 0 ;;
    esac
    sleep 1
  done
  refuse "machine '$m' did not finish booting within 120s (systemd state: '${s:-unreachable}')"
}

set_limit() {
  local m="$1" key="$2" want="$3" have
  [ -n "$want" ] || return 0
  have=$("$ORB" config show | sed -n "s/^machine\.$m\.$key: //p")
  if [ "$have" != "$want" ]; then
    log "$m: setting $key to $want (was ${have:-unset})"
    "$ORB" config set "machine.$m.$key" "$want" > /dev/null
  fi
}

apply_limits() {
  set_limit "$1" cpu "$(mfield "$1" cpus)"
  set_limit "$1" memory_mib "$(mfield "$1" memoryMiB)"
}

isolation_of() {
  "$ORB" config show | grep -E "^machine\.$1\.(isolated|isolate_network): " || true
}

# OrbStack accepts a change of isolation on a running machine and shows it at once,
# but the machine keeps its access until it restarts.
apply_isolation() {
  local m="$1" before
  before=$(isolation_of "$m")
  set_limit "$m" isolated "$(mbool "$m" isolated)"
  # OrbStack only has this setting for an isolated machine.
  if [ "$(mbool "$m" isolated)" = true ]; then
    set_limit "$m" isolate_network "$(mbool "$m" isolateNetwork)"
  fi
  if [ "$(isolation_of "$m")" != "$before" ] && [ "$(machine_state "$m")" = running ]; then
    log "$m: restarting, so that the change of isolation takes effect"
    "$ORB" restart "$m" > /dev/null
  fi
}

# --- copying derivations into Linux -------------------------------------------

# push_closure KIND MACHINE DRV
# Copies the closure of DRV (derivations and sources, no outputs) from the Mac's
# store into MACHINE's store. KIND is "guest" or "builder" and picks how commands
# are run there.
push_closure() {
  local kind="$1" m="$2" drv="$3" run all missing total count present
  case "$kind" in
    guest) run=guest ;;
    builder) run=builder_exec ;;
    *) refuse "push_closure: unknown kind '$kind'" ;;
  esac

  [ -e "$drv" ] || refuse "$drv is not in the local store; build the manifest first"
  all=$(nix-store -qR "$drv")
  total=$(printf '%s\n' "$all" | grep -c .)

  # shellcheck disable=SC2016
  missing=$(printf '%s\n' "$all" | "$run" "$m" 'while read -r p; do [ -e "$p" ] || echo "$p"; done')
  count=$(printf '%s\n' "$missing" | grep -c . || true)

  if [ "$count" -gt 0 ]; then
    log "$m: copying $count of $total derivation closure paths"
    # shellcheck disable=SC2086
    nix-store --export $missing | "$run" "$m" 'nix-store --import > /dev/null'
  fi

  # shellcheck disable=SC2016
  present=$(printf '%s\n' "$all" | "$run" "$m" 'n=0; while read -r p; do [ -e "$p" ] && n=$((n+1)); done; echo $n')
  [ "$present" = "$total" ] || refuse "$m has $present of $total closure paths after copying"
}

# realise KIND MACHINE DRV -> prints the output path
realise() {
  local kind="$1" m="$2" drv="$3" run out options=""
  case "$kind" in
    guest)
      run=guest
      # An isolated machine has no kernel namespaces, which Nix's build sandbox needs.
      # The running system may still have the sandbox on, so say it here as well.
      if isolation_of "$m" | grep -q "isolated: true"; then options="--option sandbox false"; fi
      ;;
    builder) run=builder_exec ;;
    *) refuse "realise: unknown kind '$kind'" ;;
  esac
  log "$m: building $(basename "$drv")"
  if ! out=$("$run" "$m" "nix-store --realise $options $drv 2> /tmp/orbnix-realise.log"); then
    "$run" "$m" 'tail -n 30 /tmp/orbnix-realise.log' >&2 || true
    return 1
  fi
  out=$(printf '%s\n' "$out" | tail -n 1)
  case "$out" in
    /nix/store/*) printf '%s\n' "$out" ;;
    *)
      log "$m: build printed '$out', expected a store path"
      return 1
      ;;
  esac
}

# --- builder ------------------------------------------------------------------

ensure_builder() {
  local b="$1" state distro
  state=$(machine_state "$b")
  if [ "$state" = absent ]; then
    log "creating builder machine '$b' (alpine)"
    "$ORB" create alpine "$b" > /dev/null
  fi
  distro=$(machine_distro "$b")
  [ "$distro" = alpine ] || refuse "builder '$b' exists but is '$distro', expected alpine; rename it or set a different builder name"
  ensure_running "$b"
  if ! builder_exec "$b" 'command -v nix-store > /dev/null && command -v zstd > /dev/null && tar --version 2> /dev/null | grep -q GNU'; then
    log "$b: installing nix, GNU tar and zstd"
    builder_exec "$b" 'apk add --no-cache nix tar zstd > /dev/null'
  fi
  builder_exec "$b" 'nix-store --version > /dev/null' || refuse "builder '$b' has no working nix-store"
}

# --- image --------------------------------------------------------------------

# OrbStack machine ids are ULIDs.
ulid() {
  local alphabet=0123456789ABCDEFGHJKMNPQRSTVWXYZ ms out="" i
  ms=$(($(date +%s) * 1000))
  for ((i = 0; i < 10; i++)); do
    out="${alphabet:$((ms % 32)):1}$out"
    ms=$((ms / 32))
  done
  for ((i = 0; i < 16; i++)); do
    out+="${alphabet:$((RANDOM % 32)):1}"
  done
  printf '%s' "$out"
}

image_config() {
  local m="$1"
  jq -n \
    --arg id "$(ulid)" \
    --arg name "$m" \
    --arg user "$(mf .user)" \
    --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --argjson uid "$(id -u)" \
    --argjson gid "$(id -g)" \
    --argjson isolated "$(mbool "$m" isolated)" \
    --argjson isolateNetwork "$(mbool "$m" isolateNetwork)" \
    '{
      version: 1,
      record: {
        id: $id,
        name: $name,
        image: {distro: "nixos", version: "unstable", arch: "arm64", variant: "default"},
        config: {
          isolated: $isolated,
          forward_ssh_agent: ($isolated | not),
          isolate_network: $isolateNetwork,
          default_username: $user,
          http_port: 0,
          https_port: 0
        },
        os_release: {name: "NixOS", version_id: "", pretty_name: "NixOS"},
        builtin: false,
        state: "stopped"
      },
      exported_at: $now,
      host_uid: $uid,
      host_gid: $gid,
      source_fs: "btrfs",
      subvolumes: []
    }'
}

create_machine() {
  local m="$1" drv out b tmp size
  drv=$(mfield "$m" drv)
  b=$(mf .builder)

  ensure_builder "$b"
  push_closure builder "$b" "$drv"
  out=$(realise builder "$b" "$drv") || return 1
  [ "$out" = "$(mfield "$m" out)" ] || refuse "$m: builder produced $out but the manifest expects $(mfield "$m" out)"

  log "$m: packing image"
  image_config "$m" | builder_exec "$b" "mkdir -p /root/orbnix/$m/_orbstack/v1 && cat > /root/orbnix/$m/_orbstack/v1/config.json"
  builder_exec "$b" "NAME='$m'; OUT='$out'; $(cat "$PACK_IMAGE")"

  tmp=$(mktemp -d "${TMPDIR:-/tmp}/orbnix.XXXXXX")
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  builder_exec "$b" "cat /root/orbnix/$m/image.tar.zst" > "$tmp/$m.tar.zst"
  size=$(wc -c < "$tmp/$m.tar.zst" | tr -d ' ')
  [ "$size" -gt 0 ] || refuse "$m: image copied out of the builder is empty"
  builder_exec "$b" "rm -rf /root/orbnix/$m"

  log "$m: importing image ($((size / 1024 / 1024)) MiB)"
  "$ORB" import -n "$m" "$tmp/$m.tar.zst" > /dev/null
  rm -rf "$tmp"
  trap - EXIT

  [ "$(machine_state "$m")" != absent ] || refuse "$m: import reported success but the machine is absent"
  state_record "$m" "$(machine_id "$m")"
  apply_limits "$m"

  # The builder is only needed while creating machines.
  "$ORB" stop "$b" > /dev/null 2>&1 || log "could not stop builder '$b'; it is left running"
}

update_machine() {
  local m="$1" drv want have out
  drv=$(mfield "$m" drv)
  want=$(mfield "$m" out)

  have=$(guest "$m" 'readlink -f /run/current-system')
  if [ "$have" = "$want" ]; then
    log "$m: up to date"
    return 0
  fi

  push_closure guest "$m" "$drv"
  out=$(realise guest "$m" "$drv") || return 1
  [ "$out" = "$want" ] || refuse "$m: built $out but the manifest expects $want"

  log "$m: switching to $(basename "$out")"
  if ! guest "$m" "nix-env -p /nix/var/nix/profiles/system --set $out && $out/bin/switch-to-configuration switch > /tmp/orbnix-switch.log 2>&1"; then
    guest "$m" 'tail -n 40 /tmp/orbnix-switch.log' >&2 || true
    return 1
  fi

  have=$(guest "$m" 'readlink -f /run/current-system')
  [ "$have" = "$want" ] || refuse "$m: after switching, the running system is $have, expected $want"
}

apply_one() {
  local m="$1" state distro
  [ -n "$(mfield "$m" drv)" ] || refuse "machine '$m' is not in the manifest"

  state=$(machine_state "$m")
  if [ "$state" = absent ]; then
    create_machine "$m"
    state=$(machine_state "$m")
  else
    distro=$(machine_distro "$m")
    [ "$distro" = nixos ] || refuse "machine '$m' exists but is '$distro', not nixos; orbnix will not touch it"
    apply_limits "$m"
    apply_isolation "$m"
  fi

  if [ "$state" != running ] && [ "$(mfield "$m" autoStart)" != true ]; then
    log "$m: stopped and autoStart is off, leaving it stopped (its system is updated when it next runs under apply)"
    return 0
  fi

  ensure_running "$m"
  wait_booted "$m"
  update_machine "$m"
}

# remove_one NAME: act on a machine that orbnix created and the manifest dropped.
remove_one() {
  local m="$1" policy recorded current state
  policy=$(mf .onRemove)
  recorded=$(state_read | jq -r --arg n "$m" '.[$n]')
  state=$(machine_state "$m")

  if [ "$state" = absent ]; then
    log "$m: removed from the manifest and already gone"
    state_forget "$m"
    return 0
  fi

  current=$(machine_id "$m")
  if [ "$current" != "$recorded" ]; then
    log "$m: removed from the manifest, but the machine with that name is not the one orbnix created; leaving it"
    state_forget "$m"
    return 0
  fi

  case "$policy" in
    keep)
      log "$m: removed from the manifest; onRemove is keep, leaving it $state"
      ;;
    stop)
      if [ "$state" = running ]; then
        log "$m: removed from the manifest; stopping it (data is kept; delete with: orb delete $m)"
        "$ORB" stop "$m" > /dev/null
      else
        log "$m: removed from the manifest; already $state (data is kept; delete with: orb delete $m)"
      fi
      ;;
    delete)
      log "$m: removed from the manifest; deleting it and its data"
      "$ORB" delete -f "$m" > /dev/null
      [ "$(machine_state "$m")" = absent ] || refuse "$m: still present after delete"
      state_forget "$m"
      ;;
    *) refuse "manifest onRemove is '$policy', expected keep, stop or delete" ;;
  esac
}

cmd_apply() {
  local names removed total=0 ok=0 failed=() m rtotal=0 rok=0
  load_manifest "$1"
  names=$(machine_names)
  removed=$(removed_names)

  if [ -z "$names" ] && [ -z "$removed" ]; then
    log "nothing to do: the manifest lists no machines and orbnix created none in scope '$(mf .scope)'"
    return 0
  fi
  ensure_orbstack

  for m in $names; do
    total=$((total + 1))
    # A separate process per machine: `set -e` does not apply inside `if`, so a
    # function call here would run on past errors.
    if "$0" apply-one "$MANIFEST" "$m"; then
      ok=$((ok + 1))
    else
      failed+=("$m")
    fi
  done

  for m in $removed; do
    rtotal=$((rtotal + 1))
    if "$0" remove-one "$MANIFEST" "$m"; then
      rok=$((rok + 1))
    else
      failed+=("$m")
    fi
  done

  log "$ok of $total machines in sync"
  [ "$rtotal" -eq 0 ] || log "$rok of $rtotal removed machines handled (onRemove: $(mf .onRemove))"
  if [ "${#failed[@]}" -gt 0 ]; then
    log "failed: ${failed[*]}"
    return 1
  fi
}

cmd_status() {
  local names total=0 insync=0 m state have want mark
  load_manifest "$1"
  [ "$("$ORB" status 2> /dev/null)" = Running ] || refuse "OrbStack is not running"
  names=$(machine_names)

  for m in $names; do
    total=$((total + 1))
    state=$(machine_state "$m")
    want=$(mfield "$m" out)
    have="-"
    mark="out of sync"
    if [ "$state" = running ]; then
      have=$(guest "$m" 'readlink -f /run/current-system' 2> /dev/null || echo "unreachable")
      if [ "$have" = "$want" ]; then
        mark="in sync"
        insync=$((insync + 1))
      fi
    elif [ "$state" = absent ]; then
      mark="absent"
    else
      mark="not running, system unknown"
    fi
    printf '%s\t%s\t%s\n' "$m" "$state" "$mark"
  done
  for m in $(removed_names); do
    printf '%s\t%s\t%s\n' "$m" "$(machine_state "$m")" "removed from the manifest (onRemove: $(mf .onRemove))"
  done
  log "$insync of $total machines running the manifest's system"
  [ "$insync" -eq "$total" ]
}

[ "$#" -ge 1 ] || usage
case "$1" in
  apply)
    [ "$#" -eq 2 ] || usage
    cmd_apply "$2"
    ;;
  apply-one)
    [ "$#" -eq 3 ] || usage
    load_manifest "$2"
    apply_one "$3"
    ;;
  remove-one)
    [ "$#" -eq 3 ] || usage
    load_manifest "$2"
    remove_one "$3"
    ;;
  status)
    [ "$#" -eq 2 ] || usage
    cmd_status "$2"
    ;;
  *) usage ;;
esac
