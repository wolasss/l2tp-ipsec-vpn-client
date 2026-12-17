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
tunnel_up() {
    listing=$(ifconfig 2>/dev/null) || return 1
    printf '%s\n' "$listing" \
        | sed 's/^[^[:space:]][^[:space:]]*//' \
        | tr -s ' \t:' '\n' \
        | grep -Fqx -- "$VPN_LOCAL_GATEWAY"
}

while true; do
    tunnel_up || pkill xl2tpd
    sleep "$DELAY"
done
