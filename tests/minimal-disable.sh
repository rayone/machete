#!/bin/bash
# Service state is simulated in a private fixture; never touches live launchd.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d -t machete-minimal-tests.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT
launchctl() { echo 'Unexpected launchctl call' >&2; return 98; }
defaults() { echo 'Unexpected defaults call' >&2; return 98; }
# shellcheck source=../disable.sh
source "$ROOT/disable.sh"
assert_eq() { [ "$1" = "$2" ] || { printf 'Expected <%s>, got <%s>\n' "$2" "$1" >&2; exit 1; }; }
fixture() {
    C_DONE=0; C_FAIL=0; C_STILL=0; C_SKIP=0; C_REFUSED=0
    USER_USABLE=true; REAL_UID=501; MINIMAL_DESKTOP=true; ITEM_FILTER=""
    GROUP_FILTER=""; SKIP_FILTER=""; AGGRESSIVE=true; RESTORE_MODE=false
    DIS_USER_OK=false; DIS_USER=""
    plutil() { return 1; }
}
# Selection is opt-in, and --skip applies to the whole selected feature group.
output=$(/bin/bash "$ROOT/disable.sh" --list --minimal-desktop) || exit 1
for key in photolibraryd wallpaper.agent notificationcenterui.agent metadata.mds mdworker.shared; do
    [[ $output == *"$key"* ]] || { echo "Missing selected feature $key" >&2; exit 1; }
done
output=$(/bin/bash "$ROOT/disable.sh" --list --minimal-desktop --skip desktop,indexing) || exit 1
for key in wallpaper.agent notificationcenterui.agent metadata.mds mdworker.shared; do
    [[ $output != *"$key"* ]] || { echo "Skipped feature selected: $key" >&2; exit 1; }
done
fixture
MINIMAL_DESKTOP=false; AGGRESSIVE=false
for group in desktop indexing; do
    parse_entry "$group|com.apple.test|Fixture"
    if selected; then echo 'Default selection includes opt-in services' >&2; exit 1; fi
    RESTORE_MODE=true; selected || exit 1; RESTORE_MODE=false
done
# Protected login jobs must not remain bulk aggressive targets.
GROUP_FILTER=aggressive; AGGRESSIVE=true
for entry in "${DISABLE_LIST[@]}"; do
    parse_entry "$entry"
    selected || continue
    IFS=',' read -r -a labels <<< "$E_SPEC"
    for label in "${labels[@]}"; do
        if is_protected_name "$label"; then echo "Protected aggressive target: $label" >&2; exit 1; fi
    done
done
GROUP_FILTER=""; AGGRESSIVE=false
# Search can be removed in this profile, but local session/app activation cannot.
is_protected_name com.apple.metadata.mds || exit 1
MINIMAL_DESKTOP=true
if is_protected_name com.apple.metadata.mds; then exit 1; fi
for label in com.apple.Finder com.apple.Dock.agent com.apple.SystemUIServer.agent com.apple.loginwindow com.apple.coreservices.launchservicesd com.apple.AppSSOAgent com.apple.AppSSOAgent.login com.apple.AppSSODaemon com.apple.hidd com.apple.coreaudiod com.openssh.sshd; do
    fixture
    act_one disable "$label" gui "$TMP/fixture.plist" >/dev/null
    assert_eq "$C_SKIP" 1
    assert_eq "$C_DONE" 0
    assert_eq "$C_FAIL" 0
done
# Session metadata determines which bootstrap receives the action.
fixture
SESSION='<plist><string>Background</string></plist>'
plutil() { printf '%s\n' "$SESSION"; }
assert_eq "$(agent_domains fixture)" user
SESSION='<plist><array><string>Background</string><string>Aqua</string></array></plist>'
assert_eq "$(agent_domains fixture)" $'user\ngui'
SESSION='<plist><string>Aqua</string></plist>'
assert_eq "$(agent_domains fixture)" gui
plutil() { return 1; }
assert_eq "$(agent_domains fixture)" gui
assert_eq "$(dom_of user)" user/501
# Actual action state transitions must use user/, not gui/ or system.
fixture
printf enabled > "$TMP/override"; printf running > "$TMP/job"
launchctl() {
    case "$*" in
        'print user/501/com.apple.test')
            if [ "$(cat "$TMP/job")" = running ]; then printf 'pid = 42\n'; else echo 'Could not find service' >&2; return 113; fi ;;
        'disable user/501/com.apple.test') printf disabled > "$TMP/override" ;;
        'print-disabled user/501') printf '"com.apple.test" => %s\n' "$(cat "$TMP/override")" ;;
        'bootout user/501/com.apple.test') printf stopped > "$TMP/job" ;;
        *) echo "Wrong domain/action: $*" >&2; return 98 ;;
    esac
}
act_one disable com.apple.test user "$TMP/fixture.plist" >/dev/null
assert_eq "$(cat "$TMP/override")" disabled
assert_eq "$(cat "$TMP/job")" stopped
assert_eq "$C_DONE" 1
assert_eq "$C_FAIL" 0
# A template with no PID can still own resident child instances.
fixture
CHILD_BOOTOUT_FAIL=false
printf present > "$TMP/template"; printf running > "$TMP/child"
launchctl() {
    case "$*" in
        'print user/501/com.apple.test')
            if [ "$(cat "$TMP/template")" = absent ]; then echo 'Could not find service' >&2; return 113; fi
            printf 'state = not running\ncopy count = 1\ninstances = {\ncom.apple.test.ABC-123,\n}\n' ;;
        'print user/501/com.apple.test.ABC-123')
            if [ "$(cat "$TMP/child")" = running ]; then printf 'pid = 43\n'; else echo 'Could not find service' >&2; return 113; fi ;;
        'disable user/501/com.apple.test') return 0 ;;
        'print-disabled user/501') printf '"com.apple.test" => disabled\n' ;;
        'bootout user/501/com.apple.test.ABC-123')
            [ "$CHILD_BOOTOUT_FAIL" = false ] || { echo 'Operation not permitted' >&2; return 150; }
            printf stopped > "$TMP/child" ;;
        'bootout user/501/com.apple.test') printf absent > "$TMP/template" ;;
        *) return 98 ;;
    esac
}
assert_eq "$(runtime_state user com.apple.test)" running
act_one disable com.apple.test user "$TMP/fixture.plist" >/dev/null
assert_eq "$(cat "$TMP/child")" stopped
assert_eq "$C_DONE" 1
fixture
printf present > "$TMP/template"; printf running > "$TMP/child"; CHILD_BOOTOUT_FAIL=true
act_one disable com.apple.test user "$TMP/fixture.plist" >/dev/null
assert_eq "$C_STILL" 1
assert_eq "$C_DONE" 0
if apply_status; then echo 'Refused child unload counted as completed' >&2; exit 1; fi
# Malformed/foreign instance names never become additional bootout targets.
if parse_job_instances com.apple.test $'copy count = 1\ninstances = {\ncom.apple.loginwindow,\n}\n'; then exit 1; fi
if parse_job_instances com.apple.test $'copy count = 1\n'; then exit 1; fi
printf 'PASS minimal feature selection, desktop protections, Background domains and template-instance shutdown\n'
