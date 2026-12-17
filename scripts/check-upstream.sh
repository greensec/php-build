#!/usr/bin/env bash
# Compare latest upstream PHP releases against what our gh-pages repo serves.
# Exit 1 when any phpnet branch is behind or a required feed cannot be
# checked; security branches are informational only.
#
# OUTDATED_FILE receives one branch per line when the branch is behind in any
# dist AND the sury SRC_DIST source package already carries that php.net
# upstream version (therefore build.sh can actually produce it). SUMMARY_FILE
# receives key=value counts for CI orchestration.
#
# env: DISTS (space-separated, default: DIST or bullseye), DIST, REPO_URL,
#      SURY, SRC_DIST, OUTDATED_FILE, SUMMARY_FILE

set -uo pipefail
: "${DIST:=bullseye}"
: "${DISTS:=$DIST}"
: "${REPO_URL:=https://greensec.github.io/php-build/repo}"
: "${SURY:=https://packages.sury.org/php}"
: "${SRC_DIST:=bookworm}"
: "${OUTDATED_FILE:=}"
: "${SUMMARY_FILE:=}"

ROOT=$(cd "$(dirname "$0")/.." && pwd)
fail=0
error_count=0
behind_count=0
actionable_count=0
outdated=()

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

highest_pkg_version() {
    local pkg=$1 index_file=$2 ver best=""
    while read -r ver; do
        [ -n "$ver" ] || continue
        if [ -z "$best" ] || dpkg --compare-versions "$best" lt "$ver"; then
            best=$ver
        fi
    done < <(awk -v p="$pkg" \
        '$1 == "Package:" {hit = ($2 == p)} hit && $1 == "Version:" {print $2}' \
        "$index_file")
    printf '%s' "$best"
}

declare -A repo_index_ok=()
for dist in $DISTS; do
    if curl -fsSL --max-time 20 --retry 2 --retry-delay 2 -o "$tmpdir/Packages.$dist" \
        "$REPO_URL/dists/$dist/main/binary-amd64/Packages" 2>/dev/null; then
        repo_index_ok[$dist]=1
    else
        echo "WARN: unable to fetch repository package index for $dist" >&2
        error_count=$((error_count+1))
    fi
done

sources="$tmpdir/Sources"
sury_index_ok=0
if curl -fsSL --max-time 20 --retry 2 --retry-delay 2 \
    "$SURY/dists/$SRC_DIST/main/source/Sources.gz" 2>/dev/null \
    | zcat >"$sources"; then
    sury_index_ok=1
else
    echo "WARN: unable to fetch sury source index for $SRC_DIST" >&2
    error_count=$((error_count+1))
fi

printf '%-7s %-9s %-15s %-28s %-15s %s\n' \
    branch dist latest-upstream repo-version sury-source status
while read -r br type; do
    case "$br" in ''|\#*) continue;; esac
    [ "$type" = phpnet ] || continue

    # the php.net CDN serves this JSON endpoint from cache for ~a day; a
    # throwaway query param forces a fresh response or fresh releases
    # are invisible to the automation
    latest=$(curl -fsSL --max-time 15 --retry 2 --retry-delay 2 "https://www.php.net/releases/index.php?json&version=${br}&_cb=$$" \
        | grep -o '"version":"[0-9.]*"' | head -1 | cut -d'"' -f4)
    src_ver=""
    if [ "$sury_index_ok" = 1 ]; then
        src_ver=$(highest_pkg_version "php${br}" "$sources")
    fi
    src_up=""
    if [ -n "$src_ver" ]; then
        src_up=${src_ver#*:}
        src_up=${src_up%%-*}
    fi

    if [ -z "$latest" ]; then
        printf '%-7s %-9s %-15s %-28s %-15s %s\n' \
            "$br" - "(fetch failed)" none "${src_up:-none}" WARN
        error_count=$((error_count+1))
        fail=1
        continue
    fi

    buildable=0
    if [ "$sury_index_ok" = 1 ] && [ -n "$src_up" ] \
        && ! dpkg --compare-versions "$src_up" lt "$latest"; then
        buildable=1
    fi

    branch_behind=0
    for dist in $DISTS; do
        have=""
        if [ "${repo_index_ok[$dist]:-0}" = 1 ]; then
            have=$(highest_pkg_version "php${br}-cli" "$tmpdir/Packages.$dist")
        fi

        state=ok
        behind=0
        if [ "${repo_index_ok[$dist]:-0}" != 1 ]; then
            state=REPO-UNKNOWN
        elif [ -z "$have" ]; then
            state=MISSING
            behind=1
        elif dpkg --compare-versions "$have" lt "$latest"; then
            state=BEHIND
            behind=1
        fi

        if [ "$behind" = 1 ]; then
            branch_behind=1
            if [ "$buildable" = 1 ]; then
                state="$state/BUILDABLE"
            elif [ "$sury_index_ok" != 1 ] || [ -z "$src_up" ]; then
                state="$state/SRC-UNKNOWN"
            else
                state="$state/WAIT-SURY"
            fi
        fi

        printf '%-7s %-9s %-15s %-28s %-15s %s\n' \
            "$br" "$dist" "$latest" "${have:-none}" "${src_up:-none}" "$state"
    done

    if [ "$branch_behind" = 1 ]; then
        behind_count=$((behind_count+1))
        fail=1
        if [ "$buildable" = 1 ]; then
            actionable_count=$((actionable_count+1))
            outdated+=("$br")
        fi
    fi
done < "$ROOT/conf/branches.map"

if [ "$error_count" -gt 0 ]; then
    fail=1
fi

if [ -n "$OUTDATED_FILE" ]; then
    : >"$OUTDATED_FILE"
    for br in "${outdated[@]}"; do
        printf '%s\n' "$br" >>"$OUTDATED_FILE"
    done
fi

if [ -n "$SUMMARY_FILE" ]; then
    cat >"$SUMMARY_FILE" <<EOF
behind_count=$behind_count
actionable_count=$actionable_count
error_count=$error_count
EOF
fi

exit "$fail"
