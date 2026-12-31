#!/usr/bin/env bash
# Step 2 of 3 - execute TSan, for whichever trees the build kept. Needs a
# relaxed seccomp profile, which is the whole reason this step is not part of
# the docker build. README.md.
#
#   docker run --rm --security-opt seccomp=unconfined -v out:/qc-out IMG \
#       bash /etc/cq/tsan.sh
set -eu
. /etc/cq/stages.sh

# TSan dies under ASLR. Measured: 10/10 starts with setarch, 0-2/10 without.
# Probed once here because the BUILD needs the wrapper as much as the run does:
# a repo whose build executes an instrumented binary it just compiled dies the
# same way. Relaxed seccomp only PERMITS personality(ADDR_NO_RANDOMIZE) - it
# does not make TSan call it. Measured on a host with no seccomp confinement at
# all: replicon-codegen still aborted without setarch, and ran with it.
# Exported, not applied as a prefix: setarch execs a PROGRAM, so
# "setarch -R cq_build_thread" fails with "failed to execute" - the callee is a
# shell function. cq_build_thread applies it to its own cmake --build.
export CQ_RUNNER=""
setarch -R true 2>/dev/null && export CQ_RUNNER="setarch -R" || {
    echo "[cq] thread: cannot disable ASLR - this step needs --security-opt seccomp=unconfined" >&2
    exit 1; }

cq_run_thread() {          # cq_run_thread <tag> <reports-dir>
    local tag=$1 reports=$2
    local src; src="$(src_dir_for "$tag")"
    local b="$src/build-tsan-$tag" log
    [ -d "$b" ] || { echo "[cq] no TSan tree for $tag - skipping"; return 0; }
    mkdir -p "$reports"
    # The directory the tree was configured with, so both routes agree per ref.
    log="$(dirname "$reports")/san-thread-$tag.log"

    local runner="$CQ_RUNNER"

    if CQ_SRC="$src" repo_provides_targets; then
        $runner cmake --build "$b" --target cq_sanitize
    else
        export TSAN_OPTIONS="halt_on_error=0"
        run_tests "$b" "$log" "$runner"
        normalise_sanitizer_log "$log"
        report-converter -t tsan -o "$reports" "$log" || true
    fi
    # The tree's whole life is this step now, and nothing downstream reads it -
    # analyze.sh consumes $reports, not the build dir. Dropping it here caps the
    # step at ONE tree (7.3GB on vTrader) instead of two (9.9GB) and leaves
    # nothing behind, which matters because this is container-writable-layer
    # space, not an image layer that a prune would reclaim later.
    rm -rf "$b"
    echo "[cq] thread ($tag) done, tree removed -> $reports"
}

# The tree is BUILT here, not in the image. TSan calls
# personality(ADDR_NO_RANDOMIZE) on startup, which docker build's seccomp
# profile blocks and this step's relaxed profile permits - so a repo whose
# build EXECUTES something it just compiled (vTrader runs replicon-codegen to
# generate schema headers) could not build a thread tree during the image
# build at all. Building here also keeps two pruned trees (2.6GB each on
# vTrader) out of the image.
cq_build_thread target /etc/cq/skipfile.txt
cq_run_thread   target "$QC/reports"

# Same gate as the image's baseline step: without it a run that needs no
# baseline builds a tree it never uses - an hour on a large repo. $BASE_SRC
# only exists when that step ran.
if [ "${NEED_BASELINE:-0}" = 1 ] && [ -d "$BASE_SRC" ]; then
    cq_build_thread baseline /etc/cq/skipfile-baseline.txt
    cq_run_thread   baseline "$QC/baseline/reports"
else
    echo "[cq] thread: no baseline tree required"
fi
echo "[cq] tsan step complete -> $QC"
