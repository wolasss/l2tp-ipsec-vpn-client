#!/bin/sh

# Template the config files from the VPN_* environment variables.
# Values are data only: they never become part of a sed program or an
# unquoted word, and they are never printed. Every check runs before any
# file is written, so a rejected value leaves all four files as they were.
# The paths are overridable so test-startup.sh can run this outside the image;
# pluto and xl2tpd are started on the same files that were templated.
IPSEC_CONF="${IPSEC_CONF:-/etc/ipsec.conf}"
IPSEC_SECRETS="${IPSEC_SECRETS:-/etc/ipsec.secrets}"
XL2TPD_CONF="${XL2TPD_CONF:-/etc/xl2tpd/xl2tpd.conf}"
PPP_OPTIONS="${PPP_OPTIONS:-/etc/ppp/options.l2tpd.client}"
# Docker restarts the same container, so pluto's lock file from the last run
# is still there: pluto was killed, not shut down, and refuses to start while
# the file exists.
PLUTO_LOCK_FILE="${PLUTO_LOCK_FILE:-/run/pluto/pluto.pid}"

# Names the variable and a fixed reason. Never pass it a value.
reject() {
    echo "startup.sh: $1: $2" >&2
    return 1
}

# check_value <NAME> <max bytes>: set, non-empty, one line, short enough.
# Byte counts come from wc, not ${#}, which counts characters under UTF-8.
# The limits: pppd copies name and password into 256-byte buffers, xl2tpd
# copies lns into a 100-byte one; both truncate silently.
check_value() {
    eval "check_value_content=\${$1:-}"
    [ -n "$check_value_content" ] || { reject "$1" "must be set and non-empty"; return 1; }
    newline=$(printf '\nx')
    newline=${newline%x}
    carriage_return=$(printf '\r')
    case "$check_value_content" in
        *"$newline"*|*"$carriage_return"*) reject "$1" "must not contain a line break"; return 1 ;;
    esac
    check_value_bytes=$(printf '%s' "$check_value_content" | wc -c)
    [ "$check_value_bytes" -le "$2" ] || { reject "$1" "is too long"; return 1; }
    return 0
}

# replace_line <file> <ERE> <line> <output> [<name>]: copy file to output with
# every line matching the ERE replaced by <line>, keeping its leading
# whitespace. The line reaches awk through ENVIRON, so awk never parses it as
# code or escapes. Fails when no line matched, instead of leaving a
# placeholder. <name> is the file the error names when <file> is a temporary
# copy the user never sees. A file that is missing or not readable, such as a
# volume mounted over /etc/xl2tpd, is named as such, not as one without the line.
replace_line() {
    if [ ! -f "$1" ] || [ ! -r "$1" ]; then
        echo "startup.sh: ${5:-$1}: cannot be read" >&2
        return 1
    fi
    TEMPLATE_LINE="$3" awk -v pattern="$2" '
        $0 ~ pattern {
            match($0, /^[[:space:]]*/)
            print substr($0, 1, RLENGTH) ENVIRON["TEMPLATE_LINE"]
            found = 1
            next
        }
        { print }
        END { exit found ? 0 : 1 }
    ' "$1" > "$4" || { echo "startup.sh: ${5:-$1}: no line to template" >&2; return 1; }
}

# pppd reads a double-quoted word with backslash escapes, so \ and " are
# escaped. The value is sed's input here, never its program.
ppp_quote() {
    printf '"%s"' "$(printf '%s' "$1" | sed 's/[\\"]/\\&/g')"
}

template_configs() {
    check_value VPN_SERVER_IPV4 99 || return 1
    check_value VPN_PSK 255 || return 1
    check_value VPN_USERNAME 255 || return 1
    check_value VPN_PASSWORD 255 || return 1

    # An IPv4 address or a hostname; libreswan's right= and xl2tpd's lns
    # take either. Letters are listed, not ranged, so the locale cannot
    # widen the set. A dot-separated part may not be empty or start or end
    # with a dash (a typo such as "vpn..example.com" otherwise only fails
    # later, inside pluto); one trailing dot, as in an FQDN, is allowed.
    case "$VPN_SERVER_IPV4" in
        *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-]*|[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789]*|*..*|*.-*|*-.*|*-)
            reject VPN_SERVER_IPV4 "must be an IPv4 address or hostname"; return 1 ;;
    esac

    # libreswan ends a quoted token at the next matching quote and has no
    # escape, so the PSK is quoted with whichever quote it does not contain.
    case "$VPN_PSK" in
        *'"'*)
            case "$VPN_PSK" in
                *"'"*) reject VPN_PSK "must not contain both quote characters"; return 1 ;;
            esac
            psk_quote="'" ;;
        *) psk_quote='"' ;;
    esac

    work_dir=$(mktemp -d "${TMPDIR:-/tmp}/startup.XXXXXX") || { echo "startup.sh: cannot create a temporary directory" >&2; return 1; }
    trap 'rm -r -f -- "$work_dir"; exit 1' INT TERM

    if replace_line "$IPSEC_CONF" '^[[:space:]]*right=' "right=$VPN_SERVER_IPV4" "$work_dir/ipsec.conf" \
        && printf ': PSK %s%s%s\n' "$psk_quote" "$VPN_PSK" "$psk_quote" > "$work_dir/ipsec.secrets" \
        && replace_line "$XL2TPD_CONF" '^lns = ' "lns = $VPN_SERVER_IPV4" "$work_dir/xl2tpd.conf" \
        && replace_line "$PPP_OPTIONS" '^name[[:space:]]' "name $(ppp_quote "$VPN_USERNAME")" "$work_dir/options.named" \
        && replace_line "$work_dir/options.named" '^password[[:space:]]' "password $(ppp_quote "$VPN_PASSWORD")" "$work_dir/options.l2tpd.client" "$PPP_OPTIONS"
    then
        # cat > keeps each target's mode and inode, as the old echo > did.
        cat "$work_dir/ipsec.conf" > "$IPSEC_CONF" \
            && cat "$work_dir/ipsec.secrets" > "$IPSEC_SECRETS" \
            && cat "$work_dir/xl2tpd.conf" > "$XL2TPD_CONF" \
            && cat "$work_dir/options.l2tpd.client" > "$PPP_OPTIONS"
        template_status=$?
    else
        template_status=1
    fi
    rm -r -f -- "$work_dir"
    trap - INT TERM
    return "$template_status"
}

template_configs || exit 1
# Stops before the VPN starts; the image's CMD never passes it.
[ "${1:-}" = "--template-only" ] && exit 0

# startup ipsec tunnel
ipsec initnss
sleep 1
rm -f -- "$PLUTO_LOCK_FILE"
ipsec pluto --stderrlog --config "$IPSEC_CONF"
sleep 5
ipsec auto --up L2TP-PSK

if ! (ipsec status | grep 'ISAKMP SA established' && ipsec status | grep 'IPsec SA established')
    then
        echo "startup.sh: the IPsec connection could not be established" >&2
        exit 1
fi

# Overridable so tests/startup-connect.test.sh can run this outside the image.
XL2TPD_CONTROL="${XL2TPD_CONTROL:-/var/run/xl2tpd/l2tp-control}"
MONITOR_SCRIPT="${MONITOR_SCRIPT:-/monitor-vpn.sh}"
HEALTHCHECK_SCRIPT="${HEALTHCHECK_SCRIPT:-/healthcheck.sh}"
XL2TPD_BIN="${XL2TPD_BIN:-/usr/sbin/xl2tpd}"
# VPN_CMD_ON_CONNECTED waits for the tunnel: one check, then one every
# interval until the limit (seconds) has passed.
TUNNEL_CHECK_INTERVAL=5
TUNNEL_CHECK_LIMIT=60

(
    sleep 25
    echo "c myVPN" > "$XL2TPD_CONTROL" || exit 1
    sleep 15
    ("$MONITOR_SCRIPT" start &)
    sleep 2
    case "${VPN_CMD_ON_CONNECTED:-}" in
        *[![:space:]]*) ;;
        *) exit 0 ;;
    esac
    # healthcheck.sh is the one definition of "the tunnel is up". The skip
    # line is fixed text: the command and the VPN_* values can carry secrets.
    waited=0
    until "$HEALTHCHECK_SCRIPT" >/dev/null 2>&1; do
        if [ "$waited" -ge "$TUNNEL_CHECK_LIMIT" ]; then
            echo "startup.sh: the tunnel did not come up; VPN_CMD_ON_CONNECTED was skipped" >&2
            exit 0
        fi
        sleep "$TUNNEL_CHECK_INTERVAL"
        waited=$((waited + TUNNEL_CHECK_INTERVAL))
    done
    eval "$VPN_CMD_ON_CONNECTED"
) &

# startup xl2tpd ppp daemon then send it a connect command
exec "$XL2TPD_BIN" -p /var/run/xl2tpd.pid -c "$XL2TPD_CONF" -C "$XL2TPD_CONTROL" -D
