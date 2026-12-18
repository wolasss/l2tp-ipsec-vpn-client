#!/bin/sh
# The repository's gate: static checks over what the image ships.
# POSIX sh only — the runner invokes it as `bash check.sh`, people as `./check.sh`.
# No docker build here: it needs a daemon and a remote package mirror, and a
# flaky gate blocks every change just as a missing one does.
set -eu

cd "$(dirname "$0")"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

# Script checks report every failure before exiting, so one run shows them all.
failed=0
flag() {
    echo "FAIL: $*" >&2
    failed=1
}

echo "== shell scripts: sh -n, shellcheck"
if command -v shellcheck >/dev/null 2>&1; then
    have_shellcheck=1
else
    have_shellcheck=0
    flag "shellcheck is not on PATH — install ShellCheck; the gate does not skip it"
fi
found=0
for script in ./*.sh ./tests/*.sh; do
    [ -f "$script" ] || continue
    found=1
    sh -n "$script" || flag "$script: syntax error"
    if [ "$have_shellcheck" -eq 1 ]; then
        # Severity is warning, not the default, only because startup.sh carries
        # five SC2086 notes that separate queued work fixes. Drop this flag once
        # that lands.
        shellcheck --shell=sh --severity=warning "$script" || flag "$script: shellcheck findings (see above)"
    fi
done
[ "$found" -eq 1 ] || flag "no *.sh files found"
[ "$failed" -eq 0 ] || exit 1

echo "== Dockerfile inputs"
[ -f Dockerfile ] || fail "Dockerfile missing"
copied=""
copy_count=0
while IFS= read -r line; do
    case "$line" in
        COPY*) ;;
        *) continue ;;
    esac
    # Only the two-field form `COPY <src> <dest>` is understood; anything else fails loudly.
    read -r keyword source destination extra <<EOF
$line
EOF
    if [ "$keyword" != COPY ] || [ -z "$destination" ] || [ -n "$extra" ]; then
        fail "Dockerfile: cannot parse COPY line: $line"
    fi
    case "$source" in
        -*|\[*) fail "Dockerfile: unsupported COPY form: $line" ;;
    esac
    [ -f "$source" ] || fail "Dockerfile: COPY source '$source' does not exist"
    copied="$copied $source "
    copy_count=$((copy_count + 1))
done < Dockerfile
[ "$copy_count" -gt 0 ] || fail "Dockerfile: no COPY lines found"
for required in startup.sh monitor-vpn.sh; do
    case "$copied" in
        *" $required "*) ;;
        *) fail "Dockerfile: $required is not copied into the image" ;;
    esac
done

echo "== template anchors"
# startup.sh rewrites these lines with sed; a missing anchor is a silent no-op.
# One row per templated line: <file>|<grep pattern>
while IFS='|' read -r file pattern; do
    [ -f "$file" ] || fail "$file: missing"
    grep -q -- "$pattern" "$file" || fail "$file: no line matching '$pattern' for startup.sh to rewrite"
done <<'ANCHORS'
ipsec.conf|right=
xl2tpd.conf|lns =[[:space:]]
options.l2tpd.client|^name[[:space:]]
options.l2tpd.client|^password[[:space:]]
ANCHORS

echo "== tests"
# Both suites use stub binaries and throwaway directories: no root, network or
# Docker. Each runs even when the other failed, so one run shows both.
sh ./test-startup.sh || flag "test-startup.sh failed (see above)"
sh ./tests/monitor-vpn.test.sh || flag "tests/monitor-vpn.test.sh failed (see above)"
[ "$failed" -eq 0 ] || exit 1

echo "check.sh: OK"
