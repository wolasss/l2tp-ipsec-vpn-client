#!/bin/sh
# Drives startup.sh past its SA check into the background block that requests
# the L2TP connection and then runs VPN_CMD_ON_CONNECTED. Stubs for ipsec,
# sleep, the monitor, the healthcheck and xl2tpd go first on PATH or through
# the path overrides; each appends one line to $work/events, so a case reads
# what ran and in what order. The sleep stub returns at once, so a run takes
# seconds, not minutes.
#
# How a run ends: startup.sh runs with fd 9 open on a FIFO that a background
# cat reads. The xl2tpd stand-in closes fd 9 and waits for $work/release, so
# the cat ends only when the block, the monitor and the command have all
# closed it. Then the suite releases the stand-in and reaps both. Every wait
# here and in the stubs is a counted poll, so a broken case fails instead of
# hanging.
# Run: sh tests/startup-connect.test.sh   (exits non-zero on any failure)
set -u

script=${STARTUP_SCRIPT:-$(dirname "$0")/../startup.sh}
[ -f "$script" ] || { echo "startup script not found: $script" >&2; exit 1; }
repo=$(dirname "$0")/..
test_shell=${TEST_SHELL:-sh}

real_sleep=$(command -v sleep) || { echo "no sleep on PATH" >&2; exit 1; }
if "$real_sleep" 0.1 2>/dev/null; then
    tick=0.1
    tries=300
else
    tick=1
    tries=30
fi

work=$(mktemp -d) || exit 1
reader_pid=""
startup_pid=""

# stop_pids <pid>...: TERM, a bounded grace period, then KILL, then reap.
stop_pids() {
    for stop_pid in "$@"; do
        [ -n "$stop_pid" ] && kill -0 "$stop_pid" 2>/dev/null && kill -TERM "$stop_pid" 2>/dev/null
    done
    stop_try=0
    while [ "$stop_try" -lt 20 ]; do
        stop_alive=0
        for stop_pid in "$@"; do
            [ -n "$stop_pid" ] && kill -0 "$stop_pid" 2>/dev/null && stop_alive=1
        done
        [ "$stop_alive" -eq 0 ] && break
        "$real_sleep" "$tick"
        stop_try=$((stop_try + 1))
    done
    for stop_pid in "$@"; do
        [ -n "$stop_pid" ] && kill -0 "$stop_pid" 2>/dev/null && kill -KILL "$stop_pid" 2>/dev/null
    done
    for stop_pid in "$@"; do
        [ -n "$stop_pid" ] && wait "$stop_pid" 2>/dev/null
    done
    return 0
}

cleanup() {
    stop_pids "$reader_pid" "$startup_pid"
    reader_pid=""
    startup_pid=""
}
trap 'cleanup; rm -rf "$work"' EXIT
trap 'exit 1' INT TERM

mkdir "$work/bin" "$work/stubs"

cat > "$work/bin/ipsec" <<STUB
#!/bin/sh
printf 'ipsec %s\n' "\$*" >> "$work/events"
if [ "\$1" = status ]; then
    echo '#1: "L2TP-PSK" STATE_MAIN_I4: ISAKMP SA established'
    echo '#2: "L2TP-PSK" STATE_QUICK_I2: IPsec SA established'
fi
exit 0
STUB

# The 2 s sleep follows the monitor's start; waiting for the monitor's record
# first makes "monitor before command" deterministic.
cat > "$work/bin/sleep" <<STUB
#!/bin/sh
if [ "\$1" = 2 ]; then
    try=0
    while ! grep -q '^monitor ' "$work/events" 2>/dev/null && [ "\$try" -lt $tries ]; do
        "$real_sleep" $tick
        try=\$((try + 1))
    done
fi
printf 'sleep %s\n' "\$*" >> "$work/events"
exit 0
STUB

# With monitor.kills, stands in for the real monitor stopping xl2tpd.
cat > "$work/stubs/monitor" <<STUB
#!/bin/sh
printf 'monitor %s\n' "\$*" >> "$work/events"
if [ -f "$work/monitor.kills" ]; then
    try=0
    while [ ! -s "$work/xl2tpd.pid" ] && [ "\$try" -lt $tries ]; do
        "$real_sleep" $tick
        try=\$((try + 1))
    done
    kill -TERM "\$(cat "$work/xl2tpd.pid")"
fi
exit 0
STUB

# Up from call N (up.after), never up without it. The 50th call ends a run
# whose bound was lost instead of letting it spin.
cat > "$work/stubs/healthcheck" <<STUB
#!/bin/sh
echo check >> "$work/events"
echo healthcheck-marker-c3f1
count=\$(grep -c '^check\$' "$work/events")
if [ "\$count" -ge 50 ]; then
    : > "$work/runaway"
    exit 0
fi
if [ -f "$work/up.after" ] && [ "\$count" -ge "\$(cat "$work/up.after")" ]; then
    exit 0
fi
exit 1
STUB

cat > "$work/stubs/xl2tpd" <<STUB
#!/bin/sh
printf 'xl2tpd %s\n' "\$*" >> "$work/events"
echo \$\$ > "$work/xl2tpd.pid"
exec >/dev/null 2>&1 9>&-
try=0
while [ ! -f "$work/release" ]; do
    if [ "\$try" -ge $tries ]; then
        : > "$work/standin.timeout"
        exit 1
    fi
    "$real_sleep" $tick
    try=\$((try + 1))
done
exit 0
STUB

cat > "$work/stubs/command" <<STUB
#!/bin/sh
echo command >> "$work/events"
STUB

chmod +x "$work/stubs/command" "$work/bin/ipsec" "$work/bin/sleep" "$work/stubs/monitor" \
    "$work/stubs/healthcheck" "$work/stubs/xl2tpd"
PATH="$work/bin:$PATH"
export PATH

# Preflight: the shell in use must run the stubs, not built-ins or real
# binaries, before anything could reach a real ipsec.
$test_shell -c 'ipsec probe; sleep 0' >/dev/null 2>&1
if [ "$(cat "$work/events" 2>/dev/null)" != "$(printf 'ipsec probe\nsleep 0')" ]; then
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
XL2TPD_CONTROL="$work/run/xl2tpd/l2tp-control"
MONITOR_SCRIPT="$work/stubs/monitor"
HEALTHCHECK_SCRIPT="$work/stubs/healthcheck"
XL2TPD_BIN="$work/stubs/xl2tpd"
export VPN_SERVER_IPV4 VPN_PSK VPN_USERNAME VPN_PASSWORD IPSEC_CONF IPSEC_SECRETS \
    XL2TPD_CONF PPP_OPTIONS TMPDIR PLUTO_LOCK_FILE XL2TPD_CONTROL MONITOR_SCRIPT \
    HEALTHCHECK_SCRIPT XL2TPD_BIN
unset VPN_LOCAL_GATEWAY
# The command a case sets: appends to the event log, so a case sees whether
# and when it ran. mktemp's path carries no blank, so it stays one word.
command_line="$work/stubs/command"
skip_line="startup.sh: the tunnel did not come up; VPN_CMD_ON_CONNECTED was skipped"

failures=0
fail() {
    echo "FAIL: $current_case: $*"
    failures=$((failures + 1))
}

reset_records() {
    rm -rf "${work:?}/events" "${work:?}/run" "${work:?}/etc" "${work:?}/tmp" \
        "${work:?}/stdout" "${work:?}/stderr" "${work:?}/done" "${work:?}/release" \
        "${work:?}/up.after" "${work:?}/monitor.kills" "${work:?}/xl2tpd.pid" \
        "${work:?}/runaway" "${work:?}/standin.timeout"
    mkdir -p "$work/etc" "$work/tmp" "$work/run/xl2tpd"
    for file in ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client; do
        cp "$repo/$file" "$work/etc/$file" || { echo "cannot copy $repo/$file" >&2; exit 1; }
    done
}

# wait_gone <pid>: true once the pid is gone, false on the bound.
wait_gone() {
    gone_try=0
    while kill -0 "$1" 2>/dev/null; do
        [ "$gone_try" -ge "$tries" ] && return 1
        "$real_sleep" "$tick"
        gone_try=$((gone_try + 1))
    done
    return 0
}

# run_block <case name>: one full start, waited for and reaped.
run_block() {
    current_case=$1
    mkfifo "$work/done" || { echo "cannot create a FIFO" >&2; exit 1; }
    cat "$work/done" >/dev/null &
    reader_pid=$!
    $test_shell "$script" > "$work/stdout" 2> "$work/stderr" 9> "$work/done" &
    startup_pid=$!
    if ! wait_gone "$reader_pid"; then
        fail "the block did not finish within the bound"
        cleanup
        return
    fi
    # Case 7 asks whether the stand-in is gone before it is released.
    if [ -f "$work/monitor.kills" ]; then
        wait_gone "$startup_pid" || fail "the monitor did not stop the xl2tpd stand-in"
    fi
    : > "$work/release"
    wait_gone "$startup_pid" || fail "the xl2tpd stand-in did not end after release"
    cleanup
    [ -f "$work/runaway" ] && fail "the tunnel check ran 50 times: the bound was lost"
    [ -f "$work/standin.timeout" ] && fail "the xl2tpd stand-in timed out waiting for release"
}

# Events after the block's own `sleep 25`; startup.sh runs a `sleep 5` of its
# own before the block.
block_events() {
    awk 'seen { print } $0 == "sleep 25" { seen = 1; print }' "$work/events"
}
count_in_block() {
    block_events | grep -cx -- "$1"
}

expect_command_count() {
    got=$(grep -cx command "$work/events")
    [ "$got" = "$1" ] || fail "command ran $got time(s), want $1"
}
expect_checks() {
    got=$(count_in_block check)
    [ "$got" = "$1" ] || fail "$got tunnel check(s), want $1"
    got=$(count_in_block "sleep 5")
    [ "$got" = "$2" ] || fail "$got interval sleep(s), want $2"
}
expect_skip_count() {
    got=$(grep -cxF -- "$skip_line" "$work/stderr")
    [ "$got" = "$1" ] || fail "skip line on stderr $got time(s), want $1: $(cat "$work/stderr")"
}

# 1. tunnel up at the first check: today's order and timing
reset_records
echo 1 > "$work/up.after"
VPN_CMD_ON_CONNECTED=$command_line
export VPN_CMD_ON_CONNECTED
run_block "tunnel up at the first check"
expect_command_count 1
expect_checks 1 0
expect_skip_count 0
order=$(block_events | grep -vx 'xl2tpd .*' | tr '\n' '|')
[ "$order" = "sleep 25|sleep 15|monitor start|sleep 2|check|command|" ] \
    || fail "block events: '$order'"
[ "$(cat "$work/run/xl2tpd/l2tp-control" 2>/dev/null)" = "c myVPN" ] \
    || fail "control file holds '$(cat "$work/run/xl2tpd/l2tp-control" 2>/dev/null)'"
grep -qxF -- "xl2tpd -p /var/run/xl2tpd.pid -c /etc/xl2tpd/xl2tpd.conf -C $work/run/xl2tpd/l2tp-control -D" "$work/events" \
    || fail "xl2tpd argv: $(grep '^xl2tpd ' "$work/events")"
grep -q healthcheck-marker "$work/stdout" && fail "the healthcheck's line reached stdout"

# 2. tunnel down at first, up on the third check
reset_records
echo 3 > "$work/up.after"
run_block "tunnel up on the third check"
expect_command_count 1
expect_checks 3 2
expect_skip_count 0
tail_events=$(block_events | grep -vx 'xl2tpd .*' | tail -n 2 | tr '\n' '|')
[ "$tail_events" = "check|command|" ] || fail "the command did not follow the passing check: '$tail_events'"

# 3. tunnel never up within the bound
reset_records
run_block "tunnel never up"
expect_command_count 0
expect_checks 13 12
expect_skip_count 1

# 4. the connect request cannot be written
reset_records
rm -rf "${work:?}/run/xl2tpd"
run_block "control path missing"
expect_command_count 0
grep -q '^monitor ' "$work/events" && fail "the monitor was started"
expect_checks 0 0
expect_skip_count 0

# 5. VPN_CMD_ON_CONNECTED unset, empty, then blank (spaces, a tab and a
# newline): nothing waits, nothing is said
for command_case in unset empty blank; do
    reset_records
    case "$command_case" in
        unset) unset VPN_CMD_ON_CONNECTED ;;
        empty) VPN_CMD_ON_CONNECTED="" ;;
        blank)
            # The x keeps $( ) from stripping the newline.
            VPN_CMD_ON_CONNECTED=$(printf ' \t\n x')
            VPN_CMD_ON_CONNECTED=${VPN_CMD_ON_CONNECTED%x}
            ;;
    esac
    [ "$command_case" = unset ] || export VPN_CMD_ON_CONNECTED
    run_block "command $command_case"
    grep -qx 'monitor start' "$work/events" || fail "the monitor was not started"
    expect_checks 0 0
    expect_skip_count 0
done

# 6. the skip case prints neither the command nor any VPN_* value
reset_records
VPN_CMD_ON_CONNECTED=": sentinel-command-9d4e; $command_line"
VPN_LOCAL_GATEWAY=10.99.88.77
export VPN_CMD_ON_CONNECTED VPN_LOCAL_GATEWAY
run_block "skip case leaks nothing"
expect_command_count 0
expect_skip_count 1
for value in sentinel-command-9d4e "$VPN_SERVER_IPV4" "$VPN_PSK" "$VPN_USERNAME" \
    "$VPN_PASSWORD" "$VPN_LOCAL_GATEWAY"; do
    grep -qF -- "$value" "$work/stdout" "$work/stderr" && fail "a value reached the output: $value"
done
unset VPN_LOCAL_GATEWAY

# 7. the monitor stops xl2tpd while the tunnel is down
# In a container xl2tpd is PID 1, so its end takes the block down with it and
# no skip line is printed. Outside a PID namespace the block outlives the
# stand-in, so this case cannot show that; it shows only that the command
# never runs and the run still ends inside the bounds.
reset_records
VPN_CMD_ON_CONNECTED=$command_line
export VPN_CMD_ON_CONNECTED
: > "$work/monitor.kills"
run_block "the monitor stops xl2tpd"
expect_command_count 0

if [ "$failures" -ne 0 ]; then
    echo "$failures failure(s)"
    exit 1
fi
echo OK
