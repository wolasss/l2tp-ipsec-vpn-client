#!/bin/sh
# Drives check.sh over a throwaway copy of the files the image ships, one
# broken input per case, and checks that the gate fails with the line that
# names what broke. The copy's test suites are stubs, so the gate never
# runs this suite again, and a stub shellcheck first on PATH keeps each run
# fast; whether ShellCheck itself passes is the real gate's job.
# Run: sh tests/check.test.sh   (exits non-zero on any failure)
set -u

repo=$(dirname "$0")/..
[ -f "$repo/check.sh" ] || { echo "check.sh not found under $repo" >&2; exit 1; }

work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
trap 'rm -rf "$work"; exit 1' INT TERM
mkdir "$work/bin"

# Records each file it is asked about; fails when shellcheck.fail exists.
cat > "$work/bin/shellcheck" <<STUB
#!/bin/sh
for argument in "\$@"; do last=\$argument; done
printf '%s\n' "\$last" >> "$work/shellcheck.calls"
[ ! -f "$work/shellcheck.fail" ]
STUB
chmod +x "$work/bin/shellcheck"
PATH="$work/bin:$PATH"
export PATH

shipped="check.sh Dockerfile startup.sh monitor-vpn.sh healthcheck.sh ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client"

# A fresh copy of the shipped files plus one stub suite that records its run,
# and a stub test-startup.sh, which check.sh also runs under busybox ash.
reset_fixture() {
    rm -rf "${work:?}/repo" "${work:?}/shellcheck.calls" "${work:?}/shellcheck.fail" \
        "${work:?}/suite.calls" "${work:?}/stdout" "${work:?}/stderr"
    mkdir -p "$work/repo/tests"
    for file in $shipped; do
        cp "$repo/$file" "$work/repo/$file" || exit 1
    done
    printf '#!/bin/sh\necho pass >> "%s"\nexit 0\n' "$work/suite.calls" > "$work/repo/tests/pass.test.sh"
    printf '#!/bin/sh\nexit 0\n' > "$work/repo/test-startup.sh"
}

# edit <file> <sed program>: rewrite one fixture file in place.
edit() {
    sed "$2" "$work/repo/$1" > "$work/edited" && cat "$work/edited" > "$work/repo/$1"
}

failures=0
fail() {
    echo "FAIL: $current_case: $*"
    failures=$((failures + 1))
}

run_check() {
    current_case=$1
    sh "$work/repo/check.sh" > "$work/stdout" 2> "$work/stderr"
    status=$?
}

# expect_failed <stderr line>: non-zero exit, the line on stderr, no OK.
expect_failed() {
    [ "$status" -ne 0 ] || fail "exit status 0, want non-zero"
    grep -Fqx -- "$1" "$work/stderr" || fail "stderr lacks '$1'; got: $(cat "$work/stderr")"
    grep -Fq 'check.sh: OK' "$work/stdout" && fail "printed check.sh: OK"
}

# 1. an untouched copy passes and runs every stage
reset_fixture
run_check "untouched copy"
[ "$status" -eq 0 ] || fail "exit status $status, want 0; stderr: $(cat "$work/stderr")"
grep -Fqx 'check.sh: OK' "$work/stdout" || fail "no check.sh: OK line"
grep -Fqx './startup.sh' "$work/shellcheck.calls" || fail "shellcheck not run on startup.sh"
grep -Fqx './tests/pass.test.sh' "$work/shellcheck.calls" || fail "shellcheck not run on tests/*.sh"
[ "$(cat "$work/suite.calls" 2>/dev/null)" = pass ] || fail "stub suite not run once"

# 2. each script the image runs must be copied into it
for required in startup.sh monitor-vpn.sh healthcheck.sh; do
    reset_fixture
    edit Dockerfile "/^COPY $required /d"
    run_check "Dockerfile without $required"
    expect_failed "FAIL: Dockerfile: $required is not copied into the image"
done

# 3. a COPY source that is not in the repository
reset_fixture
rm "$work/repo/ipsec.secrets"
run_check "missing COPY source"
expect_failed "FAIL: Dockerfile: COPY source 'ipsec.secrets' does not exist"

# 4. COPY forms the parser does not understand fail instead of being skipped
for line in 'COPY startup.sh' 'COPY --chown=root:root startup.sh /'; do
    reset_fixture
    printf '%s\n' "$line" >> "$work/repo/Dockerfile"
    run_check "COPY line '$line'"
    expect_failed "FAIL: Dockerfile: cannot parse COPY line: $line"
done
for line in 'COPY --from=builder /' 'COPY ["startup.sh", "/"]'; do
    reset_fixture
    printf '%s\n' "$line" >> "$work/repo/Dockerfile"
    run_check "COPY line '$line'"
    expect_failed "FAIL: Dockerfile: unsupported COPY form: $line"
done

# 5. a Dockerfile with no COPY at all
reset_fixture
edit Dockerfile '/^COPY/d'
run_check "no COPY lines"
expect_failed "FAIL: Dockerfile: no COPY lines found"

# 6. every line startup.sh templates must still be in its template
reset_fixture
edit ipsec.conf '/right=/d'
run_check "ipsec.conf without right="
expect_failed "FAIL: ipsec.conf: no line matching '^[[:space:]]*right=' for startup.sh to rewrite"

reset_fixture
edit xl2tpd.conf 's/^lns = .*/lns =/'
run_check "xl2tpd.conf lns without its trailing space"
expect_failed "FAIL: xl2tpd.conf: no line matching '^lns =[ ]' for startup.sh to rewrite"

for key in name password; do
    reset_fixture
    edit options.l2tpd.client "/^$key /d"
    run_check "options.l2tpd.client without $key"
    expect_failed "FAIL: options.l2tpd.client: no line matching '^${key}[[:space:]]' for startup.sh to rewrite"
done

# 7. script checks: a syntax error, and ShellCheck findings
reset_fixture
printf '#!/bin/sh\nif true; then\n' > "$work/repo/tests/broken.sh"
run_check "syntax error"
expect_failed "FAIL: ./tests/broken.sh: syntax error"

reset_fixture
: > "$work/shellcheck.fail"
run_check "shellcheck findings"
expect_failed "FAIL: ./startup.sh: shellcheck findings (see above)"
[ -f "$work/suite.calls" ] && fail "suites ran after a script check failed"

# 8. a failing suite fails the gate, and the other suites still run
reset_fixture
printf '#!/bin/sh\nexit 1\n' > "$work/repo/tests/a-fails.test.sh"
run_check "failing suite"
expect_failed "FAIL: ./tests/a-fails.test.sh failed (see above)"
[ "$(cat "$work/suite.calls" 2>/dev/null)" = pass ] || fail "suite after the failing one did not run"

if [ "$failures" -ne 0 ]; then
    echo "$failures failure(s)"
    exit 1
fi
echo OK
