# Runs inside the builder machine (Alpine, busybox sh), as root.
# orbnix prepends NAME=... and OUT=... before sending this script.
#
# Packs the closure of $OUT in the layout `orb export` produces:
#   _orbstack/v1/config.json   machine metadata, written by orbnix beforehand
#   rootfs/                    the machine's root filesystem
# That layout is undocumented; it was read off an export made by OrbStack 2.3.0.
set -eu

S="/root/orbnix/$NAME"

[ -f "$S/_orbstack/v1/config.json" ] || {
  echo "pack-image: refuse: $S/_orbstack/v1/config.json is missing" >&2
  exit 2
}
[ -x "$OUT/init" ] || {
  echo "pack-image: refuse: $OUT/init is missing, so $OUT is not a NixOS system" >&2
  exit 2
}

rm -rf "$S/rootfs" "$S/image.tar" "$S/image.tar.zst"
mkdir -p \
  "$S/rootfs/sbin" "$S/rootfs/etc" "$S/rootfs/proc" "$S/rootfs/sys" "$S/rootfs/dev" \
  "$S/rootfs/tmp" "$S/rootfs/nix/store" "$S/rootfs/nix/var/nix/profiles"
chmod 1777 "$S/rootfs/tmp"

# What nixpkgs' lxc-container tarball contains besides the store.
ln -sfn "$OUT/init" "$S/rootfs/sbin/init"
ln -sfn "$OUT/etc/os-release" "$S/rootfs/etc/os-release"

nix-store -qR "$OUT" > "$S/paths"
# The guest's register-nix-paths unit loads this on first boot.
# shellcheck disable=SC2046
nix-store --dump-db $(cat "$S/paths") > "$S/rootfs/nix-path-registration"
sed 's,^/,,' "$S/paths" > "$S/rel"

tar --create --file "$S/image.tar" --numeric-owner -C "$S" _orbstack rootfs
# rSH: rewrite member names only, never symlink or hardlink targets.
tar --append --file "$S/image.tar" --numeric-owner -C / \
  --transform 'flags=rSH;s,^nix/store/,rootfs/nix/store/,' -T "$S/rel"

expected=$(wc -l < "$S/paths")
packed=$(tar -tf "$S/image.tar" | grep -c -E '^rootfs/nix/store/[^/]+/?$' || true)
[ "$packed" -eq "$expected" ] || {
  echo "pack-image: refuse: image holds $packed of $expected store paths" >&2
  exit 2
}

zstd -q -3 -T0 -f --rm "$S/image.tar" -o "$S/image.tar.zst"
rm -rf "$S/rootfs"
echo "pack-image: $packed of $expected store paths packed" >&2
