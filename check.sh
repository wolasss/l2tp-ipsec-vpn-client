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
        shellcheck --shell=sh "$script" || flag "$script: shellcheck findings (see above)"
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
# The image runs these: CMD starts startup.sh, which starts monitor-vpn.sh,
# and HEALTHCHECK runs healthcheck.sh. A missing one only shows up at runtime.
for required in startup.sh monitor-vpn.sh healthcheck.sh; do
    case "$copied" in
        *" $required "*) ;;
        *) fail "Dockerfile: $required is not copied into the image" ;;
    esac
done

echo "== template anchors"
# startup.sh fails at container start when a template has no line to rewrite.
# One row per templated line: <file>|<ERE>. Each ERE matches what the pattern
# startup.sh passes to replace_line matches ("[ ]" stands for a trailing space
# an editor would strip); change both together.
while IFS='|' read -r file pattern; do
    [ -f "$file" ] || fail "$file: missing"
    grep -Eq -- "$pattern" "$file" || fail "$file: no line matching '$pattern' for startup.sh to rewrite"
done <<'ANCHORS'
ipsec.conf|^[[:space:]]*right=
xl2tpd.conf|^lns =[ ]
options.l2tpd.client|^name[[:space:]]
options.l2tpd.client|^password[[:space:]]
ANCHORS

echo "== copied helpers"
# healthcheck.sh carries its own copy of monitor-vpn.sh's valid_ipv4, because
# sourcing monitor-vpn.sh would run its kill loop. The two must accept the same
# values, so the copies must stay identical, from `valid_ipv4() {` to `}`.
extract_function() {
    sed -n "/^$1() {\$/,/^}\$/p" "$2"
}
monitor_copy=$(extract_function valid_ipv4 monitor-vpn.sh)
health_copy=$(extract_function valid_ipv4 healthcheck.sh)
[ -n "$monitor_copy" ] || fail "monitor-vpn.sh: no valid_ipv4() function found"
[ -n "$health_copy" ] || fail "healthcheck.sh: no valid_ipv4() function found"
[ "$monitor_copy" = "$health_copy" ] \
    || fail "valid_ipv4() differs between monitor-vpn.sh and healthcheck.sh; change both together"

echo "== tests"
# Every suite uses throwaway directories, and stub binaries where it needs them:
# no root, network or Docker. Each runs even when another failed, so one run shows them all.
# tests/*.test.sh is globbed so a new suite runs from its first commit instead
# of waiting on a hand-kept list (tests/startup-restart.test.sh once did).
found=0
for suite in ./test-startup.sh ./tests/*.test.sh; do
    [ -f "$suite" ] || continue
    found=1
    sh "$suite" || flag "$suite failed (see above)"
done
[ "$found" -eq 1 ] || flag "no test suites found"
# The image runs startup.sh under Alpine's busybox ash with busybox sed/grep/awk,
# so its templating is checked with that shell family too. Only test-startup.sh:
# busybox ash prefers its own applets over the PATH stubs tests/*.test.sh rely
# on. The host's busybox is not Alpine 3.11's, so this narrows the gap only.
if command -v busybox >/dev/null 2>&1; then
    TEST_SHELL="busybox ash" sh ./test-startup.sh \
        || flag "./test-startup.sh failed under busybox ash (see above)"
else
    echo "NOTE: busybox is not on PATH - test-startup.sh was not run under busybox ash (the image's shell)"
fi
[ "$failed" -eq 0 ] || exit 1

echo "check.sh: OK"
