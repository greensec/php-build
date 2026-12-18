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
apt-get install -y --no-install-recommends ca-certificates curl gnupg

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
if command -v "php-fpm${PHP_BRANCH}" >/dev/null; then
    "php-fpm${PHP_BRANCH}" -v | grep -q "PHP ${PHP_BRANCH}\." \
        || fail "php-fpm${PHP_BRANCH} version mismatch"
    "php-fpm${PHP_BRANCH}" -t 2>&1 | grep -qi 'test is successful' \
        || fail "php-fpm${PHP_BRANCH} config test failed"
fi

echo ">>> all smoke tests passed for php${PHP_BRANCH} (${inst_ver}) on ${DIST}"
