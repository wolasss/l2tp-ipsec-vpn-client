#!/bin/sh
# Drives startup.sh as a restarted container would see it: pluto's lock file
# from the previous run may still be there. Stub ipsec and sleep go first on
# PATH; the ipsec stub records whether the lock file exists when it is called
# as `ipsec pluto`, and its `status` prints only what a case put in
# status.out (nothing by default). No case lists both SAs, so startup.sh
# always stops at its SA check before it could reach xl2tpd.
# Run: sh tests/startup-restart.test.sh   (exits non-zero on any failure)
set -u

script=${STARTUP_SCRIPT:-$(dirname "$0")/../startup.sh}
[ -f "$script" ] || { echo "startup script not found: $script" >&2; exit 1; }
repo=$(dirname "$0")/..
test_shell=${TEST_SHELL:-sh}

work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
trap 'rm -rf "$work"; exit 1' INT TERM
mkdir "$work/bin"

cat > "$work/bin/ipsec" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >> "$work/ipsec.calls"
if [ "\$1" = pluto ]; then
    if [ -e "$work/run/pluto.pid" ]; then echo present; else echo absent; fi > "$work/lock.seen"
fi
if [ "\$1" = status ] && [ -f "$work/status.out" ]; then
    cat "$work/status.out"
fi
exit 0
STUB
cat > "$work/bin/sleep" <<STUB
#!/bin/sh
echo called >> "$work/sleep.calls"
STUB
chmod +x "$work/bin/ipsec" "$work/bin/sleep"
PATH="$work/bin:$PATH"
export PATH

reset_records() {
    rm -rf "${work:?}/ipsec.calls" "${work:?}/sleep.calls" "${work:?}/lock.seen" \
        "${work:?}/run" "${work:?}/etc" "${work:?}/tmp" "${work:?}/stdout" "${work:?}/stderr" \
        "${work:?}/status.out"
}

# Preflight: the shell in use must run the stubs, not built-ins or real
# binaries, before anything could reach a real ipsec.
reset_records
$test_shell -c 'ipsec probe; sleep 0' >/dev/null 2>&1
if [ "$(cat "$work/ipsec.calls" 2>/dev/null)" != "probe" ] || [ ! -f "$work/sleep.calls" ]; then
    echo "preflight: $test_shell does not run the PATH stubs for ipsec/sleep; refusing to run" >&2
    exit 1
fi

VPN_SERVER_IPV4=1.2.3.4
VPN_PSK="sentinel-psk-5e2d"
VPN_USERNAME="sentinel-username-a71c"
VPN_PASSWORD="sentinel-password-0b98"
IPSEC_CONF="$work/etc/ipsec.conf"
IPSEC_SECRETS="$work/etc/ipsec.secrets"
XL2TPD_CONF="$work/etc/xl2tpd.conf"
PPP_OPTIONS="$work/etc/options.l2tpd.client"
TMPDIR="$work/tmp"
PLUTO_LOCK_FILE="$work/run/pluto.pid"
export VPN_SERVER_IPV4 VPN_PSK VPN_USERNAME VPN_PASSWORD IPSEC_CONF IPSEC_SECRETS \
    XL2TPD_CONF PPP_OPTIONS TMPDIR PLUTO_LOCK_FILE
unset VPN_CMD_ON_CONNECTED VPN_LOCAL_GATEWAY

failures=0
fail() {
    echo "FAIL: $current_case: $*"
    failures=$((failures + 1))
}

# run_startup <case name> [args]
run_startup() {
    current_case=$1
    shift
    mkdir -p "$work/etc" "$work/tmp"
    for file in ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client; do
        cp "$repo/$file" "$work/etc/$file" || { echo "cannot copy $repo/$file" >&2; exit 1; }
    done
    $test_shell "$script" "$@" > "$work/stdout" 2> "$work/stderr"
    status=$?
}

# A non-template run: pluto started with no lock file, then the tunnel
# brought up, then the SA check fails on the stub's empty status.
expect_reached_pluto() {
    [ "$(cat "$work/lock.seen" 2>/dev/null)" = absent ] \
        || fail "lock file seen by 'ipsec pluto': '$(cat "$work/lock.seen" 2>/dev/null)', want 'absent'"
    [ -e "$work/run/pluto.pid" ] && fail "lock file still present afterwards"
    calls=$(grep -E '^(pluto|auto) ' "$work/ipsec.calls" 2>/dev/null | tr '\n' '|')
    [ "$calls" = "pluto --stderrlog --config /etc/ipsec.conf|auto --up L2TP-PSK|" ] \
        || fail "ipsec calls: '$calls'"
    [ "$status" = 1 ] || fail "exit status $status, want 1"
    [ "$(cat "$work/stderr")" = "startup.sh: the IPsec connection could not be established" ] \
        || fail "stderr is not the one SA-check line: $(cat "$work/stderr")"
    grep -q "could not be established" "$work/stdout" \
        && fail "SA-check message on stdout: $(cat "$work/stdout")"
}

# 1. lock file left by a previous run
reset_records
mkdir -p "$work/run"
: > "$work/run/pluto.pid"
run_startup "lock file left by a previous run"
expect_reached_pluto

# 2. first start, no lock file
reset_records
mkdir -p "$work/run"
run_startup "first start, no lock file"
expect_reached_pluto

# 3. run directory missing
reset_records
run_startup "run directory missing"
expect_reached_pluto

# 4. --template-only leaves an existing lock file alone
reset_records
mkdir -p "$work/run"
: > "$work/run/pluto.pid"
run_startup "--template-only" --template-only
[ -e "$work/run/pluto.pid" ] || fail "lock file removed"
[ -f "$work/ipsec.calls" ] && fail "ipsec called: $(cat "$work/ipsec.calls")"
[ "$status" = 0 ] || fail "exit status $status, want 0"

# 5. a half-established tunnel is a failed start: both SAs must be listed
reset_records
printf '%s\n' '#1: "L2TP-PSK" STATE_MAIN_I4: ISAKMP SA established' > "$work/status.out"
run_startup "ISAKMP SA only"
expect_reached_pluto

reset_records
printf '%s\n' '#2: "L2TP-PSK" STATE_QUICK_I2: IPsec SA established' > "$work/status.out"
run_startup "IPsec SA only"
expect_reached_pluto

# 6. a rejected value stops a full start before the VPN: ipsec never runs,
# nothing sleeps, the config files and the old lock file stay as they were
reset_records
mkdir -p "$work/run"
: > "$work/run/pluto.pid"
VPN_PSK=""
run_startup "rejected value on a full start"
VPN_PSK="sentinel-psk-5e2d"
[ "$status" = 1 ] || fail "exit status $status, want 1"
[ -f "$work/ipsec.calls" ] && fail "ipsec called: $(cat "$work/ipsec.calls")"
[ -f "$work/sleep.calls" ] && fail "sleep called"
[ -e "$work/run/pluto.pid" ] || fail "lock file removed"
for file in ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client; do
    cmp -s "$repo/$file" "$work/etc/$file" || fail "$file changed"
done
[ "$(cat "$work/stderr")" = "startup.sh: VPN_PSK: must be set and non-empty" ] \
    || fail "unexpected stderr: $(cat "$work/stderr")"
[ -s "$work/stdout" ] && fail "stdout not empty: $(cat "$work/stdout")"
grep -Fq -e sentinel-username-a71c -e sentinel-password-0b98 "$work/stdout" "$work/stderr" \
    && fail "output contains a credential"

if [ "$failures" -ne 0 ]; then
    echo "$failures failure(s)"
    exit 1
fi
echo OK
