#!/bin/sh
# Docker HEALTHCHECK: exit 0 when the tunnel is up, 1 when it is not.
# Read-only: one ifconfig listing, one reason line on stdout, nothing else.
# The reason line never carries an address or any VPN_* value.

listing=$(ifconfig 2>/dev/null) || {
    echo "unhealthy: ifconfig failed"
    exit 1
}

case "$VPN_LOCAL_GATEWAY" in
    *[![:space:]]*)
        # grep -F reads a newline in the pattern as a list of alternatives,
        # so a value with any control character can never be a match.
        case "$VPN_LOCAL_GATEWAY" in
            *[[:cntrl:]]*)
                echo "unhealthy: gateway address is not on any interface"
                exit 1
                ;;
        esac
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
