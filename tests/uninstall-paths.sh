#!/bin/bash
# Real deletion only within a private fixture directory; never invokes live pkgutil.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d -t machete-uninstall-tests.XXXXXX) || exit 1
TMP=$(cd -P "$TMP" && pwd)
trap 'rm -rf "$TMP"' EXIT
REAL_HOME="$TMP/home"
mkdir -p "$REAL_HOME/Library" "$REAL_HOME/pkg tree"
DRY_RUN=false; ITEM_FAILED=false
log() { :; }; ok() { :; }; warn() { printf '%s\n' "$*" >&2; }; err() { printf '%s\n' "$*" >&2; }
# shellcheck source=../uninstall-paths.sh
source "$ROOT/uninstall-paths.sh"
assert_exists() { [ -e "$1" ] || { echo "Missing fixture: $1" >&2; exit 1; }; }
assert_absent() { [ ! -e "$1" ] && [ ! -L "$1" ] || { echo "Unexpected remaining fixture: $1" >&2; exit 1; }; }
FORGOTTEN="$TMP/forgotten"
PAYLOAD='pkg tree
pkg tree/owned file'
# This fake receipt intentionally lists a shared directory plus just one owned file.
pkgutil() {
    case "$1" in
        --pkg-info-plist)
            printf '<?xml version="1.0"?><plist version="1.0"><dict><key>volume</key><string>/</string><key>install-location</key><string>%s</string></dict></plist>\n' "$REAL_HOME" ;;
        --files) printf '%s\n' "$PAYLOAD" ;;
        --forget) printf '%s\n' "$2" > "$FORGOTTEN" ;;
        *) echo 'Unexpected package operation' >&2; exit 98 ;;
    esac
}
printf owned > "$REAL_HOME/pkg tree/owned file"
printf unrelated > "$REAL_HOME/pkg tree/unrelated file"
_rm_pkg com.example.fixture || exit 1
assert_absent "$REAL_HOME/pkg tree/owned file"
assert_exists "$REAL_HOME/pkg tree/unrelated file"
assert_exists "$FORGOTTEN"
printf owned > "$REAL_HOME/pkg tree/owned file"
rm -f "$FORGOTTEN"
PAYLOAD='pkg tree/owned file
../outside'
if _rm_pkg com.example.fixture; then echo 'Traversal was accepted' >&2; exit 1; fi
assert_exists "$REAL_HOME/pkg tree/owned file"
assert_absent "$FORGOTTEN"
# Parent symlink redirection must not cross the allowed home boundary.
ln -s /System "$REAL_HOME/redirect"
if _ssv_guard "$REAL_HOME/redirect/Library"; then exit 1; fi
if _ssv_guard "$REAL_HOME/Library"; then exit 1; fi
if _ssv_guard "$REAL_HOME/../other"; then exit 1; fi
# A symlink leaf may be unlinked, not followed, including an input trailing slash.
ln -s "$REAL_HOME/pkg tree" "$REAL_HOME/link"
_rm "$REAL_HOME/link/" || exit 1
assert_absent "$REAL_HOME/link"
assert_exists "$REAL_HOME/pkg tree/unrelated file"
DRY_RUN=true
PAYLOAD='pkg tree/owned file'
_rm_pkg com.example.fixture >/dev/null || exit 1
assert_exists "$REAL_HOME/pkg tree/owned file"
assert_absent "$FORGOTTEN"
# Failure to read receipt metadata must not become a guessed root or success.
pkgutil() { return 1; }
if _rm_pkg com.example.fixture; then exit 1; fi
assert_exists "$REAL_HOME/pkg tree/owned file"

# Refused unload must preserve the plist; confirmed absent jobs can be removed.
DRY_RUN=false; ITEM_FAILED=false
AGENT="$REAL_HOME/Library/fixture.plist"
printf fixture > "$AGENT"
launchctl() {
    case "$1" in
        bootout) echo 'Operation not permitted' >&2; return 1 ;;
        print) echo 'state = running'; return 0 ;;
        *) echo 'Unexpected launchctl operation' >&2; exit 98 ;;
    esac
}
if _rm_agent system/com.example.fixture "$AGENT"; then exit 1; fi
uninstall_item_failed || exit 1
assert_exists "$AGENT"
launchctl() {
    case "$1" in
        bootout) return 1 ;;
        print) echo 'Could not find service "com.example.fixture"' >&2; return 1 ;;
        *) exit 98 ;;
    esac
}
ITEM_FAILED=false
_rm_agent system/com.example.fixture "$AGENT" || exit 1
assert_absent "$AGENT"
if uninstall_item_failed; then exit 1; fi
printf fixture > "$AGENT"
DRY_RUN=true
launchctl() { echo 'Dry-run invoked launchctl' >&2; exit 98; }
_rm_agent system/com.example.fixture "$AGENT" >/dev/null || exit 1
assert_exists "$AGENT"

# Captured macOS listing: tab-separated flags precede team ID; version precedes name.
systemextensionsctl() {
    [ "$1" = list ] || exit 98
    printf '1 extension(s)\nenabled\tactive\tteamID\tbundleID (version)\tname\t[state]\n'
    printf '*\t*\tVBG97UB4TA\tcom.objective-see.lulu.extension (4.5.1/4.5.1)\tLuLu\t[activated enabled]\n'
}
_should_skip() { return 1; }
records=$(discover_sysext)
expected='sysext:com.objective-see.lulu.extension|LuLu (system extension)|com.objective-see.lulu.extension|sysext|VBG97UB4TA,com.objective-see.lulu.extension'
[ "$records" = "$expected" ] || { echo "Wrong extension identity: $records" >&2; exit 1; }
_should_skip() { [ "$1" = LuLu ]; }
[ -z "$(discover_sysext)" ] || { echo 'Skipped extension selected for uninstall' >&2; exit 1; }
printf 'PASS receipt leaves, unrelated siblings, traversal, symlinks, dry-run, metadata failure\n'
