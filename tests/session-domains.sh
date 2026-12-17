#!/bin/bash
# Exercise macOS plutil itself, not a mock of its scalar/array serialization.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d -t machete-sessions.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=../disable.sh
source "$ROOT/disable.sh"
fixture() {
    printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Label</key><string>com.example.fixture</string><key>LimitLoadToSessionType</key>%s</dict></plist>\n' "$1" > "$TMP/job.plist"
}
assert_eq() { [ "$1" = "$2" ] || { printf 'Expected <%s>, got <%s>\n' "$2" "$1" >&2; exit 1; }; }
fixture '<string>Background</string>'
assert_eq "$(agent_domains "$TMP/job.plist")" user
if is_loginwindow_agent "$TMP/job.plist"; then exit 1; fi
fixture '<string>Aqua</string>'
assert_eq "$(agent_domains "$TMP/job.plist")" gui
if is_loginwindow_agent "$TMP/job.plist"; then exit 1; fi
fixture '<string>LoginWindow</string>'
is_loginwindow_agent "$TMP/job.plist" || { echo 'Scalar LoginWindow unprotected' >&2; exit 1; }
fixture '<array><string>Background</string><string>Aqua</string></array>'
assert_eq "$(agent_domains "$TMP/job.plist")" $'user\ngui'
fixture '<array><string>Aqua</string><string>LoginWindow</string></array>'
is_loginwindow_agent "$TMP/job.plist" || exit 1
fixture '<array><string>Background</string></array>'
assert_eq "$(agent_domains "$TMP/job.plist")" user
printf '<?xml version="1.0"?><plist version="1.0"><dict><key>Label</key><string>com.example.fixture</string></dict></plist>\n' > "$TMP/job.plist"
assert_eq "$(agent_domains "$TMP/job.plist")" gui
if is_loginwindow_agent "$TMP/job.plist"; then exit 1; fi
printf 'PASS native plutil scalar/array domains and LoginWindow protection\n'
