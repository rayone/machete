#!/bin/bash
# Shared, side-effect-free APFS parsers for snapshot deletion and Recovery restore.

apfs_valid_uuid() {
    [[ $1 =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]
}

# diskutil's boot annotation can appear several lines after the UUID header.
# Keep both the currently running snapshot and any next-boot selection protected.
apfs_boot_snapshot_uuids() {
    local data="$1" current="$2"
    apfs_valid_uuid "$current" || return 1
    printf '%s\n' "$data" | awk -v current="$current" '
        /^\+-- / { uuid=$2 }
        /Will root to/ { if (uuid != "") protected[toupper(uuid)]=1 }
        END {
            protected[toupper(current)]=1
            for (uuid in protected) print uuid
        }'
}

apfs_has_snapshot() {
    local data="$1" uuid="$2"
    apfs_valid_uuid "$uuid" || return 1
    printf '%s\n' "$data" | awk -v uuid="$uuid" '
        /^\+-- / && toupper($2) == toupper(uuid) { found=1 }
        END { exit !found }'
}

# Fail closed when current-boot identity is unknown, the target is absent, or
# either running/next-boot identity matches. Does not invoke diskutil or mutate.
apfs_can_delete_snapshot() {
    local uuid="$1" data="$2" current="$3" protected
    apfs_has_snapshot "$data" "$uuid" || return 1
    protected=$(apfs_boot_snapshot_uuids "$data" "$current") || return 1
    if printf '%s\n' "$protected" | grep -iFx "$uuid" >/dev/null; then
        return 1
    fi
    return 0
}
