#!/bin/bash
# All writes are simulated using private files, never live sysctl.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d -t machete-memory-tests.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=../memory-tuning.sh
source "$ROOT/memory-tuning.sh"
warn() { printf '%s\n' "$*" >> "$TMP/warnings"; }
log() { :; }
ok() { printf '%s\n' "$*" >> "$TMP/success"; }
assert() { "$@" || { echo "FAIL: $*" >&2; exit 1; }; }
for size in 4096 16384; do
    pages=$((1048576 / size))
    summary=$(memory_vm_summary <<EOF
Mach Virtual Memory Statistics: (page size of $size bytes)
Pages wired down: $((2 * pages)).
Pages stored in compressor: 50000.
Pages occupied by compressor: $pages.
EOF
    ) || exit 1
    assert test "$summary" = 'Wired: 2.0 MiB | Compressor resident: 1.0 MiB'
done
if memory_vm_summary <<< 'unrecognized format'; then exit 1; fi
assert test "$(memory_gpu_target_mb 103079215104 6)" = 92160
assert test "$(memory_gpu_target_mb 103079215104 4)" = 94208
for reserve in 2 0 04 -1 '4+1' 999999999999999999999; do
    if memory_gpu_target_mb 103079215104 "$reserve"; then echo 'Unsafe headroom accepted' >&2; exit 1; fi
done
if memory_gpu_target_mb 4294967296 6; then exit 1; fi
if memory_gpu_target_mb '$(touch injected)' 6; then exit 1; fi
uname() { printf 'arm64\n'; }
printf 0 > "$TMP/state"
MODE=normal
sysctl() {
    if [ "$1" = -n ]; then
        [ "$MODE" != unsupported ] || return 1
        [ "$2" != hw.memsize ] || { echo 103079215104; return 0; }
        cat "$TMP/state"
    elif [ "$1" = -w ]; then
        printf '%s\n' "$2" >> "$TMP/writes"
        [ "$MODE" != denied ] || return 1
        [ "$MODE" = mismatch ] || printf '%s' "${2#*=}" > "$TMP/state"
    else return 98; fi
}
MODE=unsupported
if memory_set_gpu_limit 92160; then exit 1; fi
assert test ! -e "$TMP/writes"
MODE=denied
if memory_set_gpu_limit 92160; then exit 1; fi
assert test ! -e "$TMP/success"
MODE=mismatch
if memory_set_gpu_limit 92160; then exit 1; fi
assert test ! -e "$TMP/success"
MODE=normal
memory_set_gpu_limit 92160 || exit 1
assert test "$(cat "$TMP/state")" = 92160
memory_set_gpu_limit 0 || exit 1
assert test "$(cat "$TMP/state")" = 0
# Exercise the actual CLI selector with a fake driver; dry-run must never write.
export TMP
cat > "$TMP/env" <<'ENV'
sysctl() {
    case "$*" in
        '-n hw.memsize') echo 103079215104 ;;
        '-n iogpu.wired_limit_mb') echo 0 ;;
        '-n '*) echo 0 ;;
        *) echo 'Unexpected sysctl mutation' >> "$TMP/cli-writes"; return 98 ;;
    esac
}
uname() { if [ "$1" = -m ]; then echo arm64; else command uname "$@"; fi; }
ENV
BASH_ENV="$TMP/env" /bin/bash "$ROOT/optimize.sh" --dry-run --llm-memory > "$TMP/preview" || exit 1
grep -F 'Items to process: 1 of' "$TMP/preview" >/dev/null || exit 1
grep -F '92160 MiB' "$TMP/preview" >/dev/null || exit 1
assert test ! -e "$TMP/cli-writes"
# Invalid or conflicting options fail before any privileged execution.
BASH_ENV="$TMP/env" /bin/bash "$ROOT/optimize.sh" --dry-run --group network > "$TMP/network" || exit 1
if grep -F 'iogpu_wired_limit' "$TMP/network" >/dev/null; then echo 'Implicit GPU tuning selected' >&2; exit 1; fi
for args in '--llm-memory --gpu-headroom-gib 2' '--llm-memory --item ssh_server' '--gpu-headroom-gib 4'; do
    # Intentional word splitting of fixed, trusted test arguments.
    # shellcheck disable=SC2086
    if env -u BASH_ENV /bin/bash "$ROOT/optimize.sh" $args > /dev/null 2>&1; then exit 1; fi
done
printf 'PASS GPU budgets, unsafe input, unsupported driver, failed writes, read-back, reset and isolated CLI preview\n'
