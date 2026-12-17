#!/bin/bash
# Exercise CLI selection and verification without connecting to launchd.
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/disable.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
DISABLE_LIST=(
    'desktop|com.apple.fixture|Installed daemon'
    'desktop|com.apple.guiOnly|Agent only'
    'desktop|pref:user:example:Test:-bool:false|User preference'
    'desktop|pref:system:example:SystemTest:-bool:false|System preference'
)
build_index() {
    IDX_FILE="$work/index"
    printf 'com.apple.fixture\tsystem\t/example.plist\n' > "$IDX_FILE"
}
resolve_user() { REAL_USER=''; REAL_UID=0; USER_USABLE=false; }
launchctl() {
    local IFS=' '
    case "$*" in
        'print-disabled system') echo '"com.apple.fixture" => disabled' ;;
        'print system/com.apple.fixture')
            if [ "$loaded" = true ]; then echo 'state = waiting'; else echo 'Could not find service' >&2; return 113; fi ;;
        *) echo "$*" >> "$work/unexpected"; return 1 ;;
    esac
}
pref_read() { [ "$1" = system ] || echo "$*" >> "$work/unexpected"; echo 0; }
args=(--system-only --minimal-desktop)
main "${args[@]}" --list > "$work/list"
grep -F 'Installed daemon' "$work/list"
grep -F 'System preference' "$work/list"
if grep -E 'Agent only|User preference' "$work/list"; then exit 1; fi
loaded=true
if main "${args[@]}" --verify > "$work/check"; then exit 1; fi
grep -F 'disabled+loaded' "$work/check"
loaded=false
main "${args[@]}" --verify > "$work/check"
grep -F 'In place: 2' "$work/check"
[ ! -e "$work/unexpected" ]
echo 'PASS system-only selection, no GUI queries, loaded-idle drift and unloaded verification'
