#!/bin/bash
# Deterministic snapshot protection tests: no diskutil mutation or root needed.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=../snapshots.sh
source "$ROOT/snapshots.sh"
diskutil() { echo 'Unexpected diskutil call' >&2; exit 98; }
assert_eq() { [ "$1" = "$2" ] || { printf 'Expected <%s>, got <%s>\n' "$2" "$1" >&2; exit 1; }; }
CURRENT=11111111-1111-4111-8111-111111111111
NEXT=22222222-2222-4222-8222-222222222222
OTHER=33333333-3333-4333-8333-333333333333
CURRENT_BOOT_UUID="$CURRENT"
DATA="Snapshots for disk9s4 (3 found)
|
+-- $CURRENT
    Name: com.apple.os.update-current
    XID: 100
    Purgeable: No
+-- $NEXT
    Name: com.apple.bless-next
    XID: 200
    Purgeable: No
    NOTE: Will root to (boot from) this snapshot
+-- $OTHER
    Name: com.apple.debloat.restore
    XID: 300
    Purgeable: Yes"
get_snapshots() { printf '%s\n' "$DATA"; }

assert_eq "$(find_boot_snapshot "$DATA" | sort)" "$(printf '%s\n%s\n' "$CURRENT" "$NEXT" | sort)"
apfs_can_delete_snapshot "$CURRENT" "$DATA" "$CURRENT" && exit 1
apfs_can_delete_snapshot "$NEXT" "$DATA" "$CURRENT" && exit 1
apfs_can_delete_snapshot "$OTHER" "$DATA" "$CURRENT" || exit 1
apfs_can_delete_snapshot "$OTHER" "$DATA" '' && exit 1
apfs_can_delete_snapshot aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa "$DATA" "$CURRENT" && exit 1
apfs_can_delete_snapshot '.*' "$DATA" "$CURRENT" && exit 1
# Block before prompting, mounting, or issuing diskutil deleteSnapshot.
delete_snapshot "$CURRENT" >/dev/null && exit 1
delete_snapshot "$NEXT" >/dev/null && exit 1
CURRENT_BOOT_UUID=''
delete_all_non_boot >/dev/null && exit 1
CURRENT_BOOT_UUID="$CURRENT"
parse_snapshots "$DATA"
assert_eq "${SNAP_UUIDS[0]}" "$CURRENT"
assert_eq "${SNAP_UUIDS[1]}" "$NEXT"
assert_eq "${SNAP_NAMES[2]}" com.apple.debloat.restore
# Snapshot selection can change after discovery; the deletion guard must refresh it.
DATA="${DATA/Will root to/not selected}"
assert_deletable "$NEXT" >/dev/null || exit 1
DATA="${DATA/not selected/Will root to}"
assert_deletable "$NEXT" >/dev/null && exit 1
printf 'PASS running/next-boot/unknown/stale snapshot protections\n'
