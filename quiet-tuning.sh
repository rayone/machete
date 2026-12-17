#!/bin/bash
# Sourced controls; no operations at source time and no background process.
quiet_tailspin() { /usr/bin/tailspin "$@"; }
quiet_log() { /usr/bin/log "$@"; }
quiet_tailspin_state() {
    local output
    output=$(quiet_tailspin info 2>&1) || return 1
    case "$output" in
        *'has been disabled'*) echo disabled ;;
        *'has been enabled'*) echo enabled ;;
        *) return 1 ;;
    esac
}
quiet_apply() {
    local num="$1" key="$2" desc="$3" current rc desired output
    if [ "$key" = tailspin_disable ]; then
        current=$(quiet_tailspin_state) || current='unavailable (requires supported native status)'
        _run_item "$num" "$key" "$desc" "$current" 'enable collection (not saved prior state)' disabled
    else
        current=$(quiet_log config --status 2>&1) || current='unavailable (requires root)'
        _run_item "$num" "$key" "$desc" "$current" 'persist:default' 'persist:off (less forensic history)'
    fi
    rc=$?
    [ "$rc" -ne 1 ] || return 0
    [ "$DRY_RUN" = false ] || return 0
    if [ "$key" = tailspin_disable ]; then
        desired=disabled
        [ "$rc" -ne 2 ] || desired=enabled
        current=$(quiet_tailspin_state) || { warn 'Cannot determine Tailspin state'; return 1; }
        if [ "$current" != "$desired" ]; then
            if [ "$desired" = disabled ]; then
                quiet_tailspin disable || { warn 'Tailspin disable failed'; return 1; }
            else
                quiet_tailspin enable || { warn 'Tailspin enable failed'; return 1; }
            fi
        fi
        current=$(quiet_tailspin_state) || { warn 'Cannot read back Tailspin'; return 1; }
        [ "$current" = "$desired" ] || { warn 'Tailspin read-back mismatch'; return 1; }
        ok "Tailspin $desired"
    else
        desired=off
        [ "$rc" -ne 2 ] || desired=default
        quiet_log config --mode "persist:$desired" || { warn 'Unified log persistence change failed'; return 1; }
        output=$(quiet_log config --status 2>&1) || { warn 'Cannot read back log configuration'; return 1; }
        if [ "$desired" = off ] && ! printf '%s\n' "$output" | grep -Ei 'persist[[:space:]:=]+off' >/dev/null; then
            warn "Cannot confirm persist:off from native status: $output"; return 1
        fi
        ok "Requested unified log persist:$desired; native status: $output"
    fi
}
apply_tailspin_disable() { quiet_apply "$1" tailspin_disable "$2"; }
apply_unified_log_persistence() { quiet_apply "$1" unified_log_persistence "$2"; }
