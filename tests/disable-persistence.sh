#!/bin/bash
# Native plist regression; never touches the host launchd databases.
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/disable.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
LOG="$work/run.log"
REAL_UID=501
override_db_path() {
    case "$1" in
        system) printf '%s/system.plist\n' "$work" ;;
        gui|user) printf '%s/user.plist\n' "$work" ;;
        *) return 1 ;;
    esac
}
for name in system user; do
    /usr/bin/plutil -create xml1 "$work/$name.plist"
    /usr/libexec/PlistBuddy -c 'Add :unrelated bool false' "$work/$name.plist"
done
queue_override system com.example.daemon true
queue_override gui com.example.aqua true
queue_override user com.example.background true
flush_overrides
[ "$(/usr/libexec/PlistBuddy -c 'Print :com.example.daemon' "$work/system.plist")" = true ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :com.example.aqua' "$work/user.plist")" = true ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :com.example.background' "$work/user.plist")" = true ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :unrelated' "$work/system.plist")" = false ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :unrelated' "$work/user.plist")" = false ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :unrelated' "$LOG.system.plist.before.plist")" = false ]
if /usr/libexec/PlistBuddy -c 'Print :com.example.daemon' "$LOG.system.plist.before.plist" >/dev/null 2>&1; then
    echo 'Backup contains the newly written key' >&2; exit 1
fi
queue_override system com.example.daemon false
flush_overrides
[ "$(/usr/libexec/PlistBuddy -c 'Print :com.example.daemon' "$work/system.plist")" = false ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :com.example.aqua' "$work/user.plist")" = true ]
if queue_override system 'bad:key' true; then exit 1; fi
if queue_override system 'bad key' true; then exit 1; fi
queue_override system com.example.daemon true
/bin/mv "$work/system.plist" "$work/original.plist"
/bin/ln -s "$work/original.plist" "$work/system.plist"
if flush_overrides; then echo 'Followed a symlink' >&2; exit 1; fi
[ "$(/usr/libexec/PlistBuddy -c 'Print :com.example.daemon' "$work/original.plist")" = false ]
/bin/rm "$work/system.plist"
printf 'invalid plist\n' > "$work/system.plist"
if flush_overrides; then echo 'Overwrote a corrupt database' >&2; exit 1; fi
[ "$(cat "$work/system.plist")" = 'invalid plist' ]
echo 'PASS: selected disk overrides, shared user database, restore, unrelated keys, backups and fail-closed writes'
