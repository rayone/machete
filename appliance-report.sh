#!/bin/bash
# On-demand measurements for machete.sh. No agents, timers or model downloads.
report_vm() {
    awk '
        NR==1 && /page size of [0-9]+ bytes/ {mb=$(NF-1)/1048576}
        /^Pages wired down:/ {w=$NF; nw=1}
        /^Pages occupied by compressor:/ {c=$NF; nc=1}
        /^Anonymous pages:/ {a=$NF; na=1}
        END {
            if (!mb || !nw || !nc || !na) exit 1
            printf "Wired_MiB %.1f\nCompressor_MiB %.1f\nAnonymous_MiB %.1f\n",w*mb,c*mb,a*mb
        }'
}

report_top() {
    # IDLEW is cumulative. Only difference PIDs present in both samples.
    awk '
        /^Processes:/ {pass++; processes=$2; rows=0}
        /^CPU usage:/ && pass==2 && $NF=="idle" {idle=$(NF-1)+0; cpu=1}
        $1=="PID" && $2=="IDLEW" {rows=1; next}
        rows && $1~/^[0-9]+$/ && $2~/^[0-9]+[+-]?$/ {
            if(pass==1) first[$1]=$2+0
            else if(($1 in first) && $2+0>=first[$1]) {wake+=($2+0)-first[$1]; matched++}
        }
        END {
            if(pass!=2 || !cpu || !processes) exit 1
            printf "Processes %d\nCPU_busy_percent %.2f\n", processes,100-idle
            if(matched) printf "Idle_wakeups_sample %d\n",wake
        }'
}

written_bytes() {
    ioreg -r -c IOBlockStorageDriver -d 1 -l -w0 | awk -F'"Bytes \\(Write\\)"=' '
        /"Statistics"/ && NF>1 {bytes+=$2; seen=1}
        END {if(!seen) exit 1; printf "%.0f\n",bytes}'
}

report_inference() {
    # Fixed local llama.cpp request. Never send user prompts, credentials or files.
    local reply key value
    reply=$(curl -q --noproxy '*' -fsS --max-time 180 -H 'Content-Type: application/json' \
        --data '{"prompt":"List the positive integers in order, starting at one:","n_predict":128,"ignore_eos":true,"temperature":0,"cache_prompt":false,"stream":false}' \
        http://127.0.0.1:8080/completion) || return 1
    for key in prompt_per_second predicted_per_second; do
        value=$(plutil -extract "timings.$key" raw -o - - <<< "$reply") || return 1
        [[ $value =~ ^[0-9]+([.][0-9]+)?$ ]] || return 1
        printf '%s %s\n' "$key" "$value"
    done
}

collect_metrics() {
    local start end
    vm_stat | report_vm || return 1
    start=$(written_bytes) || start=''
    top -l 2 -s 3 -stats pid,idlew | report_top || return 1
    end=$(written_bytes) || end=''
    if [ -n "$start" ] && [ -n "$end" ] && [ "$end" -ge "$start" ]; then
        awk -v n="$((end-start))" 'BEGIN {printf "Disk_written_MiB_sample %.2f\n",n/1048576}'
    fi
    if [ "$1" = true ]; then
        report_inference || { echo 'No usable llama.cpp timings at 127.0.0.1:8080. Check the server or omit --benchmark.' >&2; return 1; }
    fi
}

compare_metrics() {
    awk '
        NR==FNR {before[$1]=$2; next}
        FNR==1 {printf "%-28s %12s %12s %12s\n", "Measure","Before","Now","Change"}
        $1 in before {printf "%-28s %12.2f %12.2f %+12.2f\n",$1,before[$1],$2,$2-before[$1]; count++}
        END {if (!count) exit 1}' "$1" -
}

measure() {
    local folder="$HOME/.machete" base data tmp
    base="$folder/baseline.txt"
    [ "$2" = false ] || base="$folder/benchmark.txt"
    if [ "$1" = compare ] && [ ! -s "$base" ]; then
        echo 'No matching baseline. Run --baseline first with the same benchmark option.' >&2; return 1
    fi
    echo 'Measuring this Mac for about three seconds...'
    data=$(collect_metrics "$2") || { echo 'Measurement failed; saved results were not changed.' >&2; return 1; }
    if [ "$1" = baseline ]; then
        mkdir -p "$folder" || return 1
        tmp=$(mktemp "$folder/before.XXXXXX") || return 1
        printf '%s\n' "$data" > "$tmp" && mv -f "$tmp" "$base" || { rm -f "$tmp"; return 1; }
        printf 'Saved your starting numbers in %s\n%s\n' "$base" "$data"
    else
        compare_metrics "$base" <<< "$data" || return 1
        echo 'Lower background activity is better. Higher tokens per second is better. Repeat noisy measurements.'
    fi
}

appliance_audit() {
    local domain dir file label
    memory_report
    echo 'Desktop owner (root or loginwindow usually means logged out):'
    stat -f '%Su' /dev/console
    if defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser >/dev/null 2>&1; then
        echo 'Automatic login appears enabled. Turn it off in System Settings > Users & Groups.'
    fi
    echo 'Running launchd jobs (PID and name; not all processes are launchd jobs):'
    for domain in system "user/$REAL_UID" "gui/$REAL_UID"; do
        echo "--- $domain ---"
        launchctl print "$domain" 2>/dev/null | awk '
            $1=="services" && $2=="=" {inside=1; next}
            inside && $1=="}" {inside=0}
            inside && $1+0>0 {print $1,$3}' || echo 'Session unavailable'
    done
    echo 'Locally installed startup files (not necessarily running; leave unknown items alone):'
    for dir in /Library/LaunchDaemons /Library/LaunchAgents "$HOME/Library/LaunchAgents"; do
        for file in "$dir"/*.plist; do
            [ -f "$file" ] || continue
            label=$(plutil -extract Label raw -o - "$file" 2>/dev/null) || label='unreadable'
            printf '%s  %s\n' "$label" "$file"
        done
    done
    echo 'Also review System Settings > General > Login Items & Extensions. Nothing was changed.'
}
