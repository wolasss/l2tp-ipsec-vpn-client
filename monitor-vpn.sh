#!/bin/sh

# Delay in secconds
DELAY=45

# Unset, empty or blank: no monitoring.
case "$VPN_LOCAL_GATEWAY" in
    *[![:space:]]*) ;;
    *) exit 0 ;;
esac

# Four dot-separated decimal octets, 0-255, no leading zeros (ifconfig never
# prints them, and $(( )) would read them as octal).
valid_ipv4() {
    case "$1" in
        *[!0-9.]* | .* | *. | *..*) return 1 ;;
    esac
    ipv4_saved_ifs=$IFS
    IFS=.
    # shellcheck disable=SC2086 # splitting on IFS=. is the point
    set -- $1
    IFS=$ipv4_saved_ifs
    [ "$#" -eq 4 ] || return 1
    for ipv4_octet in "$@"; do
        case "$ipv4_octet" in
            0) ;;
            0*) return 1 ;;
            [0-9] | [0-9][0-9] | [0-9][0-9][0-9]) ;;
            *) return 1 ;;
        esac
        [ "$ipv4_octet" -le 255 ] || return 1
    done
    return 0
}

if ! valid_ipv4 "$VPN_LOCAL_GATEWAY"; then
    invalid_message="monitor-vpn.sh: VPN_LOCAL_GATEWAY is not a dotted IPv4 address (four octets, 0-255)"
    case "$VPN_LOCAL_GATEWAY" in
        *[[:cntrl:]]*) printf '%s\n' "$invalid_message; the value contains control characters" >&2 ;;
        *) printf '%s\n' "$invalid_message: '$VPN_LOCAL_GATEWAY'" >&2 ;;
    esac
    exit 2
fi

# The gateway must appear as a whole field of the ifconfig listing. The first
# field of a line is the interface name, dropped so a name never counts.
# On a failure it leaves the cause in stop_reason for report_stop.
tunnel_up() {
    stop_reason=ifconfig_failed
    listing=$(ifconfig 2>/dev/null) || return 1
    stop_reason=address_missing
    printf '%s\n' "$listing" \
        | sed 's/^[^[:space:]][^[:space:]]*//' \
        | tr -s ' \t:' '\n' \
        | grep -Fqx -- "$VPN_LOCAL_GATEWAY"
}

# One line on stderr, the container's log, before pkill ends the container.
# It names the variable only, never its value or any other VPN_* value.
report_stop() {
    case "$stop_reason" in
        address_missing)
            printf '%s\n' "monitor-vpn.sh: stopping xl2tpd, and the container with it: the address in VPN_LOCAL_GATEWAY is on no interface. The container exits so a restart policy can reconnect; if the tunnel was healthy, check that VPN_LOCAL_GATEWAY is the tunnel's local address" >&2 ;;
        *)
            printf '%s\n' "monitor-vpn.sh: stopping xl2tpd, and the container with it: ifconfig failed, so VPN_LOCAL_GATEWAY monitoring could not list the interfaces. The container exits so a restart policy can reconnect" >&2 ;;
    esac
}

while true; do
    if ! tunnel_up; then
        report_stop
        pkill xl2tpd
    fi
    sleep "$DELAY"
done
