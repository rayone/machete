#!/bin/bash
# Exercise real CLI/stage routing using a private manifest and read-only tool stubs.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d -t machete-debloat-tests.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/project" "$TMP/home/Library"
cp "$ROOT/debloat.sh" "$TMP/project/debloat.sh"
cat > "$TMP/project/manifest.yaml" <<'MANIFEST'
fixture:
  description: Isolated fixture
  apps: []
  agents:
    - com.example.fixture
  daemons: []
  pluginkit: []
MANIFEST
export TEST_HOME="$TMP/home" TEST_MUTATIONS="$TMP/mutations"
cat > "$TMP/env.sh" <<'STUBS'
launchctl() {
    case "$1" in
        print-disabled) printf 'disabled services = {}\n' ;;
        print) echo 'Could not find service' >&2; return 113 ;;
        *) printf 'launchctl %s\n' "$*" >> "$TEST_MUTATIONS"; return 99 ;;
    esac
}
diskutil() {
    case "$1:${2:-}" in
        info:*) printf 'Device Identifier: disk9s4s1\n' ;;
        apfs:listSnapshots) printf '+-- 11111111-1111-4111-8111-111111111111\n    Name: com.apple.debloat.restore.fixture\n' ;;
        list:*) printf 'APFS Volume Preboot 1 GB disk9s2\n' ;;
        *) printf 'diskutil %s\n' "$*" >> "$TEST_MUTATIONS"; return 99 ;;
    esac
}
bless() { printf 'bless %s\n' "$*" >> "$TEST_MUTATIONS"; return 99; }
dscl() { printf 'NFSHomeDirectory: %s\n' "$TEST_HOME"; }
python3() { echo 'Synthetic dependency scanner failure' >&2; return 7; }
otool() { :; }; kextstat() { :; }; pluginkit() { :; }
STUBS
export BASH_ENV="$TMP/env.sh"
/bin/bash "$TMP/project/debloat.sh" --dry-run --agents-only --features fixture > "$TMP/dry.out" 2>&1 || { cat "$TMP/dry.out"; exit 1; }
[ ! -s "$TEST_MUTATIONS" ] || { cat "$TEST_MUTATIONS"; exit 1; }
/bin/bash "$TMP/project/debloat.sh" --verify --features fixture > "$TMP/verify.out" 2>&1; status=$?
[ "$status" -eq 1 ] || { cat "$TMP/verify.out"; exit 1; }
[ ! -s "$TEST_MUTATIONS" ] || { cat "$TEST_MUTATIONS"; exit 1; }
[ ! -e "$TMP/project/snapshot-metadata.tsv" ] || exit 1
/bin/bash "$TMP/project/debloat.sh" --dry-run --features does-not-exist >/dev/null 2>&1; status=$?
[ "$status" -eq 2 ] || exit 1
printf 'PASS dry-run mutation isolation, verify-before-snapshot, failed scan, invalid feature\n'
