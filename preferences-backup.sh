#!/bin/bash
# Typed, data-only user-preference snapshots. Not a system/non-defaults rollback.
backup_defaults() {
    local user="$1"; shift
    if [ "$EUID" -eq 0 ]; then
        sudo -H -u "$user" defaults "$@"
    else
        [ "$(id -un)" = "$user" ] || { echo 'Backup target is not the current user.' >&2; return 1; }
        defaults "$@"
    fi
}

backup_preferences() {
    local parent="$1" user="$2"; shift 2
    PREFERENCE_BACKUP_DIR=$(mktemp -d "$parent/preferences-backup.XXXXXX") || return 1
    if ! (
        umask 077
        local script="$PREFERENCE_BACKUP_DIR/restore.sh.tmp" domain file error n=0 seen="," name
        cat > "$script" <<'HEADER'
#!/bin/bash
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
BACKUP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HEADER
        printf 'TARGET_USER=%q\n' "$user" >> "$script"
        cat >> "$script" <<'RESTORE'
restore_defaults() {
    if [ "$EUID" -eq 0 ]; then
        sudo -H -u "$TARGET_USER" defaults "$@"
    else
        [ "$(id -un)" = "$TARGET_USER" ] || { echo 'Wrong restore user.' >&2; exit 1; }
        defaults "$@"
    fi
}
restore_present() { restore_defaults import "$1" - < "$BACKUP_DIR/$2"; }
restore_absent() {
    local output
    if output=$(restore_defaults read "$1" 2>&1); then
        restore_defaults delete "$1"
    else
        case "$output" in
            *'does not exist'*|*'Could not find domain'*) return 0 ;;
            *) printf '%s\n' "$output" >&2; return 1 ;;
        esac
    fi
}
# This restores entire selected user domains, including arrays/dictionaries.
# Changes made to those domains after the backup will be replaced.
RESTORE
        for domain in "$@"; do
            case "$seen" in *",$domain,"*) continue ;; esac
            seen="$seen$domain,"
            n=$((n + 1)); name="domain-$n.plist"; file="$PREFERENCE_BACKUP_DIR/$name"
            if error=$(backup_defaults "$user" export "$domain" - 2>&1 > "$file"); then
                plutil -lint "$file" >/dev/null || exit 1
                printf 'restore_present %q %q\n' "$domain" "$name" >> "$script"
            else
                case "$error" in
                    *'does not exist'*|*'Could not find domain'*)
                        rm -f "$file"
                        printf 'restore_absent %q\n' "$domain" >> "$script" ;;
                    *) printf 'Cannot export %s: %s\n' "$domain" "$error" >&2; exit 1 ;;
                esac
            fi
        done
        mv "$script" "$PREFERENCE_BACKUP_DIR/restore.sh" || exit 1
        chmod 700 "$PREFERENCE_BACKUP_DIR/restore.sh" || exit 1
    ); then
        rm -rf -- "$PREFERENCE_BACKUP_DIR"
        PREFERENCE_BACKUP_DIR=""
        return 1
    fi
}
