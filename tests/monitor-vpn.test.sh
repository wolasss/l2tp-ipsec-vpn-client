#!/bin/sh
# Drives monitor-vpn.sh through a set number of passes with stub ifconfig, pkill
# and sleep first on PATH. The pkill stub only records its arguments and exits
# with the status in pkill.status (default 0); the sleep stub records its
# arguments and ends the monitor on call number sleep.limit (default 1), so a
# case runs that many passes.
# Run: sh tests/monitor-vpn.test.sh   (exits non-zero on any failure)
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
[ -f "$work/listing" ] && cat "$work/listing"
exit "\$(cat "$work/ifconfig.status" 2>/dev/null || echo 0)"
STUB
cat > "$work/bin/pkill" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >> "$work/pkill.calls"
exit "\$(cat "$work/pkill.status" 2>/dev/null || echo 0)"
STUB
cat > "$work/bin/sleep" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >> "$work/sleep.calls"
[ "\$(wc -l < "$work/sleep.calls")" -ge "\$(cat "$work/sleep.limit" 2>/dev/null || echo 1)" ] \\
    && kill "\$PPID"
exit 0
STUB
chmod +x "$work/bin/ifconfig" "$work/bin/pkill" "$work/bin/sleep"
PATH="$work/bin:$PATH"
export PATH

reset_records() {
    rm -f "$work/ifconfig.calls" "$work/pkill.calls" "$work/sleep.calls" \
        "$work/listing" "$work/ifconfig.status" "$work/stderr" "$work/status" \
        "$work/pkill.status" "$work/sleep.limit"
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

# run_monitor <case name> unset | set <value>
run_monitor() {
    current_case=$1
    if [ "$2" = unset ]; then
        (unset VPN_LOCAL_GATEWAY; sh "$script" start 2> "$work/stderr")
    else
        VPN_LOCAL_GATEWAY=$3 sh "$script" start 2> "$work/stderr"
    fi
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

# Gateway is up: pkill not called.
up() {
    reset_records
    listing "$@"
    run_monitor "up: $1" set 192.168.42.1
    [ -f "$work/ifconfig.calls" ] || fail "ifconfig not called"
    expect_no_pkill
}

# Gateway is down: pkill xl2tpd.
down() {
    name=$1
    shift
    reset_records
    [ "$#" -gt 0 ] && listing "$@"
    run_monitor "down: $name" set 192.168.42.1
    expect_pkill_xl2tpd
}

# Unset or blank: silent exit 0, nothing called.
silent() {
    reset_records
    if [ "$1" = unset ]; then
        run_monitor "silent: unset" unset
    else
        run_monitor "silent: '$2'" set "$2"
    fi
    [ "$(cat "$work/status")" = 0 ] || fail "exit status $(cat "$work/status"), want 0"
    [ -s "$work/stderr" ] && fail "stderr not empty: $(cat "$work/stderr")"
    [ -f "$work/ifconfig.calls" ] && fail "ifconfig called"
    expect_no_pkill
}

# Malformed value: one stderr line naming the variable, exit 2,
# nothing called, no other variable printed.
malformed() {
    reset_records
    run_monitor "malformed: $1" set "$2"
    [ "$(cat "$work/status")" = 2 ] || fail "exit status $(cat "$work/status"), want 2"
    grep -q VPN_LOCAL_GATEWAY "$work/stderr" || fail "stderr does not name VPN_LOCAL_GATEWAY: $(cat "$work/stderr")"
    [ "$(wc -l < "$work/stderr" | tr -d ' ')" = 1 ] || fail "stderr is not one line: $(cat "$work/stderr")"
    for sentinel in "$VPN_PSK" "$VPN_PASSWORD" "$VPN_USERNAME"; do
        grep -qF "$sentinel" "$work/stderr" && fail "stderr leaks $sentinel"
    done
    [ -f "$work/ifconfig.calls" ] && fail "ifconfig called"
    expect_no_pkill
}

# 1. exact gateway address present
up "          inet addr:192.168.42.1  P-t-P:10.0.0.1  Mask:255.255.255.255"
up "          inet addr:10.0.0.1  P-t-P:192.168.42.1  Mask:255.255.255.255"
up "          inet addr:192.168.42.10  P-t-P:192.168.42.1  Mask:255.255.255.255"
up "ppp0      Link encap:Point-to-Point Protocol" \
   "          inet addr:192.168.42.1  P-t-P:10.0.0.1  Mask:255.255.255.255" \
   "          UP POINTOPOINT RUNNING NOARP MULTICAST  MTU:1400  Metric:1"

# 1b. net-tools layout: "inet A  netmask M  destination D", header "ppp0: flags=..."
up "ppp0: flags=4305<UP,POINTOPOINT,RUNNING,NOARP,MULTICAST>  mtu 1400" \
   "        inet 192.168.42.1  netmask 255.255.255.255  destination 10.0.0.1"
up "ppp0: flags=4305<UP,POINTOPOINT,RUNNING,NOARP,MULTICAST>  mtu 1400" \
   "        inet 10.0.0.1  netmask 255.255.255.255  destination 192.168.42.1"
down "net-tools 192.168.42.10" "eth0: flags=4163<UP,BROADCAST,RUNNING,MULTICAST>  mtu 1500" \
   "        inet 192.168.42.10  netmask 255.255.255.0  broadcast 192.168.42.255"

# 2. longer address only
down "192.168.42.10" "          inet addr:192.168.42.10  Bcast:192.168.42.255  Mask:255.255.255.0"

# 3. longer address, and a dot matched as any character
down "192.168.42.100" "          inet addr:192.168.42.100  Bcast:192.168.42.255  Mask:255.255.255.0"
down "192.168.4251" "          inet addr:192.168.4251"

# 4. empty listing, failing ifconfig
down "empty listing"
reset_records; echo 1 > "$work/ifconfig.status"
run_monitor "down: ifconfig exits 1, no output" set 192.168.42.1
expect_pkill_xl2tpd
reset_records; echo 1 > "$work/ifconfig.status"
listing "          inet addr:192.168.42.1  P-t-P:10.0.0.1  Mask:255.255.255.255"
run_monitor "down: ifconfig exits 1 with the address" set 192.168.42.1
expect_pkill_xl2tpd

# 5. address only inside interface names
down "vpn192.168.42.1" "vpn192.168.42.1 Link encap:Ethernet  HWaddr 02:42:AC:11:00:02" \
    "          inet addr:10.0.0.5  Bcast:10.0.0.255  Mask:255.255.255.0"
down "eth0.192.168.42.1" "eth0.192.168.42.1 Link encap:Ethernet  HWaddr 02:42:AC:11:00:02" \
    "          inet addr:10.0.0.5  Bcast:10.0.0.255  Mask:255.255.255.0"
down "interface named as the gateway" "192.168.42.1  Link encap:Ethernet  HWaddr 02:42:AC:11:00:02" \
    "          inet addr:10.0.0.5  Bcast:10.0.0.255  Mask:255.255.255.0"

# 6. unset, empty, blank
silent unset
silent set ''
silent set '   '
silent set "$(printf '\t')"

# 7. malformed values
malformed "with a space" '192.168.42.1 x'
malformed "interface name" ppp0
malformed "octet over 255" 999.1.1.1
malformed "three octets" 1.2.3
malformed "five octets" 1.2.3.4.5
malformed "leading zero" 01.2.3.4
malformed "octet of 256" 1.2.3.256
malformed "four-digit octet" 1.2.3.1000
malformed "leading dot" .1.2.3.4
malformed "trailing dot" 1.2.3.4.
malformed "empty octet" 1..2.3

# 7b. boundary octets that are valid: 0 and 255 are accepted and matched
reset_records
listing "          inet addr:10.0.255.0  P-t-P:10.0.0.1  Mask:255.255.255.255"
run_monitor "up: octets 0 and 255" set 10.0.255.0
[ "$(cat "$work/status")" != 2 ] || fail "rejected as malformed: $(cat "$work/stderr")"
[ -f "$work/ifconfig.calls" ] || fail "ifconfig not called"
expect_no_pkill

# 8. embedded newlines
newline_value=$(printf '192.168.42.1\nx')
malformed "embedded newline" "$newline_value"
two_line_value=$(printf '192.168.42.1\nsecond-line-text-91d2')
malformed "two lines" "$two_line_value"
grep -q second-line-text-91d2 "$work/stderr" && fail "stderr contains the second line"

# 9. the loop keeps watching: one ifconfig and one 45-second sleep per pass,
# and a pkill on every pass the gateway is missing, even when pkill finds no
# xl2tpd to kill
reset_records; echo 3 > "$work/sleep.limit"
listing "          inet addr:192.168.42.1  P-t-P:10.0.0.1  Mask:255.255.255.255"
run_monitor "loop: up for three passes" set 192.168.42.1
[ "$(wc -l < "$work/ifconfig.calls" | tr -d ' ')" = 3 ] || fail "ifconfig called $(wc -l < "$work/ifconfig.calls" | tr -d ' ') times, want 3"
[ "$(cat "$work/sleep.calls")" = "$(printf '45\n45\n45')" ] || fail "sleep calls '$(cat "$work/sleep.calls")', want 45 three times"
expect_no_pkill

reset_records; echo 3 > "$work/sleep.limit"; echo 1 > "$work/pkill.status"
run_monitor "loop: down for three passes, pkill finds nothing" set 192.168.42.1
[ "$(cat "$work/pkill.calls" 2>/dev/null)" = "$(printf 'xl2tpd\nxl2tpd\nxl2tpd')" ] \
    || fail "pkill calls '$(cat "$work/pkill.calls" 2>/dev/null)', want xl2tpd three times"
[ "$(wc -l < "$work/sleep.calls" | tr -d ' ')" = 3 ] || fail "sleep called $(wc -l < "$work/sleep.calls" | tr -d ' ') times, want 3"

# 10. what the one stderr line says: a printable value is quoted back so the
# operator sees the typo; a value with any control character is not echoed,
# so a carriage return or tab cannot rewrite or hide part of the line.
INVALID_MESSAGE="monitor-vpn.sh: VPN_LOCAL_GATEWAY is not a dotted IPv4 address (four octets, 0-255)"
malformed "printable value quoted back" 192.168.42.x
[ "$(cat "$work/stderr")" = "$INVALID_MESSAGE: '192.168.42.x'" ] \
    || fail "stderr '$(cat "$work/stderr")', want the value quoted back"
cr_value=$(printf '192.168.42.1\rspoofed-text-5e07')
tab_value=$(printf '192.168.42.1\tspoofed-text-5e07')
newline_value=$(printf '192.168.42.1\nspoofed-text-5e07')
for value in "$cr_value" "$tab_value" "$newline_value"; do
    malformed "control character not echoed" "$value"
    [ "$(cat "$work/stderr")" = "$INVALID_MESSAGE; the value contains control characters" ] \
        || fail "stderr '$(cat "$work/stderr")', want the control-character message"
done

# 11. an address with a space, tab or carriage return around it is refused,
# not trimmed: a stray space in an env file must not silently monitor anyway
tab_after=$(printf '192.168.42.1\t')
cr_after=$(printf '192.168.42.1\r')
malformed "leading space" ' 192.168.42.1'
malformed "trailing space" '192.168.42.1 '
malformed "trailing tab" "$tab_after"
malformed "trailing carriage return" "$cr_after"

# 12. glob, regex and option-like values are refused before ifconfig runs,
# so none of them can reach grep as a pattern or an option
for value in '*' '.*' '[0-9]*' '192.168.42.?' '192.168.42.*' '-e' '--help'; do
    malformed "pattern-like '$value'" "$value"
done

if [ "$failures" -ne 0 ]; then
    echo "$failures failure(s)"
    exit 1
fi
echo OK
