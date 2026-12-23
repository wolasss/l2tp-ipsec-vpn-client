#!/bin/sh
# Docker HEALTHCHECK: exit 0 when the tunnel is up, 1 when it is not.
# Read-only: one ifconfig listing, one reason line on stdout, nothing else.
# The reason line never carries an address or any VPN_* value.

listing=$(ifconfig 2>/dev/null) || {
    echo "unhealthy: ifconfig failed"
    exit 1
}

# Four dot-separated decimal octets, 0-255, no leading zeros. Same rule as
# monitor-vpn.sh's valid_ipv4, copied because that script runs its kill loop
# when executed; check.sh fails when the two copies differ. Without it a
# value such as UP or Mask would match interface metadata, and grep -F would
# read a newline in the value as alternatives.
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

case "$VPN_LOCAL_GATEWAY" in
    *[![:space:]]*)
        if ! valid_ipv4 "$VPN_LOCAL_GATEWAY"; then
            echo "unhealthy: gateway address is not a dotted IPv4 address"
            exit 1
        fi
        # Same whole-field match as monitor-vpn.sh's tunnel_up: the first
        # field of a line is the interface name, dropped so a name never counts.
        if printf '%s\n' "$listing" \
            | sed 's/^[^[:space:]][^[:space:]]*//' \
            | tr -s ' \t:' '\n' \
            | grep -Fqx -- "$VPN_LOCAL_GATEWAY"; then
            echo "healthy: gateway address is on an interface"
            exit 0
        fi
        echo "unhealthy: gateway address is not on any interface"
        exit 1
        ;;
esac

# No gateway: healthy when an interface named ppp* carries an IPv4 address.
# Busybox prints "inet addr:A", net-tools "inet A"; inet6 lines do not count.
interface=""
found=0
while IFS= read -r line; do
    case "$line" in
        [![:space:]]*)
            interface=${line%%[[:space:]:]*}
            continue
            ;;
    esac
    case "$interface" in
        ppp*) ;;
        *) continue ;;
    esac
    case "$line" in
        *"inet addr:"[0-9]* | *"inet "[0-9]*) found=1 ;;
    esac
done <<EOF
$listing
EOF

if [ "$found" -eq 1 ]; then
    echo "healthy: a ppp interface has an address"
    exit 0
fi
echo "unhealthy: no ppp interface has an address"
exit 1
