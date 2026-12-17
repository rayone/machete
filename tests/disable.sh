#!/bin/bash
# Isolated regression coverage. No root privileges or live launchd/defaults writes.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d -t machete-disable-tests.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT

# Fail closed if an un-stubbed host mutation is accidentally reached.
launchctl() { echo "Unexpected launchctl call: $*" >&2; exit 98; }
defaults() { echo "Unexpected defaults call: $*" >&2; exit 98; }
# shellcheck source=../disable.sh
source "$ROOT/disable.sh"

assert_eq() {
    if [ "$1" != "$2" ]; then
        printf 'FAIL: expected <%s>, got <%s> (%s)\n' "$2" "$1" "${3:-}" >&2
        exit 1
    fi
}
fixture() {
    C_DONE=0; C_FAIL=0; C_STILL=0; C_SKIP=0; C_REFUSED=0
    V_OK=0; V_BAD=0; V_SKIP=0
    USER_USABLE=true; REAL_UID=501
    DIS_SYS_OK=true; DIS_GUI_OK=true
    DIS_SYS='"com.apple.test" => disabled'
    DIS_GUI='"com.apple.test" => disabled'
    IDX_FILE="$TMP/index"
    printf 'com.apple.test\tsystem\t%s/test.plist\n' "$TMP" > "$IDX_FILE"
    E_KEY="test"; E_SPEC=com.apple.test
    plutil() { return 1; }  # no LimitLoadToSessionType in these fixtures
}
test_running_is_not_verified() {
    fixture
    launchctl() { printf '\tpid = 123\n'; }
    verify_item > "$TMP/output"
    assert_eq "$V_BAD" 1 'running process must not silently pass verification'
    assert_eq "$V_OK" 0
    case "$(cat "$TMP/output")" in *disabled+running*) ;; *) exit 1 ;; esac
}
test_disabled_and_stopped() {
    fixture
    launchctl() { printf 'Could not find service "com.apple.test"\n' >&2; return 113; }
    verify_item > /dev/null
    assert_eq "$V_OK" 1
    assert_eq "$V_BAD" 0
}
test_missing_domain_is_unknown() {
    fixture
    DIS_SYS_OK=false
    assert_eq "$(svc_state com.apple.test)" unknown
    verify_item > /dev/null
    assert_eq "$V_BAD" 1
}
test_multidomain_uses_worst_state() {
    fixture
    printf 'com.apple.test\tgui\t%s/user.plist\n' "$TMP" >> "$IDX_FILE"
    DIS_GUI='"com.apple.test" => enabled'
    launchctl() {
        case "$2" in system/*) printf '\tpid = 123\n' ;; *) printf '\tstate = waiting\n' ;; esac
    }
    assert_eq "$(svc_state com.apple.test)" enabled+idle
    # Index ordering must not turn a partially disabled service into a pass.
    printf 'com.apple.test\tgui\t%s/user.plist\ncom.apple.test\tsystem\t%s/test.plist\n' "$TMP" "$TMP" > "$IDX_FILE"
    assert_eq "$(svc_state com.apple.test)" enabled+idle
}
test_loginwindow_array_is_protected() {
    fixture
    plutil() { printf '<plist><array><string>Aqua</string><string>LoginWindow</string></array></plist>\n'; }
    DIS_SYS='"com.apple.test" => enabled'
    assert_eq "$(svc_state com.apple.test)" protected
}
test_protected_disabled_is_drift() {
    fixture
    plutil() { printf '<plist><array><string>Aqua</string><string>LoginWindow</string></array></plist>\n'; }
    assert_eq "$(svc_state com.apple.test)" protected+disabled
    verify_item >/dev/null
    assert_eq "$V_BAD" 1
    act_one disable com.apple.test system "$TMP/test.plist" >/dev/null
    assert_eq "$C_REFUSED" 1
    assert_eq "$C_DONE" 0
}
test_bootstrap_failure_is_failure() {
    fixture
    launchctl() {
        case "$1" in
            enable) return 0 ;;
            print-disabled) printf '"com.apple.test" => enabled\n' ;;
            print) printf 'Could not find service\n' >&2; return 113 ;;
            bootstrap) printf 'permission denied\n' >&2; return 5 ;;
            *) exit 98 ;;
        esac
    }
    act_one restore com.apple.test system "$TMP/test.plist" >/dev/null
    assert_eq "$C_FAIL" 1
    assert_eq "$C_DONE" 0
    apply_status && exit 1
    return 0
}
test_unconfirmed_disable_is_failure() {
    fixture
    launchctl() {
        case "$1" in disable) return 0 ;; print) printf 'state = not running\n' ;; print-disabled) printf '"com.apple.test" => enabled\n' ;; *) exit 98 ;; esac
    }
    act_one disable com.apple.test system "$TMP/test.plist" >/dev/null
    assert_eq "$C_FAIL" 1
    assert_eq "$C_DONE" 0
}
test_sip_denial_is_visible() {
    fixture
    launchctl() {
        case "$1" in
            disable) return 0 ;;
            print-disabled) printf '"com.apple.test" => disabled\n' ;;
            bootout) printf 'SIP denied bootout\n' >&2; return 150 ;;
            print) printf '\tpid = 123\n' ;;
            *) exit 98 ;;
        esac
    }
    act_one disable com.apple.test system "$TMP/test.plist" >/dev/null
    assert_eq "$C_STILL" 1
    assert_eq "$C_DONE" 0
    apply_status && exit 1
    return 0
}
test_pref_delete_failure_is_failure() {
    fixture
    E_SPEC='pref:user:com.example.machete:Flag:-bool:false'
    pref_read() { echo 0; }
    pref_delete() { return 1; }
    act_pref restore >/dev/null
    assert_eq "$C_FAIL" 1
    assert_eq "$C_DONE" 0
}
test_pref_permission_error_not_absence() {
    fixture
    E_SPEC='pref:user:com.example.machete:Flag:-bool:false'
    pref_read() { echo 'Permission denied' >&2; return 1; }
    act_pref restore >/dev/null
    assert_eq "$C_FAIL" 1
    assert_eq "$C_DONE" 0
}
test_pref_missing_is_idempotent() {
    fixture
    E_SPEC='pref:user:com.example.machete:Flag:-bool:false'
    pref_read() { echo 'The domain/default pair does not exist' >&2; return 1; }
    act_pref restore >/dev/null
    assert_eq "$C_DONE" 1
    assert_eq "$C_FAIL" 0
}
test_large_print_is_not_sigpiped() {
    fixture
    launchctl() { printf '\tpid = 123\n'; awk 'BEGIN { for (i=0; i<20000; i++) print "property = value" }'; }
    assert_eq "$(runtime_state system com.apple.test)" running
}
test_restore_includes_aggressive() {
    GROUP_FILTER=""; ITEM_FILTER=""; SKIP_FILTER=""; AGGRESSIVE=false; RESTORE_MODE=true
    parse_entry 'aggressive|com.apple.test|Test'
    selected || exit 1
    RESTORE_MODE=false
    selected && exit 1
    return 0
}
test_cli_selection() {
    local output status
    output=$(/bin/bash "$ROOT/disable.sh" --list --skip telemetry) || exit 1
    case "$output" in *'-- telemetry --'*) exit 1 ;; esac
    case "$output" in *'-- siri --'*) ;; *) exit 1 ;; esac
    /bin/bash "$ROOT/disable.sh" --list --group siri --skip siri >/dev/null || exit 1
    /bin/bash "$ROOT/disable.sh" --list --item nosuch > /dev/null 2>&1; status=$?
    assert_eq "$status" 2
    /bin/bash "$ROOT/disable.sh" --group --yes > /dev/null 2>&1; status=$?
    assert_eq "$status" 2
    /bin/bash "$ROOT/disable.sh" --item 'tipsd,,warmd' > /dev/null 2>&1; status=$?
    assert_eq "$status" 2
    output=$(/bin/bash "$ROOT/disable.sh" --help) || exit 1
    case "$output" in *--verify*--restore*|*--restore*--verify*) ;; *) exit 1 ;; esac
}

failed=0
for test in test_running_is_not_verified test_disabled_and_stopped test_missing_domain_is_unknown \
    test_multidomain_uses_worst_state test_loginwindow_array_is_protected test_protected_disabled_is_drift \
    test_bootstrap_failure_is_failure test_unconfirmed_disable_is_failure test_sip_denial_is_visible \
    test_pref_delete_failure_is_failure test_pref_permission_error_not_absence test_pref_missing_is_idempotent \
    test_large_print_is_not_sigpiped test_restore_includes_aggressive test_cli_selection; do
    if ( "$test" ); then printf 'PASS %s\n' "$test"; else printf 'FAIL %s\n' "$test"; failed=$((failed + 1)); fi
done
[ "$failed" -eq 0 ]
