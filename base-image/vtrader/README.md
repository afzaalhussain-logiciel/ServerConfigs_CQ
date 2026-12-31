# vtrader-cq-env — handover to DevOps

Build environment for the vTrader code-quality pipeline: the CQ toolchain plus
vTrader's 16 third-party dependencies. **Built and pushed by DevOps**; the
pipeline only pulls it.

The five internal LogicielServices libraries (liblogger, traderposition,
marketdataclient, risk, messageformat) are deliberately **not** in this image.
Each tracks a moving branch, so the version string stays put while the code
moves and a baked layer would serve stale code with nothing to show it. They are
built per run by `ci/cq-prepare.sh` in the vTrader repo.

## Build

```bash
DOCKER_BUILDKIT=1 docker build -f Dockerfile.base \
    --secret id=ssh_key,src=<deploy key with read access to LogicielServices> \
    --build-arg VTRADER_REF=CVTE-Sprint-56 \
    -t <registry>/vtrader-cq-env:<tag> .
```

Requires **BuildKit** — the file uses heredoc `RUN` and `--mount=type=secret`.

| Build arg | Default | Notes |
|---|---|---|
| `VTRADER_REF` | `CVTE-Sprint-56` | which copy of the install script to use |
| `BUILD_JOBS` | empty (= all cores) | set on a memory-limited builder |
| `ALMA_BASEURL` | empty (= dnf mirrorlist) | single-mirror pin, see below |

### The ssh secret is required

One credential covers everything: the image normalises `https://github.com/` to
ssh with `insteadOf`, so the same key reaches the vTrader clone and every
dependency. The key is read straight from the secret mount through
`GIT_SSH_COMMAND` — deliberately **no ssh-agent**. Agent forwarding needs a live
process on the host that does not survive a reboot, and when it dies the build
fails with `Permission denied (publickey)`, which reads as a deploy-key problem
and is not one. A secret mount never enters a layer or `docker history`.

### `BUILD_JOBS`

Leave empty on real build infrastructure. Set it (e.g. `2`) on a small or
memory-limited builder: the repo's script hardcodes `cmake --build . --parallel`
and `make -j$(nproc)`, neither of which takes a flag, so the layer shims `nproc`
and sets `CMAKE_BUILD_PARALLEL_LEVEL`/`MAKEFLAGS`. Both are removed before the
layer ends — the shipped image reports its real core count.

### `ALMA_BASEURL`

Leave empty normally. Set it only on a host whose resolver is `timeout:1
attempts:1` (a WSL default), where one dropped DNS packet fails a lookup and dnf
walks the whole mirror list before aborting the layer.

## Tagging and when to rebuild

`VTRADER_REF` decides which `scripts/install_ThirdPartyDepsForLinux.sh` is used,
and **that script is the single source of truth for every version** — the image
does not restate them.

**Pin `VTRADER_REF` to a SHA when the script changes.** On a branch name the
`RUN` line is byte-identical, Docker reuses the cached layer, and the "rebuilt"
image still holds the old libraries with nothing to indicate it.

`deps.lock` records what the image was built from. Before trusting a published
image, run:

```bash
./check-drift.sh /path/to/vTrader-64 CVTE-Sprint-56
```

It fails when the repo has moved on, so a version bump cannot pass unnoticed
against a stale image.

Whatever tag is published must be set as `base_image:` in the vTrader repo's
`cq.yaml` — the pipeline reads it from there.

## What the verify layer asserts

Fails the build rather than letting a missing dependency surface three stages
into a pipeline run:

- shared libs for ACE, wxWidgets, libxml2, TBB, g3log, zmq, hiredis, redis++
- `libfmt.a` separately — fmt builds **static**, the script passes no
  `BUILD_SHARED_LIBS`
- the quill headers (quill is **v12.0.0** on this branch, not the 1.7.3 the
  2026-11 draft assumed)
- `/third-party_dep/benchmark/build/{lib,third_party/googletest/...}` —
  `tests/CMakeLists.txt` hardcodes google-benchmark's **build tree** for GTest,
  *not* `/opt/logiciel`. Without it every test target fails to compile.
- `ACE_ROOT=/opt/logiciel` is set as ENV. `cmake/FindACE.cmake` searches it
  first and otherwise falls back to `/usr/local`, which holds an ACE built
  without SSL: 107 TUs then fail on a missing `ace/SSL` header while configure
  still reports success.
- all three sanitizers link

## Not covered by this image: `JOBS`

`BUILD_JOBS` above caps only the third-party build *inside this image*. Every
build that happens later — the vTrader analysis builds and the five internal
dependencies built by `ci/cq-prepare.sh` — is governed by the platform's
`JOBS` build-arg instead:

| Build | Capped by | Read at |
|---|---|---|
| third-party, in this image | `BUILD_JOBS` | base image build |
| internal deps (`cq-prepare.sh`) | `JOBS` | each pipeline run |
| vTrader analysis builds | `JOBS` | each pipeline run |

`JOBS` is exported into the image env by the cq-standard Dockerfile, so
`cq-prepare.sh` picks it up with nothing to wire — **one CI parameter governs
both**. Empty means every core.

**Decided: `JOBS` stays a build-arg in the job config for now**, and moves to a
visible job parameter later only if it proves necessary. The tradeoff to be
aware of is that a job rebuilt from scratch loses it silently, and on a
memory-limited builder the symptom is a dead host rather than an error — so on
WSL set it to 2 and leave it empty on real infrastructure.

Empty does **not** mean "one job per core". The 16 CMake dependencies build via
`cmake --build . --parallel` with no number, which on the Unix Makefiles
generator passes a bare `-j`, i.e. unlimited.

## Clang

Pinned to **21.1.8**, from the AlmaLinux 9.8 vault rather than the rolling
AppStream. `Modules/Replicon/codegen` is a clang-tooling program compiled
against Clang's C++ AST API, which is internal to LLVM and changes between
major versions:

| clang  | source                 | result                                        |
|--------|------------------------|-----------------------------------------------|
| 19.1.7 | 9.6 vault              | predates `llvm::RewriteBuffer` - no compile    |
| 20.1.8 | 9.7 vault              | untested                                      |
| 21.1.8 | 9.8 vault              | builds clean, 1m54s - **pinned**              |
| 22.1.8 | rolling AppStream      | `ASTContext::getEnumType()` removed - no compile |

Two traps, both hit in practice:

1. The original image asked for `clang` with no version and silently took
   22.1.8. Every tree - product, ASan, coverage, TSan - needs the generated
   schema headers, so the whole pipeline fails at codegen.
2. Pinning the install is not enough. The deps layer runs the repo's own
   `scripts/install_system_wide.sh`, whose `dnf install` upgraded straight back
   to 22.1.8 *after* the install-layer assertion had passed. Hence
   `dnf versionlock` and an assertion in the final layer.

`versionlock`, not `exclude`: an excluded package is invisible, so the repo's
`dnf install clang` would fail with "all matches were filtered out". A lock
leaves installs working and blocks only upgrades.

Only the repo is pinned, not the image - every other package stays on the
stream the rest of the Dockerfile was built against. `ALMA_BASEURL` rewrites
the stock repos only; the vault repo file is written in a later layer, so a
local mirror does not redirect it.

## Job control

The repo's dependency script builds two ways and no single knob caps both:

- `cmake --build . --parallel` (the 16 CMake deps). With no number this passes
  a **bare `-j`** to make - unlimited, not one per core. It overrides
  `CMAKE_BUILD_PARALLEL_LEVEL` and `MAKEFLAGS`. Measured: 37 concurrent
  compilers with `nproc` reporting 1. Only a number on the command line caps
  it, so the flag is rewritten in a throwaway copy of the script, behind a
  `grep` that aborts if the call changes shape.
- `make -j"$(nproc)"` (wxWidgets, ACE, libxml2). An explicit `-j` beats
  `MAKEFLAGS`, so the only way in is `nproc` itself - hence the shim.

`MAKEFLAGS` is a backstop for a bare `make` in a sub-build and overrides
neither of the above. Both the shim and the rewrite are removed afterwards; an
image left with a lying `nproc` is a trap for the next person.

## Third-party tree

`/third-party_dep` holds google-benchmark's build tree, which carries the
googletest it fetched via `-DBENCHMARK_DOWNLOAD_DEPENDENCIES=on`.

**This is now dead.** It existed because `tests/CMakeLists.txt` hardcoded
`${CMAKE_SOURCE_DIR}/../third-party_dep/benchmark/build/...`; on `cq-std` those
paths are `find_package(GTest)` / `find_package(benchmark)` against
`/opt/logiciel`. It is 31 MB and should be dropped at the next rebuild.
