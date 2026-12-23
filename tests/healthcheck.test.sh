#!/bin/sh
# Drives healthcheck.sh with a stub ifconfig first on PATH. The stub prints
# $work/listing, writes $work/ifconfig.stderr to stderr, and exits with the
# status in $work/ifconfig.status.
# Run: sh tests/healthcheck.test.sh   (exits non-zero on any failure)
# Another shell for the healthcheck itself: HEALTHCHECK_SH='busybox ash'
set -u

script=${HEALTHCHECK_SCRIPT:-$(dirname "$0")/../healthcheck.sh}
[ -f "$script" ] || { echo "healthcheck script not found: $script" >&2; exit 1; }
shell_under_test=${HEALTHCHECK_SH:-sh}

work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
trap 'rm -rf "$work"; exit 1' INT TERM
mkdir "$work/bin" "$work/empty"

cat > "$work/bin/ifconfig" <<STUB
#!/bin/sh
echo called >> "$work/ifconfig.calls"
[ -f "$work/listing" ] && cat "$work/listing"
[ -f "$work/ifconfig.stderr" ] && cat "$work/ifconfig.stderr" >&2
exit "\$(cat "$work/ifconfig.status" 2>/dev/null || echo 0)"
STUB
chmod +x "$work/bin/ifconfig"
PATH="$work/bin:$PATH"
export PATH

reset_records() {
    rm -f "$work/ifconfig.calls" "$work/listing" "$work/ifconfig.status" \
        "$work/ifconfig.stderr" "$work/stdout" "$work/stderr" "$work/status"
}

# Preflight: the shell under test must run the stub, not a built-in applet.
reset_records
# shellcheck disable=SC2086 # the shell may be two words, e.g. 'busybox ash'
$shell_under_test -c 'ifconfig >/dev/null' 2>/dev/null
if [ ! -f "$work/ifconfig.calls" ]; then
    echo "preflight: '$shell_under_test' does not run the PATH stub for ifconfig; refusing to run" >&2
    exit 1
fi

VPN_PSK="sentinel-psk-3f9a"
VPN_PASSWORD="sentinel-password-7c21"
VPN_USERNAME="sentinel-username-b40e"
export VPN_PSK VPN_PASSWORD VPN_USERNAME

HEALTHY_GATEWAY="healthy: gateway address is on an interface"
UNHEALTHY_GATEWAY="unhealthy: gateway address is not on any interface"
INVALID_GATEWAY="unhealthy: gateway address is not a dotted IPv4 address"
HEALTHY_PPP="healthy: a ppp interface has an address"
UNHEALTHY_PPP="unhealthy: no ppp interface has an address"
UNHEALTHY_IFCONFIG="unhealthy: ifconfig failed"

failures=0
passes=0
fail() {
    echo "FAIL: $current_case: $*"
    failures=$((failures + 1))
}

# run_check <case name> unset | set <value>
run_check() {
    current_case=$1
    if [ "$2" = unset ]; then
        # shellcheck disable=SC2086
        (unset VPN_LOCAL_GATEWAY; $shell_under_test "$script" > "$work/stdout" 2> "$work/stderr")
    else
        # shellcheck disable=SC2086
        VPN_LOCAL_GATEWAY=$3 $shell_under_test "$script" > "$work/stdout" 2> "$work/stderr"
    fi
    echo "$?" > "$work/status"
}

listing() {
    printf '%s\n' "$@" > "$work/listing"
}

# expect <status> <message>: exact stdout, empty stderr, no sentinel leaked.
expect() {
    case_failures=$failures
    [ "$(cat "$work/status")" = "$1" ] || fail "exit status $(cat "$work/status"), want $1"
    [ "$(cat "$work/stdout")" = "$2" ] || fail "stdout '$(cat "$work/stdout")', want '$2'"
    [ "$(wc -l < "$work/stdout" | tr -d ' ')" = 1 ] || fail "stdout is not exactly one line"
    [ -s "$work/stderr" ] && fail "stderr not empty: $(cat "$work/stderr")"
    for sentinel in "$VPN_PSK" "$VPN_PASSWORD" "$VPN_USERNAME"; do
        grep -qF "$sentinel" "$work/stdout" "$work/stderr" && fail "output leaks $sentinel"
    done
    [ "$failures" -eq "$case_failures" ] && passes=$((passes + 1))
    return 0
}

# gateway <case> <value> <status> <message> <listing lines...>
gateway() {
    name=$1 value=$2 status=$3 message=$4
    shift 4
    reset_records
    [ "$#" -gt 0 ] && listing "$@"
    run_check "gateway: $name" set "$value"
    expect "$status" "$message"
}

# nogateway <case> unset | set <value> <status> <message> <listing lines...>
nogateway() {
    name=$1
    if [ "$2" = unset ]; then
        mode=unset value=""
        shift 2
    else
        mode=set value=$3
        shift 3
    fi
    status=$1 message=$2
    shift 2
    reset_records
    [ "$#" -gt 0 ] && listing "$@"
    run_check "no gateway: $name" "$mode" "$value"
    expect "$status" "$message"
}

PPP0_BUSYBOX_1="ppp0      Link encap:Point-to-Point Protocol"
PPP0_BUSYBOX_2="          inet addr:192.168.42.1  P-t-P:192.0.2.1  Mask:255.255.255.255"
PPP0_BUSYBOX_3="          UP POINTOPOINT RUNNING NOARP MULTICAST  MTU:1400  Metric:1"
PPP0_NETTOOLS_1="ppp0: flags=4305<UP,POINTOPOINT,RUNNING,NOARP,MULTICAST>  mtu 1400"
PPP0_NETTOOLS_2="        inet 192.168.42.1  netmask 255.255.255.255  destination 192.0.2.1"
ETH0_1="eth0      Link encap:Ethernet  HWaddr 02:42:AC:11:00:02"
ETH0_2="          inet addr:192.0.2.50  Bcast:192.0.2.255  Mask:255.255.255.0"
LO_1="lo        Link encap:Local Loopback"
LO_2="          inet addr:127.0.0.1  Mask:255.0.0.0"

# 1. gateway set and present
gateway "local address on ppp0" 192.168.42.1 0 "$HEALTHY_GATEWAY" \
    "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_2" "$PPP0_BUSYBOX_3"
gateway "P-t-P field" 192.0.2.1 0 "$HEALTHY_GATEWAY" \
    "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_2" "$PPP0_BUSYBOX_3"
gateway "net-tools local address" 192.168.42.1 0 "$HEALTHY_GATEWAY" \
    "$PPP0_NETTOOLS_1" "$PPP0_NETTOOLS_2"
gateway "net-tools destination field" 192.0.2.1 0 "$HEALTHY_GATEWAY" \
    "$PPP0_NETTOOLS_1" "$PPP0_NETTOOLS_2"
gateway "net-tools longer address" 192.168.42.1 1 "$UNHEALTHY_GATEWAY" \
    "eth0: flags=4163<UP,BROADCAST,RUNNING,MULTICAST>  mtu 1500" \
    "        inet 192.168.42.10  netmask 255.255.255.0  broadcast 192.168.42.255"

# 2. gateway only as a substring of a longer address
gateway "longer address after" 192.168.42.1 1 "$UNHEALTHY_GATEWAY" \
    "$ETH0_1" "          inet addr:192.168.42.10  Bcast:192.168.42.255  Mask:255.255.255.0"
gateway "longer address before" 192.168.42.1 1 "$UNHEALTHY_GATEWAY" \
    "$ETH0_1" "          inet addr:10.192.168.42.1  Mask:255.255.255.0"

# 3. gateway absent, or equal only to an interface name
gateway "absent" 192.168.42.1 1 "$UNHEALTHY_GATEWAY" "$ETH0_1" "$ETH0_2" "$LO_1" "$LO_2"
gateway "empty listing" 192.168.42.1 1 "$UNHEALTHY_GATEWAY"
gateway "interface name ppp0" ppp0 1 "$INVALID_GATEWAY" \
    "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_2" "$PPP0_BUSYBOX_3"
gateway "interface named as the gateway" 192.168.42.1 1 "$UNHEALTHY_GATEWAY" \
    "192.168.42.1  Link encap:Ethernet  HWaddr 02:42:AC:11:00:02" "$ETH0_2"

# 4. glob and regex characters are refused, never matched as patterns
for value in '*' '.*' '[0-9]*' '192.168.42.?' '-e'; do
    gateway "literal '$value'" "$value" 1 "$INVALID_GATEWAY" \
        "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_2" "$PPP0_BUSYBOX_3"
done
gateway "dot is not a wildcard" 192.168.42.1 1 "$UNHEALTHY_GATEWAY" \
    "$PPP0_BUSYBOX_1" "          inet addr:192x168x42x1  P-t-P:192.0.2.1"

# 5. control characters are refused
newline_after=$(printf '192.168.42.1\nabsent')
newline_before=$(printf 'absent\n192.168.42.1')
tab_value=$(printf '192.168.42.1\t')
cr_value=$(printf '192.168.42.1\r')
for value in "$newline_after" "$newline_before" "$tab_value" "$cr_value"; do
    gateway "control character" "$value" 1 "$INVALID_GATEWAY" \
        "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_2" "$PPP0_BUSYBOX_3"
done

# 6. malformed values are refused before matching, even when a field equals them
for value in UP Mask 255 192.168.42 192.168.42.1.5 192.168.042.1 192.168.42.256 \
    ' 192.168.42.1' '192.168.42.1 '; do
    gateway "malformed '$value'" "$value" 1 "$INVALID_GATEWAY" \
        "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_2" "$PPP0_BUSYBOX_3" "$ETH0_1" "$ETH0_2"
done
gateway "zero octets" 0.0.0.0 1 "$UNHEALTHY_GATEWAY" \
    "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_2" "$PPP0_BUSYBOX_3"

# 7. no gateway: a ppp interface with an IPv4 address
nogateway "busybox ppp0" unset 0 "$HEALTHY_PPP" \
    "$ETH0_1" "$ETH0_2" "" "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_2" "$PPP0_BUSYBOX_3"
nogateway "net-tools ppp0" unset 0 "$HEALTHY_PPP" "$PPP0_NETTOOLS_1" "$PPP0_NETTOOLS_2"
nogateway "only eth0 and lo" unset 1 "$UNHEALTHY_PPP" "$ETH0_1" "$ETH0_2" "$LO_1" "$LO_2"
nogateway "ppp0 without inet, then eth0" unset 1 "$UNHEALTHY_PPP" \
    "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_3" "$ETH0_1" "$ETH0_2"
nogateway "ppp0 with only inet6" unset 1 "$UNHEALTHY_PPP" \
    "$PPP0_BUSYBOX_1" "          inet6 addr: fe80::1/64 Scope:Link" "$PPP0_BUSYBOX_3"
nogateway "ppp0 with only net-tools inet6" unset 1 "$UNHEALTHY_PPP" \
    "$PPP0_NETTOOLS_1" "        inet6 fe80::1  prefixlen 64  scopeid 0x20<link>"
nogateway "empty listing" unset 1 "$UNHEALTHY_PPP"

# 7b. the address must sit under an interface whose name starts with ppp
nogateway "ppp0 without inet, then ppp1 with one" unset 0 "$HEALTHY_PPP" \
    "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_3" "" \
    "ppp1      Link encap:Point-to-Point Protocol" \
    "          inet addr:192.168.43.1  P-t-P:192.0.2.2  Mask:255.255.255.255"
nogateway "ppp only inside the name" unset 1 "$UNHEALTHY_PPP" \
    "tun-ppp0  Link encap:UNSPEC" "          inet addr:10.8.0.2  Mask:255.255.255.0"
nogateway "eth0 address, then ppp0 without inet" unset 1 "$UNHEALTHY_PPP" \
    "$ETH0_1" "$ETH0_2" "" "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_3"
nogateway "net-tools ppp0 without inet, then eth0" unset 1 "$UNHEALTHY_PPP" \
    "$PPP0_NETTOOLS_1" "" \
    "eth0: flags=4163<UP,BROADCAST,RUNNING,MULTICAST>  mtu 1500" \
    "        inet 192.0.2.50  netmask 255.255.255.0  broadcast 192.0.2.255"

# 8. empty and blank gateway behave as unset
tab_only=$(printf '\t')
for value in '' '   ' "$tab_only"; do
    nogateway "blank '$value', ppp0 up" set "$value" 0 "$HEALTHY_PPP" \
        "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_2" "$PPP0_BUSYBOX_3"
    nogateway "blank '$value', no ppp" set "$value" 1 "$UNHEALTHY_PPP" "$ETH0_1" "$ETH0_2"
done

# 9. gateway set: any interface carrying it counts, not only ppp*
gateway "on eth0, no ppp interface" 192.0.2.50 0 "$HEALTHY_GATEWAY" \
    "$ETH0_1" "$ETH0_2" "$LO_1" "$LO_2"
gateway "ppp0 up, gateway elsewhere and absent" 192.168.42.99 1 "$UNHEALTHY_GATEWAY" \
    "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_2" "$PPP0_BUSYBOX_3" "$ETH0_1" "$ETH0_2"

# 10. ifconfig warnings on stderr never reach the check's output; the
# listing on stdout still decides
for mode in unset set; do
    reset_records
    listing "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_2" "$PPP0_BUSYBOX_3"
    printf '%s\n' "ifconfig: warning: stub-stderr-4e7b" > "$work/ifconfig.stderr"
    run_check "ifconfig warns on stderr ($mode)" "$mode" 192.168.42.1
    if [ "$mode" = unset ]; then
        expect 0 "$HEALTHY_PPP"
    else
        expect 0 "$HEALTHY_GATEWAY"
    fi
    reset_records
    printf '%s\n' "ifconfig: error: stub-stderr-4e7b" > "$work/ifconfig.stderr"
    echo 1 > "$work/ifconfig.status"
    run_check "ifconfig fails with a message ($mode)" "$mode" 192.168.42.1
    expect 1 "$UNHEALTHY_IFCONFIG"
done

# 11. ifconfig failing or missing
for mode in unset set; do
    reset_records; echo 1 > "$work/ifconfig.status"
    run_check "ifconfig exits 1, no output ($mode)" "$mode" 192.168.42.1
    expect 1 "$UNHEALTHY_IFCONFIG"
    reset_records; echo 1 > "$work/ifconfig.status"
    listing "$PPP0_BUSYBOX_1" "$PPP0_BUSYBOX_2" "$PPP0_BUSYBOX_3"
    run_check "ifconfig exits 1 with a matching listing ($mode)" "$mode" 192.168.42.1
    expect 1 "$UNHEALTHY_IFCONFIG"
done
# shellcheck disable=SC2086
set -- $shell_under_test
shell_path=$(command -v "$1") || { echo "cannot resolve $1" >&2; exit 1; }
shift
for mode in unset set; do
    reset_records
    current_case="ifconfig missing ($mode)"
    if [ "$mode" = unset ]; then
        (unset VPN_LOCAL_GATEWAY; PATH="$work/empty" "$shell_path" "$@" "$script" \
            > "$work/stdout" 2> "$work/stderr")
    else
        VPN_LOCAL_GATEWAY=192.168.42.1 PATH="$work/empty" "$shell_path" "$@" "$script" \
            > "$work/stdout" 2> "$work/stderr"
    fi
    echo "$?" > "$work/status"
    expect 1 "$UNHEALTHY_IFCONFIG"
done

echo "$passes passed, $failures failed (shell: $shell_under_test)"
if [ "$failures" -ne 0 ]; then
    exit 1
fi
echo OK
