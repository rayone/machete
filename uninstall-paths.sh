#!/bin/bash
# Uninstall path/service helpers shared by the CLI and isolated tests.
# Caller supplies REAL_HOME, DRY_RUN, _should_skip and log/ok/warn/err helpers.
uninstall_fail() {
    ITEM_FAILED=true
    err "$*"
    return 1
}

uninstall_item_failed() { [ "${ITEM_FAILED:-false}" = true ]; }

discover_sysext() {
    local line ext_id ext_name team_id
    local pattern='([A-Z0-9]{10})[[:space:]]+([A-Za-z0-9._-]+)[[:space:]]+\('
    while IFS= read -r line; do
        [[ $line =~ $pattern ]] || continue
        team_id="${BASH_REMATCH[1]}"; ext_id="${BASH_REMATCH[2]}"
        ext_name="${line#*)}"; ext_name="${ext_name%%\[*}"
        ext_name="${ext_name#"${ext_name%%[![:space:]]*}"}"
        ext_name="${ext_name%"${ext_name##*[![:space:]]}"}"
        case "$ext_id" in com.apple.*) continue ;; esac
        _should_skip "$ext_id" && continue
        _should_skip "$ext_name" && continue
        printf 'sysext:%s|%s (system extension)|%s|sysext|%s,%s\n' \
            "$ext_id" "$ext_name" "$ext_id" "$team_id" "$ext_id"
    done < <(systemextensionsctl list 2>/dev/null)
}

_rm_agent() {
    local domain_label="$1" plist_path="$2" boot_error state status
    _ssv_guard "$plist_path" || return 1
    if [ "$DRY_RUN" = true ]; then
        printf '    [DRY] launchctl bootout %s\n' "$domain_label"
    elif ! boot_error=$(launchctl bootout "$domain_label" 2>&1); then
        state=$(launchctl print "$domain_label" 2>&1); status=$?
        if [ "$status" -eq 0 ] || [[ $state != *"Could not find service"* ]]; then
            uninstall_fail "Cannot unload $domain_label: $boot_error; $state"
            return 1
        fi
    fi
    _rm "$plist_path"
}

_ssv_guard() {
    local raw="$1" parent canon
    case "$raw" in /*) ;; *) uninstall_fail "Refusing non-absolute deletion: $raw"; return 1 ;; esac
    case "$raw" in
        */../*|*/./*|*/..|*/.|*$'\n'*|*$'\t'*) uninstall_fail "Refusing noncanonical deletion: $raw"; return 1 ;;
    esac
    while [ "$raw" != / ] && [ "${raw%/}" != "$raw" ]; do raw="${raw%/}"; done
    parent=$(cd -P "$(dirname "$raw")" 2>/dev/null && pwd) || {
        uninstall_fail "Cannot resolve deletion parent: $raw"; return 1;
    }
    canon="${parent%/}/$(basename "$raw")"
    case "$canon" in
        /Applications/*|/Library/*|/usr/local/*|/opt/*|"$REAL_HOME"/*) ;;
        *) uninstall_fail "Deletion outside installed-software roots: $raw"; return 1 ;;
    esac
    case "$canon" in
        /Library/Application\ Support|/Library/Preferences|/Library/LaunchAgents|/Library/LaunchDaemons|\
        /Library/PrivilegedHelperTools|/Library/Frameworks|/Library/Extensions|/Library/Caches|\
        /usr/local/bin|/usr/local/lib|/usr/local/share|/usr/local/include|/usr/local/etc|\
        /usr/local/sbin|/usr/local/opt|/usr/local/var|/opt/homebrew|"$REAL_HOME/Library")
            uninstall_fail "Refusing shared directory: $raw"; return 1 ;;
    esac
    return 0
}

_rm() {
    local path="$1"
    while [ "$path" != / ] && [ "${path%/}" != "$path" ]; do path="${path%/}"; done
    [ -e "$path" ] || [ -L "$path" ] || return 0
    _ssv_guard "$path" || return 1
    if [ "$DRY_RUN" = true ]; then printf '    [DRY] rm -rf %s\n' "$path"; return 0; fi
    if ! rm -rf -- "$path"; then uninstall_fail "Could not remove: $path"; return 1; fi
    if [ -e "$path" ] || [ -L "$path" ]; then uninstall_fail "Still present after removal: $path"; return 1; fi
    ok "Removed: $path"
}

_forget_receipt() {
    if ! pkgutil --forget "$1"; then uninstall_fail "Could not forget receipt: $1"; return 1; fi
    ok "Forgot receipt: $1"
}

_rm_pkg() {
    local pkg_id="$1" info volume location payload rel abs f d
    local -a files=() dirs=()
    info=$(pkgutil --pkg-info-plist "$pkg_id") || { uninstall_fail "Cannot read receipt: $pkg_id"; return 1; }
    volume=$(printf '%s\n' "$info" | plutil -extract volume raw -o - -) || {
        uninstall_fail "Cannot resolve receipt volume: $pkg_id"; return 1;
    }
    [ "$volume" = / ] || { uninstall_fail "Refusing non-root receipt volume: $volume"; return 1; }
    location=$(printf '%s\n' "$info" | plutil -extract install-location raw -o - - 2>/dev/null) || location=/
    case "$location" in
        *$'\n'*|*$'\t'*|*/../*|*/..|..|../*|*/./*|*/.) uninstall_fail "Invalid install location: $location"; return 1 ;;
    esac
    location="/${location#/}"
    location="${location%/}"
    payload=$(pkgutil --files "$pkg_id") || { uninstall_fail "Cannot list receipt payload: $pkg_id"; return 1; }
    # Validate the whole listing before removing anything. A directory record is
    # never recursively removed; receipt siblings may belong to other packages.
    while IFS= read -r rel; do
        while [[ $rel == ./* ]]; do rel="${rel#./}"; done
        case "$rel" in ""|.) continue ;; esac
        case "$rel" in
            /*|..|../*|*/..|*/../*|*/./*|*/.|*$'\t'*) uninstall_fail "Invalid receipt path: $rel"; return 1 ;;
        esac
        abs="$location/$rel"
        while [ "${abs%/}" != "$abs" ]; do abs="${abs%/}"; done
        if [ -d "$abs" ] && [ ! -L "$abs" ]; then
            dirs+=("$abs")
        elif [ -e "$abs" ] || [ -L "$abs" ]; then
            _ssv_guard "$abs" || return 1
            files+=("$abs")
        fi
    done <<< "$payload"
    local failed=false
    for f in ${files[@]+"${files[@]}"}; do
        _ssv_guard "$f" || { failed=true; continue; }
        if [ "$DRY_RUN" = true ]; then
            printf '    [DRY] unlink receipt leaf %s\n' "$f"
        elif ! rm -f -- "$f"; then
            uninstall_fail "Could not unlink receipt leaf: $f"; failed=true
        fi
    done
    # Reverse lexical order places every child ahead of its directory parent.
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        case "$d" in
            /|/Applications|/Library|/usr|/usr/local|/opt|/opt/homebrew|\
            /Library/Application\ Support|/Library/Preferences|/Library/LaunchAgents|/Library/LaunchDaemons|\
            /Library/PrivilegedHelperTools|/Library/Frameworks|/Library/Extensions|/Library/Caches|\
            /usr/local/bin|/usr/local/lib|/usr/local/share|/usr/local/include|/usr/local/etc|\
            /usr/local/sbin|/usr/local/opt|/usr/local/var|"$REAL_HOME"|"$REAL_HOME/Library") continue ;;
        esac
        _ssv_guard "$d" || { failed=true; continue; }
        if [ "$DRY_RUN" = true ]; then
            printf '    [DRY] prune empty receipt directory %s\n' "$d"
        else
            # A non-empty/shared directory must stay. Never follow a swapped symlink.
            [ ! -L "$d" ] && rmdir -- "$d" 2>/dev/null || true
        fi
    done < <(printf '%s\n' ${dirs[@]+"${dirs[@]}"} | sort -r)
    if [ "$failed" = true ]; then uninstall_fail "Incomplete payload removal; retaining receipt: $pkg_id"; return 1; fi
    if [ "$DRY_RUN" = true ]; then printf '    [DRY] pkgutil --forget %s\n' "$pkg_id"; else _forget_receipt "$pkg_id"; fi
}
