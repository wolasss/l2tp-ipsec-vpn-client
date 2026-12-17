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

echo "== syntax: sh -n"
found=0
for script in ./*.sh; do
    [ -f "$script" ] || continue
    found=1
    sh -n "$script" || fail "$script: syntax error"
done
[ "$found" -eq 1 ] || fail "no *.sh files found"

echo "== shellcheck"
if command -v shellcheck >/dev/null 2>&1; then
    # Threshold is warning: the existing scripts carry note-level findings
    # (unquoted variables) that are tracked separately.
    shellcheck -S warning ./*.sh || fail "shellcheck reported warnings (see above)"
else
    echo "SKIP: shellcheck not installed"
fi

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

echo "check.sh: OK"
