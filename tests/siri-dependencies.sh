#!/bin/bash
# Simulated launchd; real plist tools; never changes host services.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
launchctl() { echo 'Unexpected launchctl' >&2; return 98; }
# shellcheck source=../disable.sh
source "$ROOT/disable.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
REAL_UID=501; USER_USABLE=true
host=com.apple.campo
providers=(com.apple.generativeexperiencesd com.apple.GenerativeFunctions.agentstored)
override_db_path() { printf '%s/overrides.plist\n' "$work"; }
idx_lookup() { printf 'gui\t%s/%s.plist\n' "$work" "$1"; }
fixture() {
    _DB_QUEUE=(); _DB_COUNT=0; _DB_BACKED_UP=""
    C_DONE=0; C_STILL=0; C_FAIL=0; C_REFUSED=0
    LOG="$work/run.log"
    /bin/rm -f "$work/overrides.plist"
    /usr/bin/plutil -create xml1 "$work/overrides.plist"
    : > "$work/actions"
    for label in "$host" "${providers[@]}"; do
        printf running > "$work/$label.job"
        printf false > "$work/$label.override"
    done
}
launchctl() {
    local label="${2##*/}" item
    case "$1" in
        print-disabled)
            for item in "$host" "${providers[@]}"; do
                if [ "$(cat "$work/$item.override")" = true ]; then
                    printf '"%s" => disabled\n' "$item"
                fi
            done ;;
        print)
            case "$(cat "$work/$label.job")" in
                running) printf 'state = running\npid = 123\n' ;;
                idle) printf 'state = waiting\n' ;;
                absent) echo 'Could not find service' >&2; return 113 ;;
                *) echo 'permission denied' >&2; return 1 ;;
            esac ;;
        disable|enable)
            printf '%s %s\n' "$1" "$label" >> "$work/actions"
            if [ "$1" = disable ]; then printf true; else printf false; fi > "$work/$label.override" ;;
        bootout)
            printf 'bootout %s\n' "$label" >> "$work/actions"
            printf absent > "$work/$label.job" ;;
        bootstrap)
            label="${3##*/}"; label="${label%.plist}"
            if [ "$label" = "$host" ]; then
                for item in "${providers[@]}"; do
                    if [ "$(cat "$work/$item.override")" = true ] ||
                        [ "$(/usr/libexec/PlistBuddy -c "Print :$item" "$work/overrides.plist")" = true ]; then
                        echo 'Consumer started with a disabled provider' >&2; return 1
                    fi
                done
            fi
            printf 'bootstrap %s\n' "$label" >> "$work/actions"
            printf running > "$work/$label.job" ;;
        *) return 98 ;;
    esac
    return 0
}
# Running, idle-loaded and unqueryable consumers all prevent a live teardown.
for state in running idle unknown; do
    fixture
    printf '%s' "$state" > "$work/$host.job"
    printf true > "$work/$host.override"
    queue_override gui "$host" true
    act_one disable "${providers[0]}" gui "$work/${providers[0]}.plist" >/dev/null
    [ ! -s "$work/actions" ]
    [ "$C_STILL" -eq 1 ] && [ "$C_DONE" -eq 0 ]
    flush_overrides >/dev/null
    [ "$(/usr/libexec/PlistBuddy -c "Print :${providers[0]}" "$work/overrides.plist")" = true ]
done
# A disabled and fully unloaded consumer permits immediate provider shutdown.
fixture
printf absent > "$work/$host.job"; printf true > "$work/$host.override"
queue_override gui "$host" true
act_one disable "${providers[0]}" gui "$work/${providers[0]}.plist" >/dev/null
[ "$(cat "$work/${providers[0]}.job")" = absent ]
[ "$C_DONE" -eq 1 ] && [ "$C_FAIL" -eq 0 ]
# A provider-only request must not leave an enabled consumer broken next boot.
fixture
act_one disable "${providers[0]}" gui "$work/${providers[0]}.plist" >/dev/null
[ "$C_REFUSED" -eq 1 ] && [ "$_DB_COUNT" -eq 0 ] && [ ! -s "$work/actions" ]
# Exercise both transition orders with the actual registry, not a pinned array.
for action in disable restore; do
    fixture
    if [ "$action" = restore ]; then
        for label in "$host" "${providers[@]}"; do
            printf absent > "$work/$label.job"; printf true > "$work/$label.override"
            /usr/libexec/PlistBuddy -c "Add :$label bool true" "$work/overrides.plist"
        done
    fi
    while IFS= read -r entry; do
        parse_entry "$entry"
        case "$E_SPEC" in
            "$host"|"${providers[0]}"|"${providers[1]}")
                act_one "$action" "$E_SPEC" gui "$work/$E_SPEC.plist" >/dev/null ;;
        esac
    done < <(ordered_entries "$action")
    flush_overrides >/dev/null
    [ "$C_DONE" -eq 3 ] && [ "$C_STILL" -eq 0 ] && [ "$C_FAIL" -eq 0 ]
    for label in "$host" "${providers[@]}"; do
        if [ "$action" = disable ]; then expected=absent; else expected=running; fi
        [ "$(cat "$work/$label.job")" = "$expected" ]
    done
done
echo 'PASS: Siri consumer/provider teardown, SIP-style deferral, unknown-state guard and provider-first restore'
