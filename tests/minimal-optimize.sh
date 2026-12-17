#!/bin/bash
# CLI profile/preview tests. Mutating command stubs fail closed in the child shell.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d -t machete-desktop-tests.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT
output=$(/bin/bash "$ROOT/optimize.sh" --minimal-desktop --list) || exit 1
keys=$(printf '%s\n' "$output" | awk '$1 ~ /^[0-9]+$/ {print $2}')
for key in widgets_disable wallpaper_black reduce_motion reduce_transparency login_reopen state_restoration finder_preview_pane; do
    printf '%s\n' "$keys" | grep -xF "$key" >/dev/null || { echo "Missing desktop trim: $key" >&2; exit 1; }
done
for key in sysctl_perf sysctl_persist iogpu_wired_limit tcp_socket_buffer battery_charge_limit power_system_sleep_ac wol_ac ssh_server gatekeeper apple_autoupdate timezone computer_name saved_state_cleanup widget_cleanup ds_store_remove spotlight_boot_volume spotlight_pref_rules notifications_disable; do
    if printf '%s\n' "$keys" | grep -xF "$key" >/dev/null; then echo "Unrelated/destructive optimization selected: $key" >&2; exit 1; fi
done
output=$(/bin/bash "$ROOT/optimize.sh" --minimal-desktop --list --skip wallpaper_black,widgets_disable) || exit 1
keys=$(printf '%s\n' "$output" | awk '$1 ~ /^[0-9]+$/ {print $2}')
if printf '%s\n' "$keys" | grep -xE 'wallpaper_black|widgets_disable' >/dev/null; then exit 1; fi
for args in '--minimal-desktop --list --skip wallpaper_blak' '--list --group network,fake' '--list --item memory' '--minimal-desktop --llm-memory' '--minimal-desktop --memory-report' '--minimal-desktop --gpu-headroom-gib 4' '--minimal-desktop --group network' '--minimal-desktop --item ssh_server' '--minimal-desktop --backup'; do
    # Fixed trusted argument fixtures; splitting is intentional.
    # shellcheck disable=SC2086
    /bin/bash "$ROOT/optimize.sh" $args > /dev/null 2>&1
    status=$?
    [ "$status" -eq 2 ] || { echo "Expected argument rejection: $args (got $status)" >&2; exit 1; }
done
export TMP
cat > "$TMP/env" <<'ENV'
blocked() { printf '%s\n' "$*" >> "$TMP/mutations"; return 98; }
defaults() {
    case "$1" in read|read-type) return 1 ;; *) blocked "defaults $*" ;; esac
}
sudo() {
    while [ "$#" -gt 0 ]; do
        case "$1" in -H) shift ;; -u) shift 2 ;; defaults) shift; defaults "$@"; return $? ;; *) blocked "sudo $*"; return 98 ;; esac
    done
}
osascript() { blocked "osascript $*"; }
launchctl() { blocked "launchctl $*"; }
killall() { blocked "killall $*"; }
mdutil() { blocked "mdutil $*"; }
sysctl() { blocked "sysctl $*"; }
pmset() { blocked "pmset $*"; }
rm() { blocked "rm $*"; }
tee() { blocked "tee $*"; }
ENV
BASH_ENV="$TMP/env" /bin/bash "$ROOT/optimize.sh" --minimal-desktop --dry-run > "$TMP/preview" || exit 1
[ ! -e "$TMP/mutations" ] || { cat "$TMP/mutations" >&2; exit 1; }
grep -F 'finder_preview_pane' "$TMP/preview" | grep -F 'Optimized: false' >/dev/null || exit 1
BASH_ENV="$TMP/env" /bin/bash "$ROOT/optimize.sh" --item finder_preview_pane --dry-run > "$TMP/normal" || exit 1
grep -F 'finder_preview_pane' "$TMP/normal" | grep -F 'Optimized: true' >/dev/null || exit 1
printf 'PASS curated desktop selection, exclusions, conflicts, exceptions, hidden previews and non-mutating dry-run\n'
