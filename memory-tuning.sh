#!/bin/bash
# Read-only diagnostics and runtime-only GPU budget controls. Caller supplies warn/ok/log.
# iogpu is a private driver interface; unsupported systems must fail without writes.
memory_gpu_target_mb() {
    local bytes="$1" reserve="$2"
    case "$bytes" in ''|*[!0-9]*|0*) return 1 ;; esac
    case "$reserve" in ''|*[!0-9]*|0*) return 1 ;; esac
    [ "${#bytes}" -le 15 ] && [ "${#reserve}" -le 5 ] || return 1
    # Policy guard, not an Apple guarantee: retain at least 4 GiB outside this ceiling.
    [ "$reserve" -ge 4 ] && [ "$reserve" -le 65536 ] || return 1
    local target=$((bytes / 1048576 - reserve * 1024))
    [ "$target" -gt 0 ] || return 1
    printf '%s\n' "$target"
}

memory_read_gpu_limit() {
    local value
    value=$(sysctl -n iogpu.wired_limit_mb 2>/dev/null) || return 1
    case "$value" in ''|*[!0-9]*) return 1 ;; esac
    [ "${#value}" -le 9 ] || return 1
    printf '%s\n' "$value"
}

memory_set_gpu_limit() {
    local target="$1" previous output actual
    case "$target" in ''|*[!0-9]*) warn 'Invalid GPU ceiling'; return 1 ;; esac
    [ "${#target}" -le 9 ] || { warn 'Invalid GPU ceiling'; return 1; }
    [ "$(uname -m)" = arm64 ] || { warn 'GPU tuning requires Apple Silicon'; return 1; }
    previous=$(memory_read_gpu_limit) || { warn 'GPU wired-limit interface unavailable; no change'; return 1; }
    log "Previous GPU ceiling: $previous; rollback: sudo sysctl -w iogpu.wired_limit_mb=$previous"
    [ "$previous" != "$target" ] || { ok "GPU ceiling already $target MiB"; return 0; }
    if ! output=$(sysctl -w "iogpu.wired_limit_mb=$target" 2>&1); then
        warn "GPU ceiling write failed: $output"; return 1
    fi
    actual=$(memory_read_gpu_limit) || { warn 'Cannot confirm GPU ceiling after write; use logged rollback'; return 1; }
    [ "$actual" = "$target" ] || { warn "GPU ceiling read-back mismatch: wanted $target, got $actual"; return 1; }
    ok "GPU ceiling = $actual MiB; this neither reserves nor frees RAM"
}

# Convert resident page counts using the host page size, not a fixed 4/16 KiB.
memory_vm_summary() {
    awk '
        NR == 1 && /page size of [0-9]+ bytes/ { size = $(NF-1) + 0 }
        /^Pages wired down:/ { wired = $NF + 0; w = 1 }
        /^Pages occupied by compressor:/ { compressed = $NF + 0; c = 1 }
        END {
            if (!size || !w || !c) exit 1
            printf "Wired: %.1f MiB | Compressor resident: %.1f MiB\n", wired * size / 1048576, compressed * size / 1048576
        }'
}

memory_report() {
    local bytes limit counters
    printf 'MEMORY REPORT (read-only; no pressure generation)\n'
    if bytes=$(sysctl -n hw.memsize 2>/dev/null); then
        printf 'Physical memory (bytes): %s\n' "$bytes"
    else printf 'Physical memory: unavailable\n'; fi
    if limit=$(memory_read_gpu_limit); then
        printf 'GPU wired ceiling (driver MiB): %s (0 = driver default, not unlimited)\n' "$limit"
    else printf 'GPU wired ceiling: unavailable\n'; fi
    printf '\nSwap usage (not a paging-rate measurement):\n'
    sysctl vm.swapusage 2>/dev/null || printf 'Unavailable\n'
    printf '\nVM snapshot (swapins/outs are cumulative since boot):\n'
    if counters=$(vm_stat); then
        memory_vm_summary <<< "$counters" || printf 'VM size summary unavailable\n'
        printf '%s\n' "$counters"
    else printf 'Unavailable\n'; fi
    printf '\nLargest processes by RSS (shared pages overlap; do not sum):\n'
    printf '    PID   RSS MiB   CPU%%  Name\n'
    ps -A -o pid=,rss=,pcpu=,ucomm= | sort -k2,2nr | awk '
        NR <= 15 { printf "%7d %9.1f %6s  ", $1, $2 / 1024, $3; sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+[^[:space:]]+[[:space:]]+/, ""); print }
    ' || printf 'Unavailable\n'
    printf '\nMemory-pressure query (free percentage is not GPU capacity):\n'
    /usr/bin/memory_pressure -Q || printf 'Unavailable\n'
    printf '\nStartup filesystem space (swap needs free disk):\n'
    /bin/df -h / || printf 'Unavailable\n'
}
