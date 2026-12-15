#!/usr/bin/env bash
# Saves or restores a lane's chain and index, so a run starts near the edge
# instead of mining from genesis.
#
#   scripts/nu8-regtest/snapshot.sh save pre-nu8      # stops the lane, saves, restarts it
#   scripts/nu8-regtest/snapshot.sh restore pre-nu8   # stops the lane, restores, restarts it
#   scripts/nu8-regtest/snapshot.sh list
#
# A snapshot is keyed by the zakurad and ztreamerd builds and the activation
# heights, so a new binary or schedule never restores an incompatible state.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
here="$NU8_ROOT_DIR/scripts/nu8-regtest"
SNAPSHOT_ROOT="${NU8_REGTEST_SNAPSHOTS:-$HOME/.cache/vizor-e2e/snapshots}"

snapshot_key() {
  nu8_require_binary ZAKURAD
  nu8_require_binary ZTREAMERD
  {
    sha256sum "$ZAKURAD" "$ZTREAMERD" | cut -d' ' -f1
    echo "$NU8_REGTEST_NU63_HEIGHT $NU8_REGTEST_NU7_HEIGHT $NU8_REGTEST_NU8_HEIGHT"
  } | sha256sum | cut -c1-16
}

action="${1:-}"
name="${2:-}"
dir="$SNAPSHOT_ROOT/$(snapshot_key)"
case "$action" in
  save)
    [[ -n "$name" ]] || { echo "usage: snapshot.sh save NAME" >&2; exit 1; }
    tip="$(nu8_node_height)"
    "$here/down.sh" >/dev/null
    mkdir -p "$dir"
    tar -C "$NU8_REGTEST_DIR" -cf "$dir/$name.tar" zakura-state ztreamer-index activation-heights
    printf '{"tip": %s, "nu63": %s, "nu7": %s, "nu8": %s}\n' "$tip" \
      "$NU8_REGTEST_NU63_HEIGHT" "$NU8_REGTEST_NU7_HEIGHT" "$NU8_REGTEST_NU8_HEIGHT" \
      >"$dir/$name.json"
    "$here/up.sh" >/dev/null
    echo "saved $dir/$name.tar at tip $tip"
    ;;
  restore)
    [[ -f "$dir/$name.tar" ]] || { echo "no snapshot $name under $dir" >&2; exit 1; }
    "$here/down.sh" >/dev/null
    rm -rf "$NU8_REGTEST_DIR/zakura-state" "$NU8_REGTEST_DIR/ztreamer-index"
    mkdir -p "$NU8_REGTEST_DIR"
    tar -C "$NU8_REGTEST_DIR" -xf "$dir/$name.tar"
    "$here/up.sh" >/dev/null
    echo "restored $name at tip $(nu8_node_height)"
    ;;
  list)
    ls -1 "$dir" 2>/dev/null | sed -n 's/\.json$//p'
    ;;
  *)
    echo "usage: snapshot.sh save|restore|list [NAME]" >&2
    exit 1
    ;;
esac
