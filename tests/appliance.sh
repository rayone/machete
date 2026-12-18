#!/bin/bash
# Exercise real selection, journalling and plist persistence only in a private folder.
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/machete.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
IDX_FILE="$work/index"; JOURNAL="$work/changed"; LOG="$work/log"
SYSTEM_ONLY=true; MINIMAL_DESKTOP=true; AGGRESSIVE=true
RESTORE_MODE=false; GROUP_FILTER=''; ITEM_FILTER=''; SKIP_FILTER=''
DB="$work/db.plist"
override_db_path() { echo "$DB"; }
confirm_appliance() { [ "$permit" = yes ]; }
plutil -create xml1 "$DB"
plutil -create xml1 "$work/default.plist"
plutil -insert Disabled -bool true "$work/default.plist"
for name in com.apple.warmd com.apple.analyticsd com.apple.metadata.mds com.apple.softwareupdated com.openssh.sshd com.apple.WindowServer org.cups.cupsd; do
    printf '%s\tsystem\t%s/plain.plist\n' "$name" "$work" >> "$IDX_FILE"
done
printf 'org.cups.cups-lpd\tsystem\t%s/default.plist\n' "$work" >> "$IDX_FILE"
plutil -create xml1 "$work/plain.plist"
SYSTEM_LABELS=$(cut -f1 "$IDX_FILE" | paste -sd, -)
launchctl() {
    local label=${2#system/}
    case "$1" in
        print-disabled)
            echo '"com.apple.analyticsd" => disabled'
            for f in "$work"/*.off; do
                [ -f "$f" ] || continue
                f=${f##*/}; printf '"%s" => disabled\n' "${f%.off}"
            done ;;
        print) echo 'Could not find service' >&2; return 113 ;;
        disable|enable|bootout)
            echo "$1 $label" >> "$work/commands"
            case "$1" in
                disable) touch "$work/$label.off" ;;
                enable) [ "$fail_restore" = no ] || return 1; rm -f "$work/$label.off" ;;
            esac ;;
        *) return 98 ;;
    esac
}
(
    appliance_registry headless
    plan_jobs > "$work/headless"
    [ "${PLAN[*]}" = com.apple.warmd ]
)
appliance_registry appliance
plan_jobs > "$work/full"
[ "${#PLAN[@]}" -eq 3 ]
if grep -E 'softwareupdated|sshd|WindowServer' "$work/full"; then exit 1; fi
grep -F 'off by default' "$work/full"
SKIP_FILTER=indexing
plan_jobs > "$work/plan"
[ "${PLAN[*]}" = 'com.apple.warmd org.cups.cupsd' ]
[ ! -e "$work/commands" ]
permit=no
if apply_plan; then exit 1; fi
[ ! -e "$JOURNAL" ] && [ ! -e "$work/commands" ] || exit 1
permit=yes
apply_plan
[ "$(wc -l < "$JOURNAL" | tr -d ' ')" = 2 ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.warmd' "$DB")" = true ]
if apply_plan; then exit 1; fi
plan_jobs > "$work/verify"
[ "$DRIFT" -eq 0 ]
fail_restore=yes
if (restore_plan); then exit 1; fi
[ -f "$JOURNAL" ]
fail_restore=no
restore_plan
[ ! -f "$JOURNAL" ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.warmd' "$DB")" = false ]
if grep -Ev ' (org.cups.cupsd|com.apple.warmd)$' "$work/commands"; then exit 1; fi
for name in '../path' 'com.apple.warmd' 'com.openssh.sshd' 'org.cups.cupsd'; do
    if add_local_job "$name"; then exit 1; fi
done
route() { echo "interface: $net"; }
networksetup() {
    case "$1" in
        -listallhardwareports) printf 'Hardware Port: Ethernet\nDevice: en1\nHardware Port: Wi-Fi\nDevice: en0\n' ;;
        -getairportpower) echo "Wi-Fi Power (en0): $radio" ;;
        *) echo 'Unexpected network change' >&2; exit 1 ;;
    esac
}
net=en1; radio=Off; check_ethernet
radio=On; if check_ethernet; then exit 1; fi
net=en0; radio=Off; if check_ethernet; then exit 1; fi
if (appliance_main --restore --dry-run); then exit 1; fi
if (appliance_main --inference-appliance --headless); then exit 1; fi
echo 'PASS appliance selection, pre-disabled and factory-off jobs, cancellation, journal, retry, restore and wired check'
