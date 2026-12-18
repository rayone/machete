#!/bin/bash
set -euo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/appliance-report.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work"
vm_stat() {
    printf 'Mach Virtual Memory Statistics: (page size of 16384 bytes)\nPages wired down: %s.\nPages occupied by compressor: 32.\nAnonymous pages: 640.\n' "$pages"
}
top() {
    printf 'Processes: 120 total\nPID IDLEW\n14 100\n12 200\nProcesses: 110 total\nCPU usage: 3.00%% user, 4.50%% sys, 92.50%% idle\nPID IDLEW\n14 105+\n20 5555\n'
}
ioreg() { printf '"Statistics" = {"Bytes (Write)"=1234}\n'; }
curl() {
    [ "$available" = yes ] || return 1
    echo '{"timings":{"prompt_per_second":151.0,"predicted_per_second":24.5}}'
}
pages=128
if measure compare false; then exit 1; fi
measure baseline false > "$work/out"
grep -Fx 'Wired_MiB 2.0' "$work/out"
grep -Fx 'Idle_wakeups_sample 5' "$work/out"
grep -Fx 'CPU_busy_percent 7.50' "$work/out"
grep -Fx 'Disk_written_MiB_sample 0.00' "$work/out"
pages=64
measure compare false > "$work/result"
grep -E '^Wired_MiB +2.00 +1.00 +-1.00' "$work/result"
available=yes
measure baseline true > "$work/out"
grep -F 'predicted_per_second 24.5' "$work/out"
available=no
if measure baseline true; then exit 1; fi
grep -F 'predicted_per_second 24.5' "$HOME/.machete/benchmark.txt"
grep -F 'Wired_MiB 2.0' "$HOME/.machete/baseline.txt"
if report_vm <<< 'bad format'; then exit 1; fi
if report_top <<< 'bad format'; then exit 1; fi
echo 'PASS snapshot parsing, comparison, local benchmark and preserving baseline after errors'
