#!/bin/sh
# Checks the line monitor-vpn.sh prints on stderr before it runs pkill xl2tpd:
# one line, written before the kill, naming the cause and no VPN_* value.
# Same harness as tests/monitor-vpn.test.sh: stub ifconfig, pkill and sleep
# first on PATH; the sleep stub ends the monitor after its first pass.
# Run: sh tests/monitor-vpn-stop-reason.test.sh   (exits non-zero on any failure)
set -u

script=${MONITOR_SCRIPT:-$(dirname "$0")/../monitor-vpn.sh}
[ -f "$script" ] || { echo "monitor script not found: $script" >&2; exit 1; }

work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
trap 'rm -rf "$work"; exit 1' INT TERM
mkdir "$work/bin"

cat > "$work/bin/ifconfig" <<STUB
#!/bin/sh
echo called >> "$work/ifconfig.calls"
echo sentinel-ifconfig-stderr-5e8d >&2
[ -f "$work/listing" ] && cat "$work/listing"
exit "\$(cat "$work/ifconfig.status" 2>/dev/null || echo 0)"
STUB
# Besides recording its arguments, the pkill stub keeps what the monitor had
# written to stderr when it was called: the kill ends the container, so the
# line must already be in the log.
cat > "$work/bin/pkill" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >> "$work/pkill.calls"
cat "$work/stderr" > "$work/stderr.at-pkill" 2>/dev/null
STUB
cat > "$work/bin/sleep" <<STUB
#!/bin/sh
echo called >> "$work/sleep.calls"
kill "\$PPID"
STUB
chmod +x "$work/bin/ifconfig" "$work/bin/pkill" "$work/bin/sleep"
PATH="$work/bin:$PATH"
export PATH

reset_records() {
    rm -f "$work/ifconfig.calls" "$work/pkill.calls" "$work/sleep.calls" \
        "$work/listing" "$work/ifconfig.status" "$work/stderr" "$work/status" \
        "$work/stdout" "$work/stderr.at-pkill"
}

# Preflight: the sh in use must run the stubs, not built-in applets, before
# anything could reach a real pkill.
reset_records
{ survived=$(sh -c 'ifconfig >/dev/null; pkill probe; sleep 0; echo survived'); } 2>/dev/null
if [ ! -f "$work/ifconfig.calls" ] || [ "$(cat "$work/pkill.calls" 2>/dev/null)" != "probe" ] \
    || [ ! -f "$work/sleep.calls" ] || [ -n "$survived" ]; then
    echo "preflight: sh does not run the PATH stubs for ifconfig/pkill/sleep; refusing to run" >&2
    exit 1
fi

VPN_PSK="sentinel-psk-3f9a"
VPN_PASSWORD="sentinel-password-7c21"
VPN_USERNAME="sentinel-username-b40e"
export VPN_PSK VPN_PASSWORD VPN_USERNAME

failures=0
fail() {
    echo "FAIL: $current_case: $*"
    failures=$((failures + 1))
}

# run_monitor <case name> <gateway>
# The redirects are made inside the child that execs the monitor, so the
# "Terminated" a shell may print when the sleep stub kills it lands on this
# suite's stderr, not in the captured file.
run_monitor() {
    current_case=$1
    VPN_LOCAL_GATEWAY=$2 sh -c 'exec sh "$1" start > "$2" 2> "$3"' sh \
        "$script" "$work/stdout" "$work/stderr"
    echo "$?" > "$work/status"
}

listing() {
    printf '%s\n' "$@" > "$work/listing"
}

expect_no_pkill() {
    [ -f "$work/pkill.calls" ] && fail "pkill called: $(cat "$work/pkill.calls")"
    return 0
}

expect_pkill_xl2tpd() {
    [ "$(cat "$work/pkill.calls" 2>/dev/null)" = xl2tpd ] \
        || fail "expected exactly 'pkill xl2tpd', got '$(cat "$work/pkill.calls" 2>/dev/null)'"
}

# One stderr line, in the log before the kill, naming the variable and what
# stops.
expect_one_line() {
    lines=$(wc -l < "$work/stderr")
    [ "$lines" -eq 1 ] || fail "expected one stderr line, got $lines: $(cat "$work/stderr")"
    grep -q '^monitor-vpn\.sh: ' "$work/stderr" || fail "line lacks the monitor-vpn.sh: prefix"
    grep -q 'VPN_LOCAL_GATEWAY' "$work/stderr" || fail "line does not name VPN_LOCAL_GATEWAY"
    grep -q 'xl2tpd' "$work/stderr" || fail "line does not name xl2tpd"
    grep -q 'container' "$work/stderr" || fail "line does not mention the container"
    at_pkill=$(wc -l < "$work/stderr.at-pkill" 2>/dev/null || echo 0)
    if [ "$at_pkill" -ne 1 ] || ! grep -q '^monitor-vpn\.sh: ' "$work/stderr.at-pkill"; then
        fail "the line was not on stderr before pkill ran"
    fi
}

# No secret, no ifconfig stderr, no address; nothing on stdout.
expect_no_leak() {
    for needle in "$VPN_PSK" "$VPN_PASSWORD" "$VPN_USERNAME" \
        sentinel-ifconfig-stderr-5e8d 192.168.42.1; do
        grep -qF -- "$needle" "$work/stderr" "$work/stdout" && fail "output carries '$needle'"
    done
    [ -s "$work/stdout" ] && fail "stdout not empty: $(cat "$work/stdout")"
    return 0
}

# 1. The address is on no interface.
reset_records
listing "ppp0      Link encap:Point-to-Point Protocol" "          inet addr:192.168.42.10  P-t-P:192.168.42.254"
run_monitor "address on no interface" 192.168.42.1
expect_pkill_xl2tpd
expect_one_line
grep -q 'no interface' "$work/stderr" || fail "line does not say the address is on no interface"
grep -q 'ifconfig failed' "$work/stderr" && fail "line says ifconfig failed"
expect_no_leak

# 2. ifconfig exits 1, with no listing and with one that carries the address.
for with_listing in no yes; do
    reset_records
    echo 1 > "$work/ifconfig.status"
    [ "$with_listing" = yes ] && listing "ppp0      Link encap:Point-to-Point Protocol" "          inet addr:192.168.42.1  P-t-P:192.168.42.254"
    run_monitor "ifconfig fails, listing: $with_listing" 192.168.42.1
    expect_pkill_xl2tpd
    expect_one_line
    grep -q 'ifconfig failed' "$work/stderr" || fail "line does not say ifconfig failed"
    grep -q 'no interface' "$work/stderr" && fail "line says the address is on no interface"
    expect_no_leak
done

# 3. The tunnel is up: no kill, nothing printed.
reset_records
listing "ppp0      Link encap:Point-to-Point Protocol" "          inet addr:192.168.42.1  P-t-P:192.168.42.254"
run_monitor "tunnel up" 192.168.42.1
[ -f "$work/ifconfig.calls" ] || fail "ifconfig not called"
expect_no_pkill
[ -s "$work/stderr" ] && fail "stderr not empty: $(cat "$work/stderr")"
expect_no_leak

# 4. The sentinel checks (VPN_PSK, VPN_USERNAME, VPN_PASSWORD and the stub
# ifconfig's own stderr) are expect_no_leak, run in cases 1-3 above.

if [ "$failures" -gt 0 ]; then
    echo "$failures failure(s)"
    exit 1
fi
echo OK
