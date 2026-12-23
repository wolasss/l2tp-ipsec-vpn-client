#!/bin/sh
# Runs startup.sh's templating against copies of the shipped config files in
# a throwaway directory. Synthetic credentials only; nothing outside the
# temporary directory is written.
# Usage: sh test-startup.sh, or TEST_SHELL="busybox ash" sh test-startup.sh
set -eu

repo=$(cd "$(dirname "$0")" && pwd)
test_shell="${TEST_SHELL:-sh}"
root=$(mktemp -d "${TMPDIR:-/tmp}/test-startup.XXXXXX")
trap 'rm -r -f -- "$root"' EXIT
trap 'exit 1' INT TERM

newline=$(printf '\nx')
newline=${newline%x}
# shellcheck disable=SC2034 # read inside eval below
carriage_return=$(printf '\r')
passed=0
failed=0
case_number=0

# Each template line, as the anchor startup.sh rewrites.
anchors='^[[:space:]]*right=|^lns = |^name[[:space:]]|^password[[:space:]]|^: PSK '

defaults() {
    server='1.2.3.4'
    psk='my pre shared key'
    username='myuser@myhost.com'
    password='mypass'
    unset locale
}

new_case() {
    case_name=$1
    case_number=$((case_number + 1))
    case_dir="$root/$case_number"
    mkdir -p "$case_dir/etc" "$case_dir/tmp" "$case_dir/stray" "$case_dir/before"
    # Files a globbed * in the working directory would expand to.
    : > "$case_dir/stray/GLOBBED-one"
    : > "$case_dir/stray/GLOBBED-two"
    for file in ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client; do
        cp "$repo/$file" "$case_dir/etc/$file"
    done
    case_failed=0
    case_locale=C
    defaults
}

snapshot() {
    for file in "$case_dir/etc/"*; do
        if [ -f "$file" ]; then cp -- "$file" "$case_dir/before/"; fi
    done
}

run_startup() {
    snapshot
    set --
    if [ -n "${server+set}" ]; then set -- "$@" "VPN_SERVER_IPV4=$server"; fi
    if [ -n "${psk+set}" ]; then set -- "$@" "VPN_PSK=$psk"; fi
    if [ -n "${username+set}" ]; then set -- "$@" "VPN_USERNAME=$username"; fi
    if [ -n "${password+set}" ]; then set -- "$@" "VPN_PASSWORD=$password"; fi
    if [ -n "${locale+set}" ]; then set -- "$@" "LANG=$locale" "LC_ALL=$locale"; fi
    status=0
    # shellcheck disable=SC2086 # TEST_SHELL may be two words, e.g. "busybox ash"
    (cd "$case_dir/stray" && env -i PATH="$PATH" LC_ALL="$case_locale" TMPDIR="$case_dir/tmp" \
        IPSEC_CONF="$case_dir/etc/ipsec.conf" \
        IPSEC_SECRETS="$case_dir/etc/ipsec.secrets" \
        XL2TPD_CONF="$case_dir/etc/xl2tpd.conf" \
        PPP_OPTIONS="$case_dir/etc/options.l2tpd.client" \
        "$@" $test_shell "$repo/startup.sh" --template-only) \
        > "$case_dir/stdout" 2> "$case_dir/stderr" || status=$?
}

problem() {
    echo "  $case_name: $1" >&2
    case_failed=1
}

finish() {
    if [ -n "$(ls -A "$case_dir/tmp")" ]; then
        problem "temporary files left in TMPDIR"
    fi
    if [ "$case_failed" -eq 0 ]; then
        passed=$((passed + 1))
        echo "ok   $case_name"
    else
        failed=$((failed + 1))
        echo "FAIL $case_name"
    fi
}

expect_ok() {
    [ "$status" -eq 0 ] || problem "exit $status, expected 0"
    [ ! -s "$case_dir/stderr" ] || problem "unexpected stderr"
    # Every line that is not templated is unchanged and in place.
    for file in ipsec.conf xl2tpd.conf options.l2tpd.client; do
        grep -Ev "$anchors" "$case_dir/before/$file" > "$case_dir/expected-rest"
        grep -Ev "$anchors" "$case_dir/etc/$file" > "$case_dir/actual-rest" || true
        cmp -s "$case_dir/expected-rest" "$case_dir/actual-rest" || problem "$file: untemplated lines changed"
    done
}

# expect_line <file> <exact line>
expect_line() {
    grep -Fxq -- "$2" "$case_dir/etc/$1" || problem "$1: expected line not found"
}

# expect_secrets <exact file content without trailing newline>
expect_secrets() {
    printf '%s\n' "$1" > "$case_dir/expected-secrets"
    cmp -s "$case_dir/expected-secrets" "$case_dir/etc/ipsec.secrets" || problem "ipsec.secrets: unexpected content"
}

# expect_rejected <VARIABLE> <marker that must not be printed>
expect_rejected() {
    [ "$status" -ne 0 ] || problem "exit 0, expected a failure"
    for file in ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client; do
        cmp -s "$case_dir/before/$file" "$case_dir/etc/$file" || problem "$file changed"
    done
    grep -Fq "startup.sh: $1:" "$case_dir/stderr" || problem "stderr does not name $1"
    if [ -n "$2" ] && grep -Fq -- "$2" "$case_dir/stderr" "$case_dir/stdout"; then
        problem "output contains the value"
    fi
}

repeat() {
    printf "%0${2}d" 0 | tr 0 "$1"
}

# --- values that must be written exactly ---

new_case "README example"
run_startup
expect_ok
expect_line ipsec.conf '    right=1.2.3.4'
expect_line xl2tpd.conf 'lns = 1.2.3.4'
expect_line options.l2tpd.client 'name "myuser@myhost.com"'
expect_line options.l2tpd.client 'password "mypass"'
expect_secrets ': PSK "my pre shared key"'
finish

new_case "password with / & \\ * \$ # ' and spaces"
password="a/b&c\\d*e\$f#g'h i SYNTHpw1"
run_startup
expect_ok
expect_line options.l2tpd.client "password \"a/b&c\\\\d*e\$f#g'h i SYNTHpw1\""
expect_line options.l2tpd.client 'name "myuser@myhost.com"'
finish

new_case "password with a double quote"
password='SYNTHpw2"x'
run_startup
expect_ok
expect_line options.l2tpd.client 'password "SYNTHpw2\"x"'
finish

new_case "username with @ and a backslash"
username='DOMAIN\SYNTHuser@example.com'
run_startup
expect_ok
expect_line options.l2tpd.client 'name "DOMAIN\\SYNTHuser@example.com"'
finish

new_case "PSK with a double quote"
psk='SYNTHpsk "quoted" * &'
run_startup
expect_ok
expect_secrets ": PSK 'SYNTHpsk \"quoted\" * &'"
finish

new_case "PSK with a single quote"
psk="it's SYNTHpsk"
run_startup
expect_ok
expect_secrets ": PSK \"it's SYNTHpsk\""
finish

# Spaces at either end, or two in a row, belong to the value: nothing trims
# or squeezes them on the way into the quoted word.
new_case "credentials with leading, trailing and doubled spaces"
psk='  SYNTHpsk  two  '
username=' SYNTHuser '
password='  SYNTHpw3  x  '
run_startup
expect_ok
expect_secrets ': PSK "  SYNTHpsk  two  "'
expect_line options.l2tpd.client 'name " SYNTHuser "'
expect_line options.l2tpd.client 'password "  SYNTHpw3  x  "'
finish

# A trailing backslash left unescaped would escape pppd's closing quote.
new_case "username and password ending in a backslash"
username="SYNTHuser4\\"
password="SYNTHpw4\\\\"
run_startup
expect_ok
expect_line options.l2tpd.client 'name "SYNTHuser4\\"'
expect_line options.l2tpd.client 'password "SYNTHpw4\\\\"'
finish

# printf, echo and awk -v would each change these: a leading dash read as an
# option, %s or %d read as a format, \n or \t text read as an escape.
new_case "credentials that look like options, formats or escapes"
psk='-n %s%d SYNTHpsk17 \n'
username='-e'
password='%s\tSYNTHpw17\n%%'
run_startup
expect_ok
expect_secrets ': PSK "-n %s%d SYNTHpsk17 \n"'
expect_line options.l2tpd.client 'name "-e"'
expect_line options.l2tpd.client 'password "%s\\tSYNTHpw17\\n%%"'
finish

new_case "hostname server"
server='vpn-1.example.com'
run_startup
expect_ok
expect_line ipsec.conf '    right=vpn-1.example.com'
expect_line xl2tpd.conf 'lns = vpn-1.example.com'
finish

# A mounted ipsec.conf may hold more than one conn. Every right= line is
# rewritten, and each keeps its own indentation, a tab included.
new_case "ipsec.conf with a second, tab-indented right= line"
printf 'conn second\n\tright=xxx.xxx.xxx.xxx\n' >> "$case_dir/etc/ipsec.conf"
server='vpn-17.example.com'
run_startup
expect_ok
expect_line ipsec.conf '    right=vpn-17.example.com'
tab=$(printf '\t')
expect_line ipsec.conf "${tab}right=vpn-17.example.com"
[ "$(grep -c 'right=' "$case_dir/etc/ipsec.conf")" -eq 2 ] || problem "ipsec.conf: expected two right= lines"
! grep -Fq 'xxx.xxx.xxx.xxx' "$case_dir/etc/ipsec.conf" || problem "ipsec.conf: a right= line was left untemplated"
finish

# docker restart keeps the container's files, so the second start templates
# files the first one already rewrote.
new_case "second start over already templated files"
run_startup
expect_ok
server='vpn-2.example.com'
psk='SYNTHpsk16'
username='SYNTHuser16'
password='SYNTHpw16'
run_startup
expect_ok
expect_line ipsec.conf '    right=vpn-2.example.com'
expect_line xl2tpd.conf 'lns = vpn-2.example.com'
expect_line options.l2tpd.client 'name "SYNTHuser16"'
expect_line options.l2tpd.client 'password "SYNTHpw16"'
expect_secrets ': PSK "SYNTHpsk16"'
for file in ipsec.conf xl2tpd.conf options.l2tpd.client; do
    [ "$(grep -Ec "$anchors" "$case_dir/etc/$file")" -eq "$(grep -Ec "$anchors" "$repo/$file")" ] \
        || problem "$file: templated line count changed"
done
finish

# The files holding secrets are rewritten in place: a restrictive mode set on
# them survives, and the inode does not change.
new_case "files keep their mode and inode"
chmod 600 "$case_dir/etc/ipsec.secrets" "$case_dir/etc/options.l2tpd.client"
chmod 640 "$case_dir/etc/ipsec.conf"
# Inode and mode string, from ls because POSIX has no stat(1).
inode_and_mode() {
    for file in ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client; do
        # shellcheck disable=SC2012 # fixed file names; only the first two fields are read
        ls -il "$case_dir/etc/$file" | awk -v file="$file" '{ print file, $1, $2 }'
    done
}
inode_and_mode > "$case_dir/stat-before"
run_startup
expect_ok
inode_and_mode > "$case_dir/stat-after"
cmp -s "$case_dir/stat-before" "$case_dir/stat-after" || problem "mode or inode changed: $(diff "$case_dir/stat-before" "$case_dir/stat-after" | grep '^>' | tr '\n' ' ')"
expect_line options.l2tpd.client 'password "mypass"'
finish

# --- length limits ---

for variable in username password psk; do
    new_case "$variable of 255 bytes"
    eval "$variable=\$(repeat a 255)"
    run_startup
    expect_ok
    finish

    new_case "$variable of 256 bytes"
    eval "$variable=\$(repeat b 256)"
    run_startup
    case "$variable" in
        username) name=VPN_USERNAME ;;
        password) name=VPN_PASSWORD ;;
        psk) name=VPN_PSK ;;
    esac
    expect_rejected "$name" "bbbbbbbbbb"
    finish
done

new_case "server of 99 bytes"
server=$(repeat a 99)
run_startup
expect_ok
expect_line xl2tpd.conf "lns = $server"
finish

new_case "server of 100 bytes"
server=$(repeat c 100)
run_startup
expect_rejected VPN_SERVER_IPV4 "cccccccccc"
finish

# The image runs with LANG C.UTF-8, where some shells count ${#} in
# characters. The limits are in bytes: two-byte letters must hit them at half
# the character count.
two_byte_letter=$(printf '\303\251')
for variable in username password psk; do
    case "$variable" in
        username) name=VPN_USERNAME ;;
        password) name=VPN_PASSWORD ;;
        psk) name=VPN_PSK ;;
    esac

    new_case "$name of 127 two-byte letters and one ASCII byte under UTF-8"
    locale=C.UTF-8
    # shellcheck disable=SC2034 # read inside eval below
    value="$(repeat x 127 | sed "s/x/$two_byte_letter/g")a"
    eval "$variable=\$value"
    run_startup
    expect_ok
    finish

    new_case "$name of 128 two-byte letters under UTF-8"
    locale=C.UTF-8
    # shellcheck disable=SC2034 # read inside eval below
    value=$(repeat x 128 | sed "s/x/$two_byte_letter/g")
    eval "$variable=\$value"
    run_startup
    expect_rejected "$name" "$two_byte_letter$two_byte_letter$two_byte_letter"
    [ "$(cat "$case_dir/stderr")" = "startup.sh: $name: is too long" ] || problem "unexpected stderr"
    finish
done

# --- values that must be rejected ---

new_case "password with a newline and a second pppd option"
password="SYNTHpw3${newline}plugin evil.so"
run_startup
expect_rejected VPN_PASSWORD SYNTHpw3
finish

new_case "username with a newline and a second pppd option"
username="SYNTHuser4${newline}plugin evil.so"
run_startup
expect_rejected VPN_USERNAME SYNTHuser4
finish

new_case "server with a newline"
server="10.0.0.1${newline}SYNTHsrv5"
run_startup
expect_rejected VPN_SERVER_IPV4 SYNTHsrv5
finish

new_case "server with a slash"
server='10.0.0.1/SYNTHsrv6'
run_startup
expect_rejected VPN_SERVER_IPV4 SYNTHsrv6
finish

new_case "server with spaces"
server='10.0.0.1 SYNTHsrv7'
run_startup
expect_rejected VPN_SERVER_IPV4 SYNTHsrv7
finish

new_case "server starting with a dash"
server='-SYNTHsrv8'
run_startup
expect_rejected VPN_SERVER_IPV4 SYNTHsrv8
finish

new_case "server starting with a dot"
server='.SYNTHsrv13.example.com'
run_startup
expect_rejected VPN_SERVER_IPV4 SYNTHsrv13
finish

new_case "server with an underscore"
server='SYNTHsrv_14.example.com'
run_startup
expect_rejected VPN_SERVER_IPV4 SYNTHsrv_14
finish

new_case "server with an empty part between two dots"
server='SYNTHsrv16..example.com'
run_startup
expect_rejected VPN_SERVER_IPV4 SYNTHsrv16
finish

new_case "server with a part ending in a dash"
server='SYNTHsrv17-.example.com'
run_startup
expect_rejected VPN_SERVER_IPV4 SYNTHsrv17
finish

new_case "server with a part starting with a dash"
server='SYNTHsrv18.-example.com'
run_startup
expect_rejected VPN_SERVER_IPV4 SYNTHsrv18
finish

new_case "server ending with a dash"
server='SYNTHsrv19.example-'
run_startup
expect_rejected VPN_SERVER_IPV4 SYNTHsrv19
finish

new_case "server with inner dashes and a trailing dot"
server='vpn-1.my-office.example.com.'
run_startup
expect_ok
expect_line ipsec.conf "    right=$server"
expect_line xl2tpd.conf "lns = $server"
finish

# The image sets LANG=C.UTF-8; a ranged [a-z] could match an accented letter there.
new_case "server with a non-ASCII letter under C.UTF-8"
case_locale=C.UTF-8
server=$(printf 'SYNTHsrv15\303\251.example.com')
run_startup
expect_rejected VPN_SERVER_IPV4 SYNTHsrv15
finish

new_case "PSK with a newline"
psk="SYNTHpsk9${newline}: PSK \"other\""
run_startup
expect_rejected VPN_PSK SYNTHpsk9
finish

new_case "PSK with both quote characters"
psk="SYNTHpsk10 \" '"
run_startup
expect_rejected VPN_PSK SYNTHpsk10
finish

for variable in server psk username password; do
    case "$variable" in
        server) name=VPN_SERVER_IPV4 ;;
        psk) name=VPN_PSK ;;
        username) name=VPN_USERNAME ;;
        password) name=VPN_PASSWORD ;;
    esac

    new_case "$name with a carriage return"
    eval "$variable=\"SYNTHcr11\${carriage_return}x\""
    run_startup
    expect_rejected "$name" SYNTHcr11
    finish

    new_case "$name unset"
    unset "$variable"
    run_startup
    expect_rejected "$name" ""
    [ "$(cat "$case_dir/stderr")" = "startup.sh: $name: must be set and non-empty" ] || problem "unexpected stderr"
    finish

    new_case "$name empty"
    eval "$variable="
    run_startup
    expect_rejected "$name" ""
    [ "$(cat "$case_dir/stderr")" = "startup.sh: $name: must be set and non-empty" ] || problem "unexpected stderr"
    finish
done

new_case "options file without a password line"
grep -v '^password' "$repo/options.l2tpd.client" > "$case_dir/etc/options.l2tpd.client"
password='SYNTHpw12'
run_startup
[ "$status" -ne 0 ] || problem "exit 0, expected a failure"
for file in ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client; do
    cmp -s "$case_dir/before/$file" "$case_dir/etc/$file" || problem "$file changed"
done
if grep -Fq SYNTHpw12 "$case_dir/stderr"; then problem "output contains the value"; fi
[ "$(cat "$case_dir/stderr")" = "startup.sh: $case_dir/etc/options.l2tpd.client: no line to template" ] || problem "stderr does not name the options file"
finish

new_case "options file without a name line"
grep -v '^name' "$repo/options.l2tpd.client" > "$case_dir/etc/options.l2tpd.client"
username='SYNTHuser13'
run_startup
[ "$status" -ne 0 ] || problem "exit 0, expected a failure"
for file in ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client; do
    cmp -s "$case_dir/before/$file" "$case_dir/etc/$file" || problem "$file changed"
done
if grep -Fq SYNTHuser13 "$case_dir/stderr"; then problem "output contains the value"; fi
[ "$(cat "$case_dir/stderr")" = "startup.sh: $case_dir/etc/options.l2tpd.client: no line to template" ] || problem "stderr does not name the options file"
finish

# A missing anchor in any other template fails the run, names that file, and
# leaves all four files as they were. Rows: <file>|<grep -v pattern>|<case name>
while IFS='|' read -r template_file drop_pattern drop_name; do
    new_case "$drop_name"
    grep -v -- "$drop_pattern" "$repo/$template_file" > "$case_dir/etc/$template_file"
    server='SYNTHsrv13.example.com'
    username='SYNTHuser13'
    run_startup
    [ "$status" -ne 0 ] || problem "exit 0, expected a failure"
    for file in ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client; do
        cmp -s "$case_dir/before/$file" "$case_dir/etc/$file" || problem "$file changed"
    done
    [ "$(cat "$case_dir/stderr")" = "startup.sh: $case_dir/etc/$template_file: no line to template" ] \
        || problem "stderr does not name $template_file"
    if grep -Fq -e SYNTHsrv13 -e SYNTHuser13 "$case_dir/stderr" "$case_dir/stdout"; then
        problem "output contains the value"
    fi
    finish
done <<'MISSING'
ipsec.conf|right=|ipsec.conf without a right= line
xl2tpd.conf|^lns = |xl2tpd.conf without an lns line
options.l2tpd.client|^name[[:space:]]|options file without a name line
MISSING

# A template that is missing (say, hidden by a volume mounted over its
# directory) or is a directory fails the run with one line naming it as
# unreadable, not as a file without the line, and writes nothing.
for template_file in ipsec.conf xl2tpd.conf options.l2tpd.client; do
    for broken in missing directory; do
        new_case "$template_file $broken"
        rm -- "$case_dir/etc/$template_file"
        [ "$broken" = directory ] && mkdir -- "$case_dir/etc/$template_file"
        server='SYNTHsrv14.example.com'
        username='SYNTHuser14'
        run_startup
        [ "$status" -ne 0 ] || problem "exit 0, expected a failure"
        for file in ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client; do
            [ "$file" = "$template_file" ] && continue
            cmp -s "$case_dir/before/$file" "$case_dir/etc/$file" || problem "$file changed"
        done
        if [ "$broken" = missing ]; then
            [ ! -e "$case_dir/etc/$template_file" ] || problem "$template_file was created"
        else
            if [ ! -d "$case_dir/etc/$template_file" ] || [ -n "$(ls -A "$case_dir/etc/$template_file")" ]; then
                problem "$template_file directory changed"
            fi
        fi
        [ "$(cat "$case_dir/stderr")" = "startup.sh: $case_dir/etc/$template_file: cannot be read" ] \
            || problem "stderr is not one line naming $template_file as unreadable"
        if grep -Fq -e SYNTHsrv14 -e SYNTHuser14 "$case_dir/stderr" "$case_dir/stdout"; then
            problem "output contains the value"
        fi
        finish
    done
done

# With no temporary directory to stage in, the run fails before writing
# anything, says why, and prints no value.
new_case "TMPDIR that does not exist"
rmdir "$case_dir/tmp"
psk='SYNTHpsk17'
password='SYNTHpw17'
run_startup
mkdir "$case_dir/tmp"
[ "$status" -ne 0 ] || problem "exit 0, expected a failure"
for file in ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client; do
    cmp -s "$case_dir/before/$file" "$case_dir/etc/$file" || problem "$file changed"
done
grep -Fxq "startup.sh: cannot create a temporary directory" "$case_dir/stderr" \
    || problem "stderr does not say the temporary directory could not be created"
if grep -Fq -e SYNTHpsk17 -e SYNTHpw17 "$case_dir/stderr" "$case_dir/stdout"; then
    problem "output contains the value"
fi
finish

# docker stop sends TERM. Killed while templating, startup.sh removes its
# temporary directory, exits 1, and leaves all four files as they were. A stub
# awk, first on PATH, sends the TERM from inside the first replace_line.
new_case "TERM while templating"
mkdir "$case_dir/bin"
cat > "$case_dir/bin/awk" <<STUB
#!/bin/sh
: > '$case_dir/awk-ran'
kill -TERM "\$PPID"
exit 1
STUB
chmod +x "$case_dir/bin/awk"
saved_path=$PATH
PATH="$case_dir/bin:$PATH"
run_startup
PATH=$saved_path
# A busybox built with preferred applets runs its own awk, never the stub:
# nothing was signalled, so the case is skipped there rather than failed.
if [ -e "$case_dir/awk-ran" ]; then
    [ "$status" -eq 1 ] || problem "exit $status, expected 1"
    for file in ipsec.conf ipsec.secrets xl2tpd.conf options.l2tpd.client; do
        cmp -s "$case_dir/before/$file" "$case_dir/etc/$file" || problem "$file changed"
    done
    finish
else
    echo "skip $case_name (the shell under test runs a built-in awk, not the stub)"
fi

# A target the container cannot write, such as a read-only mount, fails the
# start instead of letting ipsec run on the old file. Root ignores the mode,
# so the case only means something for another user.
if [ "$(id -u)" -eq 0 ]; then
    echo "skip ipsec.secrets not writable (running as root)"
else
    new_case "ipsec.secrets not writable"
    chmod 444 "$case_dir/etc/ipsec.secrets"
    psk='SYNTHpsk14'
    run_startup
    [ "$status" -ne 0 ] || problem "exit 0, expected a failure"
    cmp -s "$case_dir/before/ipsec.secrets" "$case_dir/etc/ipsec.secrets" || problem "ipsec.secrets changed"
    [ -s "$case_dir/stderr" ] || problem "nothing on stderr"
    if grep -Fq SYNTHpsk14 "$case_dir/stderr" "$case_dir/stdout"; then
        problem "output contains the value"
    fi
    finish
fi

echo "test-startup.sh ($test_shell): $passed passed, $failed failed"
[ "$failed" -eq 0 ]
