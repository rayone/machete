#!/bin/bash
# Dedicated SSH inference host. Reuse disable.sh's registry, safety checks and verifiers.
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
source "$ROOT/disable.sh" || exit 1
source "$ROOT/memory-tuning.sh" || exit 1
source "$ROOT/appliance-report.sh" || exit 1

appliance_help() {
    printf '%s\n' 'Machete — dedicated inference Mac' \
        '  ./machete.sh --audit                    See what is running' \
        '  ./machete.sh --baseline                 Save starting measurements' \
        '  ./machete.sh --headless --dry-run       Preview lighter server settings' \
        '  ./machete.sh --inference-appliance --dry-run   Preview the broadest server plan' \
        '  sudo ./machete.sh --inference-appliance        Review and type APPLY to proceed' \
        '  ./machete.sh --verify                   Check the appliance plan after reboot' \
        '  ./machete.sh --compare                  Compare with your starting numbers' \
        '  sudo ./machete.sh --restore             Re-enable jobs changed by this tool' \
        'Options: --skip group,label  --pause exact.local.daemon  --ethernet-only (check wired setup)' \
        'Repeat your profile and options with --verify. Add --benchmark to both measurements for local llama.cpp.'
}

# Only target installed system daemons. No changes to user preferences or GUI sessions.
appliance_registry() {
    local entry
    local -a chosen=()
    for entry in "${DISABLE_LIST[@]}"; do
        parse_entry "$entry"
        case "$E_SPEC" in pref:*|com.apple.findmymacd|com.apple.findmy.*|com.apple.icloud.searchpartyd|com.apple.mobileassetd) continue ;; esac
        case "$E_GROUP" in
            mdm|updates) continue ;;
            desktop|indexing|aggressive|apple_intel|appstore|icloud|social) [ "$1" = appliance ] || continue ;;
        esac
        chosen+=("$entry")
    done
    DISABLE_LIST=("${chosen[@]}")
    if [ "$1" = appliance ]; then
        DISABLE_LIST+=(
            'printing|org.cups.cupsd|Print queues and printer sharing'
            'printing|org.cups.cups-lpd|Legacy network printing'
            'printing|com.apple.printtool.daemon|Printer setup helper'
            'caching|com.apple.AssetCache.builtin|Content caching for other Apple devices'
            'caching|com.apple.AssetCacheLocatorService|Content cache discovery'
            'caching|com.apple.AssetCacheManagerService|Content cache management'
            'caching|com.apple.AssetCacheTetheratorService|Content caching for tethered devices'
            'entertainment|com.apple.musicd|Music library service'
            'entertainment|com.apple.mediaremoted|Remote media controls'
            'entertainment|com.apple.GameController.gamecontrollerd|Game controllers'
        )
    fi
}

# A wired-only check, not a network switch. Never drop the caller's SSH connection.
check_ethernet() {
    local ports device wifi
    ports=$(networksetup -listallhardwareports) || return 1
    device=$(route -n get default 2>/dev/null | awk '$1=="interface:" {print $2}') || return 1
    [ -n "$device" ] && awk -v dev="$device" '/^Hardware Port:/ {wired=($0~/Ethernet/)} /^Device:/ && $2==dev && wired {ok=1} END{exit !ok}' <<< "$ports" || return 1
    wifi=$(awk '/^Hardware Port:/ {wifi=($0~/Wi-Fi/)} /^Device:/ && wifi {print $2}' <<< "$ports")
    [ -z "$wifi" ] || networksetup -getairportpower "$wifi" | grep -E ': Off$' >/dev/null
}

# Explicit opt-in only. No arbitrary paths, user agents, Apple or protected jobs.
add_local_job() {
    local label="$1" path="/Library/LaunchDaemons/$1.plist" mode
    case "$label" in ''|*[!a-zA-Z0-9_.-]*|com.apple.*|org.cups.*|*ssh*|*vpn*|*tailscale*) return 1 ;; esac
    ! is_protected_name "$label" && [ -z "$(idx_lookup "$label")" ] || return 1
    [ -f "$path" ] && [ ! -L "$path" ] || return 1
    mode=$(stat -f '%u:%OLp' "$path") || return 1
    [[ $mode =~ ^0:[0-7][0145][0145]$ ]] || return 1
    [ "$(plutil -extract Label raw -o - "$path")" = "$label" ] || return 1
    printf '%s\tsystem\t%s\n' "$label" "$path" >> "$IDX_FILE" || return 1
    DISABLE_LIST+=("local|$label|Locally installed daemon explicitly chosen by you")
}

# launchctl omits default settings from print-disabled. Do not accidentally
# turn on a default-off job at restore (for example legacy network printing).
factory_off() {
    local value
    value=$(plutil -extract Disabled raw -o - "$2" 2>/dev/null) || return 1
    [ "$value" = true ] || return 1
    ! awk -v job="\"$1\"" '$1==job && $2=="=>" {found=1} END{exit !found}' <<< "$DIS_SYS"
}

plan_jobs() {
    local entry state path label
    PLAN=(); CHECKED=0; DRIFT=0; UNKNOWN=0
    refresh_disabled system || { err 'Cannot read system service settings.'; return 1; }
    for entry in "${DISABLE_LIST[@]}"; do
        parse_entry "$entry"
        selected || continue
        label=$E_SPEC
        path=$(idx_lookup "$label") || return 1
        [ -n "$path" ] || continue
        if factory_off "$label" "${path#*$'\t'}"; then
            printf '%-38s left at factory setting (off by default)\n' "$label"
            continue
        fi
        state=$(svc_state "$label")
        case "$state" in
            protected) continue ;;
            disabled) state='already off' ;;
            enabled+idle|enabled+running)
                PLAN+=("$label")
                DRIFT=$((DRIFT+1)); state="active or available ($state)" ;;
            disabled+loaded|disabled+running) DRIFT=$((DRIFT+1)); state="still loaded ($state)" ;;
            *) UNKNOWN=$((UNKNOWN+1)); state="check failed ($state)" ;;
        esac
        CHECKED=$((CHECKED+1))
        printf '%-38s %-35s %s\n' "$label" "$state" "$E_DESC"
    done
    printf 'Checked %d jobs. Not fully stopped: %d. Uncertain: %d. New overrides planned: %d.\n' "$CHECKED" "$DRIFT" "$UNKNOWN" "${#PLAN[@]}"
    [ "$CHECKED" -gt 0 ] && [ "$UNKNOWN" -eq 0 ]
}

confirm_appliance() {
    local answer
    printf 'Type %s to continue, or press Return to cancel: ' "$1"
    IFS= read -r answer < /dev/tty && [ "$answer" = "$1" ]
}

# Root-private, single outstanding run. Record intent before each operation so
# an interruption never loses the recovery list. Do not source saved data.
open_run() {
    [ "$EUID" -eq 0 ] || { err 'Use sudo for this step.'; return 1; }
    [ ! -L "$STATE_DIR" ] && { [ -d "$STATE_DIR" ] || mkdir -m 700 "$STATE_DIR"; } || return 1
    [ "$(stat -f '%u:%OLp' "$STATE_DIR")" = 0:700 ] || { err 'Unsafe recovery folder.'; return 1; }
    shlock -p "$$" -f "$STATE_DIR/lock" || { err 'Another run is active.'; return 1; }
    trap 'rm -f "$STATE_DIR/lock" "${IDX_FILE:-}"' EXIT
    LOG=$(mktemp "$STATE_DIR/run.XXXXXX") || return 1
    exec > >(tee -a "$LOG") 2>&1
    log "Log: $LOG"
}

apply_plan() {
    local label path db value
    [ ! -e "$JOURNAL" ] || { err 'An earlier run is recorded. Verify it or use --restore before applying again.'; return 1; }
    [ "${#PLAN[@]}" -gt 0 ] || { log 'Nothing new to disable.'; [ "$DRIFT" -eq 0 ]; return; }
    db=$(override_db_path system) || return 1
    [ ! -L "$db" ] && plutil -lint "$db" >/dev/null || { err 'Cannot validate service database.'; return 1; }
    confirm_appliance APPLY || { log 'Cancelled. No service changes.'; return 1; }
    for label in "${PLAN[@]}"; do
        path=$(idx_lookup "$label") || return 1
        [[ $path == system$'\t'* ]] || return 1
        refresh_disabled system || return 1
        if is_disabled system "$label" || factory_off "$label" "${path#*$'\t'}"; then
            warn "$label changed during review; skipping"; C_FAIL=$((C_FAIL+1)); continue
        fi
        value=$(/usr/libexec/PlistBuddy -c "Print :$label" "$db" 2>/dev/null) || value=''
        if [ -n "$value" ] && [ "$value" != false ]; then
            warn "$label has a conflicting disk override; leaving unchanged"; C_FAIL=$((C_FAIL+1)); continue
        fi
        printf '%s\n' "$label" >> "$JOURNAL" || return 1
        act_one disable "$label" system "${path#*$'\t'}"
    done
    finish_apply
    log "Stopped now: $C_DONE. Still loaded or deferred: $C_STILL. Failed or refused: $((C_FAIL+C_REFUSED))."
    log 'To undo this run: sudo ./machete.sh --restore'
    if ! apply_status || [ "$DRIFT" -ne "${#PLAN[@]}" ]; then
        err 'Some jobs may still run. Review the warnings before restarting. Do not repeat the apply command.'
        return 1
    fi
    ok 'Restart manually, then repeat your selection with --verify.'
}

restore_plan() {
    local label
    [ -f "$JOURNAL" ] && [ ! -L "$JOURNAL" ] || { err 'No appliance changes recorded.'; return 1; }
    echo 'Re-enable only the jobs recorded by the last appliance run:'
    while IFS= read -r label; do
        case "$label" in ''|*[!a-zA-Z0-9_.-]*) err 'Invalid recovery list'; return 1 ;; esac
        printf '  %s\n' "$label"
    done < "$JOURNAL"
    confirm_appliance RESTORE || { log 'Cancelled.'; return 1; }
    while IFS= read -r label; do
        # Let launchd start jobs normally at reboot, never bootstrap a path from the journal.
        if launchctl enable "system/$label" && refresh_disabled system && ! is_disabled system "$label" && queue_override system "$label" false; then
            ok "Enabled $label"
        else err "Could not enable $label"; C_FAIL=$((C_FAIL+1)); fi
    done < "$JOURNAL"
    finish_apply
    apply_status || { err 'Restore incomplete. Keep the recovery list and retry.'; return 1; }
    mv "$JOURNAL" "$LOG.restored" || return 1
    ok 'Overrides enabled. Restart the Mac to reload services.'
}

appliance_main() {
    set -uo pipefail
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
    umask 077
    local action='' profile='' dry=false benchmark=false wired=false pause='' arg
    STATE_DIR=/var/db/machete-appliance; JOURNAL="$STATE_DIR/changed"
    SKIP_FILTER=''; ITEM_FILTER=''; GROUP_FILTER=''; RESTORE_MODE=false
    MINIMAL_DESKTOP=true; SYSTEM_ONLY=true; AGGRESSIVE=true
    [ $# -gt 0 ] || { appliance_help; return 0; }
    while [ $# -gt 0 ]; do
        arg=$1
        case "$arg" in
            --help|-h) appliance_help; return 0 ;;
            --baseline|--compare|--audit|--verify|--restore)
                [ -z "$action" ] || { err 'Choose one action.'; return 2; }; action=${arg#--} ;;
            --headless|--inference-appliance)
                [ -z "$profile" ] || { err 'Choose one profile.'; return 2; }
                if [ "$arg" = --headless ]; then profile=headless; else profile=appliance; fi ;;
            --ethernet-only) wired=true ;;
            --dry-run) dry=true ;;
            --benchmark) benchmark=true ;;
            --skip|--pause)
                need_arg "$arg" "$#" "${2:-}" || return 2
                if [ "$arg" = --skip ]; then SKIP_FILTER=${SKIP_FILTER:+$SKIP_FILTER,}$2
                else [ -z "$pause" ] || { err 'Choose one local daemon.'; return 2; }; pause=$2; fi; shift ;;
            *) err "Unknown option: $arg. Run ./machete.sh --help"; return 2 ;;
        esac
        shift
    done
    [ "$(uname -s)" = Darwin ] || { err 'This command requires macOS.'; return 1; }
    case "$action" in
        audit|baseline|compare|restore)
            [ -z "$profile$pause$SKIP_FILTER" ] && [ "$dry$wired" = falsefalse ] || { err 'Run this action on its own.'; return 2; } ;;
        verify) [ "$dry" = false ] || return 2 ;;
        '') [ -n "$profile" ] || { appliance_help; return 2; } ;;
    esac
    case "$action" in baseline|compare) ;; *) [ "$benchmark" = false ] || return 2 ;; esac
    case "$action" in
        restore) open_run && restore_plan; return $? ;;
        baseline|compare|audit)
            [ "$EUID" -ne 0 ] || { err 'Run measurements without sudo.'; return 1; }
            if [ "$action" = audit ]; then resolve_user && appliance_audit; else measure "$action" "$benchmark"; fi; return $? ;;
    esac
    if [ "$wired" = true ] && ! check_ethernet; then
        err 'Connect Ethernet and switch Wi-Fi off locally first. Network settings were not changed.'; return 1
    fi
    appliance_registry "${profile:-appliance}"
    build_index
    if [ -n "$pause" ]; then add_local_job "$pause" || { err 'Cannot validate that local system daemon. Nothing changed.'; return 2; }; fi
    SYSTEM_LABELS=$(cut -f1 "$IDX_FILE" | paste -sd, -) || return 1
    validate_filters
    echo 'Only system services are selected. This does not log you out or change network settings.'
    plan_jobs || { err 'Plan incomplete. No changes made.'; return 1; }
    if [ "$action" = verify ]; then
        [ "$DRIFT" -eq 0 ] || { err 'Some jobs are still available or loaded. Check the list above.'; return 1; }
        ok 'All selected jobs are off and unloaded.'; return 0
    fi
    if [ "$dry" = true ]; then echo 'Preview only. Nothing was changed.'; return 0; fi
    if [ "$EUID" -ne 0 ]; then
        err 'Preview only. To apply, repeat the same command with sudo at the beginning.'; return 1
    fi
    warn 'Selected features may stop working. Check backups, SSH and model access first. macOS may refuse or undo changes.'
    if [ "$profile" = appliance ]; then
        warn 'This profile targets Time Machine, Spotlight, printing and Apple model services unless excluded. Use --skip backupd,backupd-helper to keep Time Machine.'
    fi
    open_run && apply_plan
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then appliance_main "$@"; fi
