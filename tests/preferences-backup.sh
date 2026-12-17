#!/bin/bash
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d -t machete-preferences-tests.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=../preferences-backup.sh
source "$ROOT/preferences-backup.sh"
export TEST_IMPORTED="$TMP/imported.plist" TEST_DELETED="$TMP/deleted" TEST_FIXTURE="$TMP/fixture.plist"
printf '<?xml version="1.0"?><plist version="1.0"><dict><key>Text</key><string>$(touch %s/injected)</string><key>List</key><array><integer>7</integer><true/><dict><key>nested</key><string>quoted &quot;value&quot;</string></dict></array></dict></plist>\n' "$TMP" > "$TEST_FIXTURE"
defaults() {
    case "$1:$2" in
        export:com.example.fixture) cat "$TEST_FIXTURE" ;;
        export:com.example.absent) echo 'Domain does not exist' >&2; return 1 ;;
        import:com.example.fixture) cat > "$TEST_IMPORTED" ;;
        read:com.example.absent) echo 'newly-created-after-backup' ;;
        delete:com.example.absent) printf deleted > "$TEST_DELETED" ;;
        *) echo 'Unexpected defaults command' >&2; return 98 ;;
    esac
}
# Generated restore uses this stub only, including when tests themselves run as root.
sudo() { shift; shift; shift; "$@"; }
export -f defaults sudo
backup_preferences "$TMP" "$(id -un)" com.example.fixture com.example.fixture com.example.absent || exit 1
/bin/bash "$PREFERENCE_BACKUP_DIR/restore.sh" || exit 1
[ ! -e "$TMP/injected" ] || { echo 'Preference became executable shell code' >&2; exit 1; }
cmp "$TEST_FIXTURE" "$TEST_IMPORTED" || exit 1
[ -f "$TEST_DELETED" ] || exit 1
[ "$(plutil -extract List.0 raw -o - "$TEST_IMPORTED")" = 7 ] || exit 1
[ "$(plutil -extract List.1 raw -o - "$TEST_IMPORTED")" = true ] || exit 1
# A denied export must not produce a seemingly usable partial restore.
defaults() { echo 'Permission denied' >&2; return 1; }
if backup_preferences "$TMP" "$(id -un)" com.example.denied; then exit 1; fi
[ -z "$PREFERENCE_BACKUP_DIR" ] || exit 1
printf 'PASS typed values, shell injection isolation, absent domains, export failure\n'
