#!/usr/bin/env bash
# deps.lock records what the base image was built from; the repo's install
# script decides what it actually builds. This fails when they diverge, so a
# version bump in the repo cannot pass unnoticed with a stale base image.
#
#   ./check-drift.sh <path-to-vTrader-64> [ref]
set -euo pipefail
REPO=${1:?usage: check-drift.sh <vTrader-64 path> [ref]}
REF=${2:-CVTE-Sprint-56}
LOCK=$(dirname "$0")/deps.lock

declare -A want
while IFS='=' read -r k v; do want[$k]=${v%%#*}; done < <(grep -E '^[A-Z0-9_]+=' "$LOCK" | tr -d ' ')

script=$(git -C "$REPO" show "$REF:scripts/install_ThirdPartyDepsForLinux.sh")
get() { printf '%s' "$script" | sed -nE "s/^$1=\"?([^\"]*)\"?.*/\1/p" | head -1; }

rc=0
check() {   # check <deps.lock key> <Branch_ var>
    local have; have=$(get "$2")
    [ -n "$have" ] || { echo "DRIFT: $2 not found in the script"; rc=1; return; }
    [ "$have" = "${want[$1]:-}" ] || { printf 'DRIFT: %-18s lock=%-40s script=%s\n' "$1" "${want[$1]:-<unset>}" "$have"; rc=1; }
}

check ONETBB Branch_OneTBB;             check GOOGLEBENCHMARK Branch_Googlebenchmark
check QUILL12 Branch_Quill12;           check FMT Branch_Fmt
check CLI Branch_Cli;                   check GOOGLETEST Branch_Googletest
check G3LOG Branch_G3Log;               check LIBZMQ Branch_libZMQ
check CPPZMQ Branch_CppZMQ;             check FLATBUFFERS Branch_FlatBuffers
check WXWIDGETS Branch_WxWidgets;       check ACE Branch_ACE
check LIBXML2 Branch_Libxml2;           check HIREDIS Branch_Hiredis
check REDISPLUSPLUS Branch_RedisPlusPlus; check RAPIDJSON Branch_RapidJSON
check LIBLOGGER Branch_LibLogger;       check TRADERPOSITION Branch_TraderPosition
check MARKETDATACLIENT Branch_MarketDataClient; check RISK Branch_Risk
check MESSAGEFORMATLIB Branch_MessageFormatLib

[ $rc -eq 0 ] && echo "deps.lock matches $REF - base image is current"
exit $rc
