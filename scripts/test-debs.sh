#!/usr/bin/env bash
# Smoke-test the built .debs in a clean $DIST container (the CI "test" job;
# locally: docker run --rm -v "$PWD:/php-build" -e PHP_BRANCH=8.2 \
#   -e DIST=bullseye debian:bullseye /php-build/scripts/test-debs.sh).
# Mirrors a real host: EOL dists point at archive.debian.org and get the
# Freexian ELTS repo (what add-repository.sh configures). Installs every
# produced package of the built branch, then verifies the runtime.
#
# Required env:
#   PHP_BRANCH   e.g. 8.2
#   DIST         target suite, e.g. bullseye
# Optional env:
#   DEBDIR       .deb dir (default: ./out)
#   APT_PROXY    apt-cacher-ng proxy (same semantics as build.sh)

set -euo pipefail

: "${PHP_BRANCH:?missing PHP_BRANCH}" "${DIST:?missing DIST}"
: "${DEBDIR:=$PWD/out}"
: "${APT_PROXY:=}"
export DEBIAN_FRONTEND=noninteractive

SCRIPTDIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(dirname "$SCRIPTDIR")

fail() { echo "TEST FAIL: $*" >&2; exit 1; }

shopt -s nullglob
# every package the build produced for this branch, plus the rebuilt
# php-common dependency. The php-defaults meta packages (php, php-cli,
# php-xml, ...) are excluded on purpose - they pull the default branch's
# packages, which are not part of this build.
debs=(
    "$DEBDIR"/php"${PHP_BRANCH}"_*.deb
    "$DEBDIR"/php"${PHP_BRANCH}"-*.deb
    "$DEBDIR"/libphp"${PHP_BRANCH}"-*.deb
    "$DEBDIR"/php-common_*.deb
)
[ ${#debs[@]} -gt 0 ] || fail "no .debs for php${PHP_BRANCH} in $DEBDIR"

fetch() { # url out
    local _
    for _ in 1 2 3 4 5; do
        curl -fsSL "$1" -o "$2" && return 0
        sleep 5
    done
    return 1
}

# --- apt environment ------------------------------------------------------
# EOL dists live on archive.debian.org; the emptied -updates/-backports
# suites 404 the whole update. Same mapping as build.sh.
case "$DIST" in
    buster)
        sed -i -e '/buster-updates/d' \
            -e 's|deb\.debian\.org/debian-security|archive.debian.org/debian-security|g' \
            -e 's|deb\.debian\.org/debian|archive.debian.org/debian|g' \
            -e 's|security\.debian\.org/debian-security|archive.debian.org/debian-security|g' \
            /etc/apt/sources.list
        ;;
    bullseye)
        sed -i -e '/bullseye-updates/d' -e '/bullseye-backports/d' \
            -e 's|deb\.debian\.org/debian-security|archive.debian.org/debian-security|g' \
            -e 's|deb\.debian\.org/debian|archive.debian.org/debian|g' \
            -e 's|security\.debian\.org/debian-security|archive.debian.org/debian-security|g' \
            /etc/apt/sources.list
        ;;
esac

apt-get update -qq
apt-get install -y --no-install-recommends ca-certificates curl gnupg xz-utils

# hosts get the Freexian ELTS repo via add-repository.sh - the test must
# resolve the same base-system deps the builds were linked against
install -m0755 -d /etc/apt/keyrings
case "$DIST" in
    buster|bullseye)
        fetch https://deb.freexian.com/extended-lts/archive-key.gpg \
            /etc/apt/keyrings/freexian-elts.gpg
        cat >/etc/apt/sources.list.d/freexian-elts.list <<EOF
deb [signed-by=/etc/apt/keyrings/freexian-elts.gpg] https://deb.freexian.com/extended-lts ${DIST}-lts main contrib non-free
EOF
        ;;
esac

# retry the flaky uplink + optional apt-cacher-ng proxy (same HTTPS///
# rewrite as build.sh so ELTS payloads cache too)
apt_conf=/etc/apt/apt.conf.d/99php-build-test.conf
echo 'Acquire::Retries "5";' >"$apt_conf"
if [ -n "$APT_PROXY" ]; then
    proxy_host=${APT_PROXY#*://}; proxy_host=${proxy_host%%[:/]*}
    {
        echo "Acquire::http::Proxy \"$APT_PROXY\";"
        echo "Acquire::http::Proxy::$proxy_host \"DIRECT\";"
    } >>"$apt_conf"
    for sf in /etc/apt/sources.list /etc/apt/sources.list.d/*.list \
            /etc/apt/sources.list.d/*.sources; do
        [ -f "$sf" ] || continue
        sed -i -e "s|https://|${APT_PROXY}/HTTPS///|g" "$sf"
    done
fi
apt-get update -qq

# --- install ---------------------------------------------------------------
echo ">>> installing ${#debs[@]} packages for php${PHP_BRANCH} on ${DIST}"
apt-get install -y --no-install-recommends "${debs[@]}"
dpkg --audit

# --- smoke tests -------------------------------------------------------------
command -v php >/dev/null || fail "no php binary on PATH"
php -v | grep -q "^PHP ${PHP_BRANCH}\." \
    || fail "php -v is not a ${PHP_BRANCH} build"

# the version carries the ~DIST marker the publisher's version_by_filename
# relies on - a deb missing it would land in the wrong repo suite
inst_ver=$(dpkg-query -W -f '${Version}' "php${PHP_BRANCH}-cli")
case "$inst_ver" in
    *"~${DIST}"*) ;;
    *) fail "php${PHP_BRANCH}-cli $inst_ver lacks the ~${DIST} marker";;
esac

# startup must be clean: a broken extension .so only prints a warning,
# php -m still exits 0
php -m >/tmp/mods.txt 2>/tmp/mods.err || fail "php -m failed"
if grep -qiE 'PHP (Warning|Fatal|Parse)' /tmp/mods.err /tmp/mods.txt; then
    cat /tmp/mods.err /tmp/mods.txt >&2
    fail "php reports startup errors"
fi

# every extension enabled in mods-available must actually load
tr '[:upper:]' '[:lower:]' </tmp/mods.txt | sed 's/^zend //' \
    | sort -u >/tmp/mods.norm
ext_fails=""
for ini in /etc/php/"${PHP_BRANCH}"/mods-available/*.ini; do
    [ -e "$ini" ] || continue
    ext=$(basename "$ini" .ini | sed 's/^[0-9]*-//' | tr '[:upper:]' '[:lower:]')
    grep -qx "$ext" /tmp/mods.norm || ext_fails="$ext_fails $ext"
done
[ -z "$ext_fails" ] \
    || fail "extensions in mods-available not loaded:$ext_fails"

# run real code
[ "$(php -r 'echo PHP_MAJOR_VERSION, ".", PHP_MINOR_VERSION;')" = "$PHP_BRANCH" ] \
    || fail "PHP_VERSION runtime mismatch"
[ "$(php -r 'echo json_encode(["ok"=>true]);')" = '{"ok":true}' ] \
    || fail "json_encode broken"
php -r 'exit(function_exists("openssl_random_pseudo_bytes") ? 0 : 1);' \
    || fail "openssl extension missing"
php --ini | grep -q "/etc/php/${PHP_BRANCH}/cli/php.ini" \
    || fail "cli not using /etc/php/${PHP_BRANCH} ini"

printf '<?php\necho "smoke-ok\\n";\n' >/tmp/smoke.php
php -l /tmp/smoke.php | grep -qi 'no syntax errors' || fail "php -l failed"
[ "$(php /tmp/smoke.php)" = "smoke-ok" ] || fail "php script execution failed"

# every installed SAPI binary must start and report the right version
for bin in "/usr/bin/php${PHP_BRANCH}" "/usr/bin/php-cgi${PHP_BRANCH}"; do
    [ -x "$bin" ] || continue
    "$bin" -v | grep -q "PHP ${PHP_BRANCH}\." \
        || fail "$(basename "$bin") -v unexpected"
done
if command -v "phpdbg${PHP_BRANCH}" >/dev/null; then
    [ "$("phpdbg${PHP_BRANCH}" -qrr /tmp/smoke.php)" = "smoke-ok" ] \
        || fail "phpdbg${PHP_BRANCH} run failed"
fi
# fpm: config test, then a real FastCGI request through the default pool
# (unix socket) via cgi-fcgi
if command -v "php-fpm${PHP_BRANCH}" >/dev/null; then
    "php-fpm${PHP_BRANCH}" -v | grep -q "PHP ${PHP_BRANCH}\." \
        || fail "php-fpm${PHP_BRANCH} version mismatch"
    "php-fpm${PHP_BRANCH}" -t 2>&1 | grep -qi 'test is successful' \
        || fail "php-fpm${PHP_BRANCH} config test failed"
    apt-get install -y --no-install-recommends libfcgi-bin >/dev/null
    mkdir -p /run/php
    printf '<?php echo "sapi-fpm-ok: " . php_sapi_name();\n' >/tmp/sapi.php
    "php-fpm${PHP_BRANCH}" --daemonize
    sock="/run/php/php${PHP_BRANCH}-fpm.sock"
    for _ in 1 2 3 4 5 6 7 8 9 10; do [ -S "$sock" ] && break; sleep 1; done
    [ -S "$sock" ] || fail "php-fpm socket $sock never appeared"
    fpm_out=$(SCRIPT_NAME=/sapi.php SCRIPT_FILENAME=/tmp/sapi.php \
        REQUEST_METHOD=GET cgi-fcgi -bind -connect "$sock") \
        || fail "fastcgi request to php-fpm failed"
    echo "$fpm_out" | grep -q 'sapi-fpm-ok: fpm-fcgi' \
        || fail "php-fpm did not serve the request correctly"
    kill "$(cat "/run/php/php${PHP_BRANCH}-fpm.pid" 2>/dev/null)" 2>/dev/null \
        || pkill -f "php-fpm${PHP_BRANCH}" || true
fi

# cgi: a real request (headers + body), not just -v
if [ -x "/usr/bin/php-cgi${PHP_BRANCH}" ]; then
    printf '<?php echo "sapi-cgi-ok: " . php_sapi_name();\n' >/tmp/sapi.php
    cgi_out=$(REDIRECT_STATUS=200 SCRIPT_FILENAME=/tmp/sapi.php \
        REQUEST_METHOD=GET "/usr/bin/php-cgi${PHP_BRANCH}") \
        || fail "php-cgi${PHP_BRANCH} request failed"
    echo "$cgi_out" | grep -q 'sapi-cgi-ok: cgi-fcgi' \
        || fail "php-cgi${PHP_BRANCH} did not serve the request correctly"
fi

# apache mod_php: module was installed from the built deb - start apache
# without systemd and fetch a real page through it
if dpkg-query -W "libapache2-mod-php${PHP_BRANCH}" >/dev/null 2>&1; then
    printf '<?php echo "sapi-apache-ok: " . php_sapi_name();\n' \
        >/var/www/html/sapi.php
    echo 'ServerName localhost' >/etc/apache2/conf-available/php-build-test.conf
    a2enconf php-build-test >/dev/null 2>&1 || true
    apache2ctl -M 2>/dev/null | grep -q "php${PHP_BRANCH%%.*}_module" \
        || fail "apache did not load the php${PHP_BRANCH} module"
    apache2ctl -k start
    ap_ok=""
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        ap_out=$(curl -fsS http://localhost/sapi.php 2>/dev/null) \
            && { ap_ok=1; break; }
        sleep 1
    done
    apache2ctl -k stop >/dev/null 2>&1 || true
    [ -n "$ap_ok" ] || fail "apache did not answer on :80"
    echo "$ap_out" | grep -q 'sapi-apache-ok: apache2handler' \
        || fail "apache mod_php served unexpected output: $ap_out"
fi

# --- upstream .phpt subset ----------------------------------------------------
# the build ships run-tests.php + a curated set of test dirs as
# php<branch>-tests.tar.xz - run them against the installed packages, so
# what gets verified is exactly what hosts install.
suite_tar="$DEBDIR/php${PHP_BRANCH}-tests.tar.xz"
if [ -f "$suite_tar" ]; then
    tdir=$(mktemp -d /tmp/phptests.XXXXXX)
    tar -xJf "$suite_tar" -C "$tdir"
    cd "$tdir"

    # sapi/cli/tests is shipped in the tar for php_cli_server.inc (the http
    # tests include it) but not run - its cli-server tests are too
    # environment-sensitive to be a useful signal
    dirs=""
    for d in Zend/tests tests ext/openssl/tests ext/json/tests \
            ext/pcre/tests ext/spl/tests ext/filter/tests \
            ext/hash/tests ext/standard/tests ext/dl_test/tests; do
        [ -d "$d" ] && dirs="$dirs $d"
    done
    [ -n "$dirs" ] || fail "tests tarball contains no test dirs"

    export TEST_PHP_EXECUTABLE="/usr/bin/php${PHP_BRANCH}"
    export TEST_PHP_CGI_EXECUTABLE="/usr/bin/php-cgi${PHP_BRANCH}"
    export TEST_PHPDBG_EXECUTABLE="/usr/bin/phpdbg${PHP_BRANCH}"
    export NO_INTERACTION=1 SKIP_ONLINE_TESTS=1 REPORT_EXIT_STATUS=1
    export HOME="$tdir"

    echo ">>> running upstream .phpt subset for php${PHP_BRANCH}:$dirs"

    # -j exists since 7.4; older branches get one run-tests per dir in
    # parallel instead (same idea as the build's per-variant loop).
    # NOTE: grep -q on a pipe exits early and SIGPIPEs run-tests.php, which
    # pipefail turns into rc=141 - capture help to a file instead.
    mkdir -p "$tdir/logs"
    suite_rc=0
    "$TEST_PHP_EXECUTABLE" run-tests.php -h >"$tdir/rt-help.txt" 2>&1 || true
    if grep -q 'j<workers>' "$tdir/rt-help.txt"; then
        timeout 3000 "$TEST_PHP_EXECUTABLE" run-tests.php -x \
            "-j$(nproc)" $dirs >"$tdir/logs/all.log" 2>&1 || suite_rc=$?
    else
        pids=""
        i=0
        for d in $dirs; do
            i=$((i+1))
            timeout 3000 "$TEST_PHP_EXECUTABLE" run-tests.php -x \
                "$d" >"$tdir/logs/$i.log" 2>&1 &
            pids="$pids $!"
        done
        for p in $pids; do wait "$p" || suite_rc=$?; done
        # keep the concat OUTSIDE logs/ - sed reads logs/*.log below and a
        # combined log in there would double-count every result line
        cat "$tdir/logs/"*.log >"$tdir/all.log"
    fi

    # -j mode emits ANSI colors and \r progress rewrites - normalize to
    # plain lines so per-test records (PASS/FAIL name [file]) parse
    sed -e 's/\x1b\[[0-9;]*[A-Za-z]//g' -e 's/\r/\n/g' \
        "$tdir/logs/"*.log >"$tdir/results.log" 2>/dev/null || true
    tail -n 40 "$tdir/results.log"
    cnt() { awk -v t="$1" '$1 == t {n++} END {print n+0}' "$tdir/results.log"; }
    echo ">>> phpt totals: $(cnt PASS) passed, $(cnt SKIP) skipped," \
        "$(cnt FAIL) failed, $(cnt BORK) borked, $(cnt WARN) warned," \
        "$(cnt XFAIL) expected-failed, $(cnt LEAK) leaked"

    # collect failing .phpt paths from per-test FAIL/BORK/LEAK lines AND
    # the summary blocks (both carry [path.phpt]; EXPECTED FAILED stays
    # out by name). BORKED paths are absolute - normalize via $tdir strip.
    {
        grep -hE '^(FAIL|BORK|LEAK) ' "$tdir/results.log" || true
        awk '
            /^=+$/                                   { insec=0; next }
            /^(FAILED|BORKED|LEAKED) TEST SUMMARY$/  { insec=1; next }
            insec' "$tdir/results.log"
    } | grep -oE '\[[^]]+\.phpt\]' | tr -d '[]' | sed "s|^${tdir}/||" \
        | sort -u >"$tdir/failed.txt" || true
    n_failed=$(wc -l <"$tdir/failed.txt")

    if [ "$suite_rc" -ne 0 ] && [ "$n_failed" -eq 0 ]; then
        tail -n 40 "$tdir/logs/all.log" "$tdir/all.log" >&2 2>/dev/null || true
        fail "test suite crashed or timed out (rc=$suite_rc)"
    fi

    # tolerated failures per branch (security backports are not release
    # tarballs - some tests legitimately fail there)
    : >"$tdir/expected.txt"
    exp_file="$ROOT/tests/expected-failures/php${PHP_BRANCH}.txt"
    if [ -f "$exp_file" ]; then
        sed -e 's/[[:space:]]*#.*//' -e '/^[[:space:]]*$/d' "$exp_file" \
            | sort -u >"$tdir/expected.txt"
    fi
    unexpected=$(comm -23 "$tdir/failed.txt" "$tdir/expected.txt")
    fixed=$(comm -13 "$tdir/failed.txt" "$tdir/expected.txt")

    [ -z "$fixed" ] || echo ">>> expected failures that now PASS (prune $exp_file):"$'\n'"$fixed"
    if [ -n "$unexpected" ]; then
        printf 'unexpected phpt failure: %s\n' $unexpected >&2
        fail "$n_failed failing tests ($(printf '%s\n' "$unexpected" | wc -l) unexpected) - see logs"
    fi
    [ "$n_failed" -eq 0 ] || echo ">>> all $n_failed failures are expected (listed in $exp_file)"
else
    echo ">>> no $suite_tar - skipping .phpt suite"
fi

echo ">>> all smoke tests passed for php${PHP_BRANCH} (${inst_ver}) on ${DIST}"
