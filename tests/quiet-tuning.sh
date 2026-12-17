#!/bin/bash
set -uo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/quiet-tuning.sh"
warn() { :; }; ok() { :; }
_run_item() { return "$CHOICE"; }
quiet_tailspin() {
    case "$1" in
        info) printf 'tailspin has been %s\n' "$TAIL" ;;
        disable) WRITES=$((WRITES+1)); [ "$STUCK" = true ] || TAIL=disabled ;;
        enable) WRITES=$((WRITES+1)); TAIL=enabled ;;
        *) return 99 ;;
    esac
}
quiet_log() {
    [ "$1" = config ] || return 99
    if [ "$2" = --status ]; then printf 'System mode = persist:%s\n' "$PERSIST"; return; fi
    [ "$FAIL_LOG" = false ] || return 77
    [ "$2" = --mode ] || return 99
    WRITES=$((WRITES+1)); PERSIST="${3#persist:}"
}
CHOICE=0; DRY_RUN=false; WRITES=0; TAIL=enabled; PERSIST=default; STUCK=false; FAIL_LOG=false
apply_tailspin_disable 1 sampling || exit 1
[ "$TAIL" = disabled ] || exit 1
apply_unified_log_persistence 2 storage || exit 1
[ "$PERSIST" = off ] || exit 1
CHOICE=2
apply_tailspin_disable 1 sampling || exit 1
[ "$TAIL" = enabled ] || exit 1
apply_unified_log_persistence 2 storage || exit 1
[ "$PERSIST" = default ] || exit 1
DRY_RUN=true; WRITES=0; CHOICE=1
apply_tailspin_disable 1 sampling; apply_unified_log_persistence 2 storage
[ "$WRITES" -eq 0 ] || exit 1
DRY_RUN=false; CHOICE=0; FAIL_LOG=true
if apply_unified_log_persistence 2 storage; then echo 'Ignored native configuration failure' >&2; exit 1; fi
STUCK=true
if apply_tailspin_disable 1 sampling; then echo 'Ignored sampling read-back mismatch' >&2; exit 1; fi
echo 'PASS native diagnostic-control transitions, recovery actions, dry-run isolation and failure propagation'
