#!/bin/bash
# ==============================================================================
# SNAPSHOT MANAGER - List and Delete APFS Snapshots
#
# USAGE:
#   sudo ./snapshots.sh              # Interactive selection
#   sudo ./snapshots.sh list         # List all snapshots
#   sudo ./snapshots.sh delete <uuid> # Delete specific snapshot
#   sudo ./snapshots.sh delete-all   # Delete all but current boot
#
# WARNING:
#   - Cannot delete the current boot snapshot
#   - Deleting restore snapshots removes rollback points
# ==============================================================================

set -uo pipefail

RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'; CYAN=$'\033[0;36m'; BOLD=$'\033[1m'; RESET=$'\033[0m'
ok()   { echo "${GREEN}  OK   $*${RESET}"; }
warn() { echo "${YELLOW}  WARN $*${RESET}"; }
err()  { echo "${RED}  ERR  $*${RESET}"; }
log()  { echo "  ...  $*"; }
die()  { err "$*"; exit 1; }

init_volume() {
    local info snapshot
    info=$(diskutil info -plist /) || die "Cannot read the running system volume."
    SYSTEM_ID=$(printf '%s\n' "$info" | plutil -extract DeviceIdentifier raw -o - -) || die "Missing running volume identity."
    SNAP_SLICE="$SYSTEM_ID"
    snapshot=$(printf '%s\n' "$info" | plutil -extract APFSSnapshot raw -o - - 2>/dev/null) || snapshot=false
    if [ "$snapshot" = true ]; then SYSTEM_ID="${SYSTEM_ID%s*}"; fi
    [[ $SYSTEM_ID =~ ^disk[0-9]+s[0-9]+$ ]] || die "Invalid running APFS volume: $SYSTEM_ID"
    SYSTEM_DEV="/dev/$SYSTEM_ID"
    CURRENT_BOOT_UUID=$(printf '%s\n' "$info" | plutil -extract APFSSnapshotUUID raw -o - - 2>/dev/null) || CURRENT_BOOT_UUID=""
    log "Running system volume: $SYSTEM_DEV"
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SNAP_META="$SCRIPT_DIR/snapshot-metadata.tsv"
# shellcheck source=apfs.sh
source "$SCRIPT_DIR/apfs.sh" || exit 1

get_snapshots() {
    local snap_data
    if snap_data=$(diskutil apfs listSnapshots "$SYSTEM_ID" 2>/dev/null); then
        printf '%s\n' "$snap_data"
    elif snap_data=$(diskutil apfs listSnapshots "$SNAP_SLICE" 2>/dev/null); then
        printf '%s\n' "$snap_data"
    else
        return 1
    fi
}

parse_snapshots() {
    local snap_data="$1"
    SNAP_UUIDS=()
    SNAP_NAMES=()
    SNAP_XIDS=()
    SNAP_SIZES=()
    
    local _cur_uuid="" _cur_name="" _cur_xid="" _cur_size=""
    
    while IFS= read -r line; do
        if [[ "$line" =~ ^\+--[[:space:]]([[:xdigit:]-]{36}) ]]; then
            if [ -n "$_cur_uuid" ]; then
                SNAP_UUIDS+=("$_cur_uuid")
                SNAP_NAMES+=("$_cur_name")
                SNAP_XIDS+=("$_cur_xid")
                SNAP_SIZES+=("$_cur_size")
            fi
            _cur_uuid="${BASH_REMATCH[1]}"
            _cur_name=""
            _cur_xid=""
            _cur_size=""
        elif [[ "$line" =~ Name:[[:space:]]+(.+) ]]; then
            _cur_name="${BASH_REMATCH[1]}"
        elif [[ "$line" =~ XID:[[:space:]]+([0-9]+) ]]; then
            _cur_xid="${BASH_REMATCH[1]}"
        elif [[ "$line" =~ "Purgeable"[[:space:]]*:[[:space:]]*(.+) ]]; then
            _cur_size="${BASH_REMATCH[1]}"
        fi
    done <<< "$snap_data"
    
    if [ -n "$_cur_uuid" ]; then
        SNAP_UUIDS+=("$_cur_uuid")
        SNAP_NAMES+=("$_cur_name")
        SNAP_XIDS+=("$_cur_xid")
        SNAP_SIZES+=("$_cur_size")
    fi
}

find_boot_snapshot() {
    apfs_boot_snapshot_uuids "$1" "$CURRENT_BOOT_UUID"
}

assert_deletable() {
    local data
    data=$(get_snapshots) || { err "Cannot refresh snapshot list; refusing deletion."; return 1; }
    if ! apfs_can_delete_snapshot "$1" "$data" "$CURRENT_BOOT_UUID"; then
        err "Refusing absent/protected snapshot, or current-boot identity is unknown: $1"
        return 1
    fi
}

_meta_lookup() {
    local uuid="$1" field="$2"
    [ -f "$SNAP_META" ] || return
    awk -F'\t' -v u="$uuid" -v f="$field" '$1 == u {print $f; exit}' "$SNAP_META"
}

list_snapshots() {
    echo ""
    echo "============================================================"
    echo "  APFS SNAPSHOTS ON $SYSTEM_DEV"
    echo "============================================================"
    echo ""
    
    local snap_data
    snap_data=$(get_snapshots) || { err "Cannot read snapshots on $SYSTEM_DEV"; return 1; }
    
    if [ -z "$snap_data" ]; then
        warn "No snapshots found on $SYSTEM_DEV"
        return 1
    fi
    
    parse_snapshots "$snap_data"
    
    if [ ${#SNAP_UUIDS[@]} -eq 0 ]; then
        warn "No snapshots found"
        return 1
    fi
    
    local boot_uuid
    boot_uuid=$(find_boot_snapshot "$snap_data")
    
    local total_count=${#SNAP_UUIDS[@]}
    local boot_count=0 debloat_count=0
    
    for i in "${!SNAP_UUIDS[@]}"; do
        local uuid="${SNAP_UUIDS[$i]}"
        local name="${SNAP_NAMES[$i]}"
        local xid="${SNAP_XIDS[$i]}"
        local num=$((i + 1))
        
        local type="" protected=""
        
        if printf '%s\n' "$boot_uuid" | grep -iFx "$uuid" >/dev/null; then
            type="CURRENT BOOT"
            protected="${CYAN}[PROTECTED]${RESET}"
            boot_count=$((boot_count + 1))
        elif echo "$name" | grep -q "debloat\.restore"; then
            type="pre-debloat restore point"
            debloat_count=$((debloat_count + 1))
        elif echo "$name" | grep -q "bless"; then
            type="debloat boot snapshot"
            debloat_count=$((debloat_count + 1))
        elif echo "$name" | grep -q "os\.update"; then
            type="stock macOS (original install)"
        elif echo "$name" | grep -q "TimeMachine"; then
            type="Time Machine backup"
        else
            type="$name"
        fi
        
        local meta_date; meta_date=$(_meta_lookup "$uuid" 2)
        local meta_feats; meta_feats=$(_meta_lookup "$uuid" 4)
        
        if [ -n "$(_meta_lookup "$uuid" 3)" ]; then
            case "$(_meta_lookup "$uuid" 3)" in
                restore) type="pre-debloat restore point" ;;
                boot)    type="debloat boot snapshot" ;;
            esac
        fi
        
        printf "  ${BOLD}[%2d]${RESET} %s %s\n" "$num" "$type" "$protected"
        printf "        UUID:  %s\n" "$uuid"
        [ -n "$xid" ] && printf "        XID:   %s\n" "$xid"
        [ -n "$meta_date" ] && printf "        Date:  %s\n" "$meta_date"
        [ -n "$meta_feats" ] && printf "        Features: %s\n" "$meta_feats"
        echo ""
    done
    
    echo "  ────────────────────────────────────────────────────────────"
    printf "  Total: %d snapshots" "$total_count"
    [ $boot_count -gt 0 ] && printf "  |  Boot: %d" "$boot_count"
    [ $debloat_count -gt 0 ] && printf "  |  Debloat: %d" "$debloat_count"
    echo ""
    echo ""
}

delete_snapshot() {
    local uuid="$1"
    
    apfs_valid_uuid "$uuid" || { err "Usage: $0 delete <snapshot-uuid>"; return 2; }
    assert_deletable "$uuid" || return 1
    local snap_data
    snap_data=$(get_snapshots) || return 1
    
    local snap_name="(unknown)"
    parse_snapshots "$snap_data"
    for i in "${!SNAP_UUIDS[@]}"; do
        if [ "${SNAP_UUIDS[$i]}" = "$uuid" ]; then
            snap_name="${SNAP_NAMES[$i]}"
            break
        fi
    done
    
    echo ""
    warn "About to DELETE snapshot:"
    echo ""
    echo "  UUID: $uuid"
    echo "  Name: $snap_name"
    echo ""
    printf "  Confirm? [y/N]: "
    read -r confirm < /dev/tty || return 1
    
    if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
        log "Cancelled"
        return 0
    fi
    
    echo ""
    log "Deleting snapshot $uuid..."
    
    # Refresh protections after the prompt; next-boot selection may have changed.
    assert_deletable "$uuid" || return 1
    if diskutil apfs deleteSnapshot "$SYSTEM_ID" -uuid "$uuid" 2>&1; then
        ok "Snapshot deleted: $uuid"
    else
        err "Failed to delete snapshot"
        exit 1
    fi
}

delete_all_non_boot() {
    local snap_data; snap_data=$(get_snapshots) || return 1
    local boot_uuid; boot_uuid=$(find_boot_snapshot "$snap_data") || {
        err "Cannot identify current boot snapshot; refusing bulk deletion."; return 1;
    }
    
    parse_snapshots "$snap_data"
    
    local to_delete=()
    for i in "${!SNAP_UUIDS[@]}"; do
        if ! printf '%s\n' "$boot_uuid" | grep -iFx "${SNAP_UUIDS[$i]}" >/dev/null; then
            to_delete+=("${SNAP_UUIDS[$i]}")
        fi
    done
    
    if [ ${#to_delete[@]} -eq 0 ]; then
        ok "No snapshots to delete (only boot snapshot exists)"
        return 0
    fi
    
    echo ""
    warn "About to DELETE ${#to_delete[@]} snapshot(s):"
    echo ""
    
    for uuid in "${to_delete[@]}"; do
        for i in "${!SNAP_UUIDS[@]}"; do
            if [ "${SNAP_UUIDS[$i]}" = "$uuid" ]; then
                printf "  - %s (%s)\n" "$uuid" "${SNAP_NAMES[$i]}"
                break
            fi
        done
    done
    
    echo ""
    printf "  This action cannot be undone. Confirm? [y/N]: "
    read -r confirm < /dev/tty || return 1
    
    if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
        log "Cancelled"
        return 0
    fi
    
    echo ""
    
    
    local deleted=0 failed=0
    
    for uuid in "${to_delete[@]}"; do
        log "Deleting $uuid..."
        if assert_deletable "$uuid" && diskutil apfs deleteSnapshot "$SYSTEM_ID" -uuid "$uuid" 2>&1; then
            deleted=$((deleted + 1))
        else
            warn "Failed to delete: $uuid"
            failed=$((failed + 1))
        fi
    done
    
    echo ""
    ok "Deleted: $deleted  |  Failed: $failed"
    [ "$failed" -eq 0 ]
}

interactive_delete() {
    list_snapshots
    
    if [ ${#SNAP_UUIDS[@]} -eq 0 ]; then
        return 1
    fi
    
    echo "  ────────────────────────────────────────────────────────────"
    echo "  Enter snapshot number to DELETE, or 'q' to quit"
    echo ""
    printf "  Choice: "
    read -r choice < /dev/tty
    
    if [ "$choice" = "q" ] || [ "$choice" = "Q" ]; then
        log "Cancelled"
        return 0
    fi
    
    if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#SNAP_UUIDS[@]}" ]; then
        local uuid="${SNAP_UUIDS[$((choice - 1))]}"
        delete_snapshot "$uuid"
    else
        die "Invalid choice: $choice"
    fi
}

main() {
    set -uo pipefail
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
    case "${1:-}" in
        list|delete-all|"") [ $# -le 1 ] || die "Unexpected extra arguments." ;;
        delete) [ $# -eq 2 ] && apfs_valid_uuid "$2" || die "Usage: $0 delete <snapshot-uuid>" ;;
        *) die "Usage: $0 [list | delete <snapshot-uuid> | delete-all]" ;;
    esac
    [ "$EUID" -eq 0 ] || die "Must be run as root: sudo $0"
    init_volume
    case "${1:-}" in
        list) list_snapshots ;;
        delete) delete_snapshot "$2" ;;
        delete-all) delete_all_non_boot ;;
        "") interactive_delete ;;
    esac
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi