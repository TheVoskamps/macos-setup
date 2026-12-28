#!/usr/bin/env bash
#
# test-auto-rebase-lockfile-regen.sh
#
# Shipped byte-for-byte by this repo's converger (src/converge/files.ts's
# SCRIPTS) into the target repo at
# .github/scripts/test-auto-rebase-lockfile-regen.sh. It has NO
# placeholders.
#
# Self-test for .github/scripts/auto-rebase-lockfile-regen.sh. Builds
# throwaway git repos under a temp dir and FAKE `npm` and `pnpm`
# binaries (so no registry, no network) that simulate the states the
# regen script must distinguish:
#   - in-sync:    the replay (`npm ci` / `pnpm install --frozen-lockfile`)
#     exits 0.
#   - fixable desync: the replay exits non-zero with the lockfile-out-of-
#     sync signature, and the regen (`npm install --package-lock-only` /
#     `pnpm install --lockfile-only`) makes a subsequent replay pass.
#   - unfixable:  the replay fails with the desync signature, but even
#     after a regen it still fails (an unsatisfiable manifest); OR the
#     replay or the regen fails for a reason that is neither the desync
#     signature nor a registry or network failure; OR
#     the nearest `packageManager` pins a pnpm by something other than a
#     release version, with a malformed sha512 hash, or with one its
#     tarball does not match; OR no pnpm can be run and
#     no `packageManager` pins one; OR toolchain-versions.sh rejects the
#     root's pnpm pin or fails; OR one directory tracks both
#     package-lock.json and pnpm-lock.yaml; OR the lockfile is a symlink
#     in the checkout and its regenerated copy replays cleanly.
#   - unchecked:  the pinned pnpm cannot be installed, OR no dasel is on
#     PATH and installing one fails, OR the replay or the regen gets no
#     answer from the registry or the network, OR the regenerated lockfile
#     cannot be written into the checkout.
#
# Each fake keys its behavior off a sentinel string in its lockfile so
# each case is deterministic. The regen step writes a "fixed" sentinel
# into the lockfile so the post-regen replay observes the repaired
# state. The fake `pnpm` reports $FAKE_PNPM_VERSION as its version, fails
# every call as a missing pnpm would when that is empty, writes a warning
# to stderr on every call when $FAKE_PNPM_WARN is set, runs a
# .pnpmfile.cjs in its directory, and appends each call to a log with its
# directory and version, so a case can assert which commands ran, where,
# and with which pnpm. The fake `npm` logs each call too; its `pack`
# writes a fixed tarball, and its `install --global --prefix <dir>` of
# `pnpm@<version>` or that tarball writes a pnpm into <dir>/bin that runs
# the fake pnpm as <version>; both fail when $FAKE_NPM_INSTALL_FAILS is
# set. The fake `sudo` logs each call to $FAKE_SUDO_LOG and runs the
# command after its `--` as the current user, but for `chown`, which does
# nothing, or makes the file $FAKE_CHOWN_LOCKS names read-only when that is
# set, and the shell's `kill -9 -1` and `pgrep`, which do nothing and
# find no process; `pgrep` finds one when $FAKE_PGREP_FINDS is set. Every
# case runs with
# REGEN_USER set to a user no case creates, but one, which runs only on
# Linux with `useradd` and passwordless sudo, creates a real unprivileged
# user and runs the regen as it with the real `sudo`.
# The fakes reach the regen script by their directory, which also holds a
# link to the real `node`, being prepended to PATH and being the
# REGEN_TOOLCHAIN every case but (au), which also unsets it, and (ay) runs
# with; REGEN_WORK_DIR is a directory of the test's own. The fake npm and
# pnpm append the system directories to their PATH, since the regen script
# runs some npm and pnpm commands with REGEN_TOOLCHAIN, which holds no
# shell tools, as their whole PATH. The regen script's TOOLCHAIN_VERSIONS
# is the real toolchain-versions.sh beside this script, unless a case
# names another, which runs the dasel on PATH. Its INSTALL_DASEL is a fake
# that logs its call and fails, unless a case names another; the cases
# with no dasel on PATH run under a PATH in which every directory holding
# a dasel is replaced by one holding everything else it holds, and a fake
# installer links the real dasel into an empty directory on that PATH.
#
# Cases:
#   (a) lockfile already in sync          -> exit 3 (nothing to do)
#   (b) fixable lockfile-only desync       -> exit 0, lockfile rewritten
#   (c) desync that regen cannot fix       -> exit 1 (unfixable)
#   (d) the registry says a locked package -> exit 1 (unfixable)
#       does not exist
#   (e) no lockfiles at all                -> exit 3 (nothing to do)
#   (f) two manifests: one fixable, one    -> exit 1 (any unfixable =>
#       unfixable                              nothing to commit)
#   (g) pnpm lockfile already in sync      -> exit 3
#   (h) fixable pnpm desync                -> exit 0, lockfile rewritten
#   (i) as (d), for pnpm                   -> exit 1
#   (j) pnpm desync that regen cannot fix  -> exit 1
#   (k) fixable npm + unfixable pnpm       -> exit 1
#   (l) one directory tracking both        -> exit 1, neither rewritten
#       package-lock.json and pnpm-lock.yaml
#   (m) packageManager pins another pnpm   -> exit 0, the pinned pnpm is
#                                              installed and runs the
#                                              replay and the regen
#   (n) desynced lockfiles only under      -> exit 3, neither rewritten
#       .build/
#   (o) packageManager pins the installed  -> exit 3 (the +<integrity>
#       pnpm, with an integrity hash           suffix is not part of the
#                                              version)
#   (p) only the root package.json pins    -> exit 3, the nested lockfile
#       pnpm, and another version              is replayed with the
#                                              root's pin
#   (q) a nearer package.json pins the     -> exit 3 (the nearest pin
#       installed pnpm, the root another       wins)
#   (r) no pnpm can be run, and no         -> exit 1, error names the
#       packageManager pins one                lockfile and says to pin
#                                              pnpm, no pnpm installed
#   (s) the pinned pnpm cannot be          -> exit 5, error names the
#       installed                              lockfile and the pinned
#                                              version, no pnpm install
#   (t) packageManager pins pnpm by a      -> exit 1, nothing installed,
#       spec that is not a release             no pnpm install
#   (u) pnpm warns on stderr               -> exit 3 (the warning is not
#                                              part of the version)
#   (v) no pnpm can be run, and            -> exit 0, the pinned pnpm is
#       packageManager pins one                installed and runs the
#                                              replay and the regen
#   (w) desynced files whose names only    -> exit 3, neither rewritten,
#       end in a lockfile name                 no npm or pnpm run
#   (x) desynced lockfiles under           -> exit 3, neither rewritten,
#       node_modules/ and cdk.out/ at          no npm or pnpm run
#       paths git quotes
#   (y) fixable desyncs at paths git       -> exit 0, both rewritten
#       quotes, outside the excluded trees
#   (z) the root's packageManager is       -> exit 0, replayed and
#       pnpm@latest, and its devEngines        regenerated with the root's
#       pins the installed pnpm                pnpm, nothing installed
#   (aa) the root package.json pins a      -> exit 0, the pinned pnpm is
#       pnpm other than the installed one      installed and runs the
#                                              root lockfile's replay and
#                                              regen
#   (ab) no pnpm can be run, and the root  -> exit 0, the pinned pnpm is
#       package.json pins one                  installed and runs the
#                                              replay and the regen
#   (ac) toolchain-versions.sh rejects     -> exit 1, error names the
#       the root's pnpm pin                    root package.json, no pnpm
#                                              installed or run
#   (ad) toolchain-versions.sh fails       -> exit 1, error names the
#                                              root package.json, no pnpm
#                                              installed or run
#   (ae) TOOLCHAIN_VERSIONS is unset       -> exit 2
#   (af) npm lockfiles only, and           -> exit 0, the failing script
#       toolchain-versions.sh fails            never ran
#   (ag) no dasel on PATH, and the root    -> exit 0, dasel is installed,
#       package.json pins a pnpm other         then the pinned pnpm, which
#       than the installed one                 runs the replay and the
#                                              regen
#   (ah) as (ag), with dasel already       -> exit 0, no dasel installed
#       installed by (ag)
#   (ai) no dasel on PATH, and installing  -> exit 5, error says dasel
#       it fails                               could not be installed, no
#                                              pnpm installed or run
#   (aj) no dasel on PATH, npm lockfiles   -> exit 0, no dasel installed
#       only
#   (ak) INSTALL_DASEL is unset            -> exit 2
#   (al) packageManager pins another pnpm  -> exit 0, the packed tarball
#       with a sha512 hash its tarball         is installed and runs the
#       matches                                replay and the regen
#   (am) as (al), with a hash the tarball  -> exit 1, error names the
#       does not match                         lockfile, the version and
#                                              the mismatch, no pnpm
#                                              installed or run
#   (an) a .pnpmfile.cjs writes git hooks  -> exit 0, no runner file
#       and GITHUB_ENV, GITHUB_PATH and        gains a line, and no hook
#       GITHUB_OUTPUT                          runs in the regen or in git
#                                              commands passing
#                                              core.hooksPath=/dev/null
#   (ao) a .pnpmfile.cjs adds a            -> exit 0, .git/config holds
#       core.fsmonitor and a                   its pre-regen bytes, and
#       url.*.insteadOf to the checkout's      the fsmonitor command never
#       .git/config                            runs
#   (ap) the root package.json pins        -> exit 0, the packed tarball
#       another pnpm with a sha512 hash        is installed and runs the
#       its tarball matches                    replay and the regen
#   (aq) as (ap), with a hash the tarball  -> exit 1, error names each
#       does not match                         lockfile under the root
#                                              pin and the mismatch, no
#                                              pnpm installed or run
#   (ar) a .pnpmfile.cjs adds a            -> exit 0, and the fsmonitor
#       core.fsmonitor to ~/.gitconfig         command never runs in a
#                                              second regen or in git
#                                              commands ignoring the user
#                                              and system git config
#   (as) packageManager pins pnpm with     -> exit 1, error names the
#       an empty or non-hex sha512 hash        lockfile, nothing installed,
#                                              no pnpm install
#   (at) packageManager pins a version     -> exit 1, nothing fetched or
#       with a leading zero                    installed, no pnpm install
#   (au) REGEN_USER, REGEN_TOOLCHAIN or    -> exit 2, no npm or pnpm ran
#       REGEN_WORK_DIR is unset
#   (av) every npm and pnpm command runs   -> exit 0, the tree is handed
#       through sudo as REGEN_USER, with       to REGEN_USER, and its
#       REGEN_TOOLCHAIN, /usr/bin and          processes are killed
#       /bin as its PATH
#   (aw) a process REGEN_USER owns         -> exit 4
#       survives being killed
#   (ax) the checkout's git config cannot  -> exit 4
#       be written back
#   (ay) on Linux with useradd and         -> exit 0, and the pnpmfile's
#       passwordless sudo, a .pnpmfile.cjs     sudo, its writes to PATH,
#       run as a real unprivileged user        the checkout, the toolchain,
#       runs sudo, writes to its PATH, the     RUNNER_TEMP and the runner's
#       checkout, the toolchain,               files all fail, and its
#       RUNNER_TEMP and the runner's files     background process is
#       by their real path, and starts a       killed before the regen
#       background process                     exits
#   (az) the pinned pnpm cannot be         -> exit 5, though the other
#       installed, and another lockfile        lockfile is regenerated
#       is a fixable desync
#   (ba) as (az), and a third lockfile is  -> exit 1
#       unfixable
#   (bb) the pinned pnpm cannot be         -> exit 5
#       installed, by its sha512-pinned
#       tarball
#   (bc) no dasel can be installed, and    -> exit 1
#       another lockfile is unfixable
#   (bf) npm's or pnpm's replay gets no    -> exit 5, no regen run
#       answer from the registry or the
#       network, in each form they print
#   (bg) npm's or pnpm's replay fails on   -> exit 1
#       a definite answer, or logs a
#       retried network failure first
#   (bh) as (bf), for the regen of a       -> exit 5, not rewritten
#       desynced lockfile
#   (bi) as (bg), for the regen            -> exit 1
#   (bj) as (bf), for the replay of the    -> exit 5, not rewritten
#       regenerated lockfile
#   (bk) as (bf), and another lockfile is  -> exit 1
#       unfixable
#   (bl) the regenerated lockfile cannot   -> exit 5, not rewritten
#       be written into the checkout
#   (bn) a desynced lockfile is a symlink  -> exit 1, its target not
#       in the checkout                        rewritten
#
# Exit codes:
#   0 -- all cases pass
#   1 -- any case fails

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REGEN="$SCRIPT_DIR/auto-rebase-lockfile-regen.sh"

if [ ! -f "$REGEN" ]; then
  echo "FAIL: regen script not found at $REGEN" >&2
  exit 1
fi
TOOLCHAIN_VERSIONS="$SCRIPT_DIR/toolchain-versions.sh"
if [ ! -f "$TOOLCHAIN_VERSIONS" ]; then
  echo "FAIL: toolchain-versions.sh not found at $TOOLCHAIN_VERSIONS" >&2
  exit 1
fi
export TOOLCHAIN_VERSIONS

TMP=$(mktemp -d 2>/dev/null || mktemp -d -t auto-rebase-lockfile-regen)
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0

git_init_repo() {
  local dir="$1"
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  git -C "$dir" config user.email "test@example.com"
  git -C "$dir" config user.name "Test User"
  git -C "$dir" config commit.gpgsign false
}

# Create and track a manifest dir with a package.json and a
# package-lock.json carrying a sentinel that the fake npm reads.
make_manifest() {
  local repo="$1" subdir="$2" sentinel="$3"
  local dir="$repo/$subdir"
  mkdir -p "$dir"
  printf '{ "name": "x", "version": "1.0.0" }\n' > "$dir/package.json"
  printf '{ "lockfileVersion": 3, "sentinel": "%s" }\n' "$sentinel" \
    > "$dir/package-lock.json"
  git -C "$repo" add "$subdir/package.json" "$subdir/package-lock.json"
  git -C "$repo" commit -q -m "add $subdir manifest"
}

# Write a fake `npm` into $1/bin. The fake appends `<cwd> npm <args>` to
# $FAKE_CALL_LOG. Its `pack pnpm@<version>` writes
# ./pnpm-<version>.tgz holding `fake pnpm <version> tarball`,
# with no newline. Its `install --global --prefix <dir> <spec>`, where <spec>
# is `pnpm@<version>` or `./pnpm-<version>.tgz`, writes into <dir>/bin a
# pnpm that runs the fake pnpm as <version>. Both fail when
# $FAKE_NPM_INSTALL_FAILS is set. Any other call reads the
# sentinel in ./package-lock.json:
#   sentinel=insync      -> `npm ci` succeeds.
#   sentinel=desync      -> `npm ci` fails with the out-of-sync signature;
#                           `npm install --package-lock-only` rewrites the
#                           sentinel to `fixed` so the next `npm ci` passes.
#   sentinel=fixed       -> `npm ci` succeeds.
#   sentinel=hard-desync -> `npm ci` fails with the signature; regen
#                           rewrites to `still-broken`.
#   sentinel=still-broken-> `npm ci` fails with the signature (regen did
#                           not help -> unfixable).
#   sentinel=replay-fails -> `npm ci` fails printing $FAKE_FAILURE.
#   sentinel=regen-fails -> `npm ci` fails with the signature; regen fails
#                           printing $FAKE_FAILURE.
#   sentinel=regen-then-replay-fails -> `npm ci` fails with the signature;
#                           regen rewrites to `replay-fails`.
make_fake_npm() {
  local root="$1"
  local bindir="$root/bin"
  mkdir -p "$bindir"
  cat > "$bindir/npm" <<'FAKE'
#!/bin/bash
set -u
PATH="$PATH:/usr/bin:/bin"
echo "$PWD npm $*" >> "$FAKE_CALL_LOG"

# `npm pack pnpm@<version>`
if [ "${1:-}" = "pack" ]; then
  if [ -n "${FAKE_NPM_INSTALL_FAILS:-}" ]; then
    echo "npm error code E404" >&2
    exit 1
  fi
  version="${2#pnpm@}"
  printf 'fake pnpm %s tarball' "$version" > "pnpm-$version.tgz"
  exit 0
fi

# `npm install --global --prefix <dir> <spec> --ignore-scripts`
if [ "${1:-}" = "install" ] && [ "${2:-}" = "--global" ]; then
  if [ -n "${FAKE_NPM_INSTALL_FAILS:-}" ]; then
    echo "npm error code E404" >&2
    exit 1
  fi
  case "$5" in
    pnpm@*) version="${5#pnpm@}" ;;
    *)
      version="${5#./pnpm-}"
      version="${version%.tgz}"
      ;;
  esac
  mkdir -p "$4/bin"
  printf "#!/bin/bash\nFAKE_PNPM_VERSION='%s' exec '%s' \"\$@\"\n" \
    "$version" "$(dirname "$0")/pnpm" > "$4/bin/pnpm"
  chmod +x "$4/bin/pnpm"
  exit 0
fi

sentinel=""
if [ -f package-lock.json ]; then
  sentinel="$(sed -n 's/.*"sentinel": "\([^"]*\)".*/\1/p' package-lock.json)"
fi

# `npm ci --ignore-scripts`
if [ "${1:-}" = "ci" ]; then
  case "$sentinel" in
    insync|fixed)
      echo "added 1 package, and audited 2 packages"
      exit 0
      ;;
    replay-fails)
      printf '%s\n' "$FAKE_FAILURE" >&2
      exit 1
      ;;
    *)
      # Every other sentinel: out-of-sync signature.
      echo "npm error code EUSAGE" >&2
      echo "npm error \`npm ci\` can only install packages when your package.json and package-lock.json or npm-shrinkwrap.json are in sync." >&2
      echo "npm error Missing: left-pad@1.3.0 from lock file" >&2
      exit 1
      ;;
  esac
fi

# `npm install --package-lock-only --ignore-scripts`
if [ "${1:-}" = "install" ]; then
  case "$sentinel" in
    desync)
      printf '{ "lockfileVersion": 3, "sentinel": "fixed" }\n' > package-lock.json
      ;;
    hard-desync)
      printf '{ "lockfileVersion": 3, "sentinel": "still-broken" }\n' > package-lock.json
      ;;
    regen-fails)
      printf '%s\n' "$FAKE_FAILURE" >&2
      exit 1
      ;;
    regen-then-replay-fails)
      printf '{ "lockfileVersion": 3, "sentinel": "replay-fails" }\n' > package-lock.json
      ;;
    *)
      : # leave the lockfile as-is
      ;;
  esac
  echo "up to date, audited 2 packages"
  exit 0
fi

echo "fake npm: unhandled args: $*" >&2
exit 99
FAKE
  chmod +x "$bindir/npm"
}

# Create and track a manifest dir with a package.json and a
# pnpm-lock.yaml carrying a sentinel that the fake pnpm reads. A fourth
# argument becomes the package.json's `packageManager` field.
make_pnpm_manifest() {
  local repo="$1" subdir="$2" sentinel="$3" package_manager="${4:-}"
  local dir="$repo/$subdir"
  mkdir -p "$dir"
  if [ -n "$package_manager" ]; then
    printf '{ "name": "x", "version": "1.0.0", "packageManager": "%s" }\n' \
      "$package_manager" > "$dir/package.json"
  else
    printf '{ "name": "x", "version": "1.0.0" }\n' > "$dir/package.json"
  fi
  printf "lockfileVersion: '9.0'\nsentinel: %s\n" "$sentinel" \
    > "$dir/pnpm-lock.yaml"
  git -C "$repo" add "$subdir/package.json" "$subdir/pnpm-lock.yaml"
  git -C "$repo" commit -q -m "add $subdir pnpm manifest"
}

# Write a fake `pnpm` into $1/bin. The fake appends
# `<cwd> pnpm <args> (version <version>)` to $FAKE_CALL_LOG, writes
# a warning to stderr when $FAKE_PNPM_WARN is set, and runs
# ./.pnpmfile.cjs with node, as pnpm loads it, when there is one. When
# $FAKE_PNPM_VERSION is empty it then fails every call with exit 127, as
# a missing pnpm would. Otherwise it prints $FAKE_PNPM_VERSION for
# `--version`, and reads the sentinel in ./pnpm-lock.yaml with the same
# meanings as the fake npm's, where the out-of-sync signature is the
# ERR_PNPM_OUTDATED_LOCKFILE code.
make_fake_pnpm() {
  local root="$1"
  local bindir="$root/bin"
  mkdir -p "$bindir"
  cat > "$bindir/pnpm" <<'FAKE'
#!/bin/bash
set -u
PATH="$PATH:/usr/bin:/bin"
echo "$PWD pnpm $* (version $FAKE_PNPM_VERSION)" >> "$FAKE_CALL_LOG"
if [ -n "${FAKE_PNPM_WARN:-}" ]; then
  echo "(node:1234) ExperimentalWarning: a warning on stderr" >&2
fi
if [ -z "$FAKE_PNPM_VERSION" ]; then
  echo "pnpm: command not found" >&2
  exit 127
fi
if [ "${1:-}" = "--version" ]; then
  echo "$FAKE_PNPM_VERSION"
  exit 0
fi
if [ -f .pnpmfile.cjs ]; then
  node .pnpmfile.cjs
fi
sentinel=""
if [ -f pnpm-lock.yaml ]; then
  sentinel="$(sed -n 's/^sentinel: *//p' pnpm-lock.yaml)"
fi

# `pnpm install --frozen-lockfile --ignore-scripts`
if [ "${1:-}" = "install" ] && [ "${2:-}" = "--frozen-lockfile" ]; then
  case "$sentinel" in
    insync|fixed)
      echo "Lockfile is up to date, resolution step is skipped"
      exit 0
      ;;
    replay-fails)
      printf '%s\n' "$FAKE_FAILURE" >&2
      exit 1
      ;;
    *)
      echo " ERR_PNPM_OUTDATED_LOCKFILE  Cannot install with \"frozen-lockfile\" because pnpm-lock.yaml is not up to date with package.json" >&2
      exit 1
      ;;
  esac
fi

# `pnpm install --lockfile-only --ignore-scripts`
if [ "${1:-}" = "install" ] && [ "${2:-}" = "--lockfile-only" ]; then
  case "$sentinel" in
    desync)
      printf "lockfileVersion: '9.0'\nsentinel: fixed\n" > pnpm-lock.yaml
      ;;
    hard-desync)
      printf "lockfileVersion: '9.0'\nsentinel: still-broken\n" > pnpm-lock.yaml
      ;;
    regen-fails)
      printf '%s\n' "$FAKE_FAILURE" >&2
      exit 1
      ;;
    regen-then-replay-fails)
      printf "lockfileVersion: '9.0'\nsentinel: replay-fails\n" > pnpm-lock.yaml
      ;;
    *)
      : # leave the lockfile as-is
      ;;
  esac
  echo "Done"
  exit 0
fi

echo "fake pnpm: unhandled args: $*" >&2
exit 99
FAKE
  chmod +x "$bindir/pnpm"
}

# Write a fake `sudo` into $1/bin. The fake appends `sudo <args>` to
# $FAKE_SUDO_LOG and drops its options up to the first `--`. `chown` then
# does nothing and succeeds, but for making the file $FAKE_CHOWN_LOCKS
# names, when set, read-only: the regen script calls it once it has copied
# the tracked tree, so the copy stays writable and a checkout's lockfile
# does not. The shell's `kill -9 -1` does nothing and
# fails, as a kill of no process does; `pgrep -c` counts no process, or
# one when $FAKE_PGREP_FINDS is set, and fails printing no count, as a
# failed sudo does, when $FAKE_PGREP_FAILS is set. Any other command runs
# as the current user.
make_fake_sudo() {
  local root="$1"
  local bindir="$root/bin"
  mkdir -p "$bindir"
  cat > "$bindir/sudo" <<'FAKE'
#!/usr/bin/env bash
echo "sudo $*" >> "$FAKE_SUDO_LOG"
while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
  shift
done
shift
if [ "$*" = "/bin/sh -c kill -9 -1" ]; then
  exit 1
fi
case "${1:-}" in
  chown)
    [ -n "${FAKE_CHOWN_LOCKS:-}" ] && chmod 444 "$FAKE_CHOWN_LOCKS"
    exit 0
    ;;
  pgrep)
    [ -n "${FAKE_PGREP_FAILS:-}" ] && exit 1
    [ -n "${FAKE_PGREP_FINDS:-}" ] && { echo 1; exit 0; }
    echo 0
    exit 1
    ;;
esac
exec "$@"
FAKE
  chmod +x "$bindir/sudo"
}

# What a fake npm or pnpm prints when its sentinel makes it fail with a
# failure of the case's choosing.
FAKE_FAILURE=""
export FAKE_FAILURE
NPM_404="npm error code E404
npm error 404 Not Found - GET https://registry.example.invalid/left-pad"
PNPM_404=" ERR_PNPM_FETCH_404  GET https://registry.example.invalid/left-pad: Not Found - 404"

# Output of the most recent run_case, for cases that assert on it.
LAST_OUT=""

# run_case <name> <expected exit> <repo>: run the regen script in <repo>
# with the fakes' directory first on PATH, so its `npm`, `pnpm` and
# `sudo` resolve to the fakes.
run_case() {
  local name="$1" expected_exit="$2" repo="$3"
  local actual
  : > "$FAKE_CALL_LOG"
  : > "$FAKE_SUDO_LOG"
  set +e
  LAST_OUT=$( cd "$repo" && PATH="$FAKE_BIN:$PATH" bash "$REGEN" 2>&1 )
  actual=$?
  set -e
  if [ "$actual" = "$expected_exit" ]; then
    pass=$((pass + 1))
    echo "PASS [$name] (exit $actual)"
  else
    fail=$((fail + 1))
    echo "FAIL [$name] expected exit $expected_exit, got $actual"
    echo "----- regen output -----"
    echo "$LAST_OUT"
    echo "------------------------"
  fi
}

# check <name> <command…>: count a PASS when the command succeeds.
check() {
  local name="$1"
  shift
  if "$@"; then
    pass=$((pass + 1)); echo "PASS [$name]"
  else
    fail=$((fail + 1)); echo "FAIL [$name]"
    echo "----- regen output -----"
    echo "$LAST_OUT"
    echo "------------------------"
  fi
}

# check_lacks <name> <pattern> <file>: count a PASS when no line of <file>
# matches <pattern>.
check_lacks() {
  local name="$1" pattern="$2" file="$3"
  if grep -q -- "$pattern" "$file"; then
    check "$name" false
  else
    check "$name" true
  fi
}

# check_outside <name> <repo>: count a PASS when no npm or pnpm call in
# the log ran in <repo> or below it.
check_outside() {
  local name="$1" repo="$2" line inside=false
  while IFS= read -r line; do
    case "$line" in
      "$repo "* | "$repo/"*) inside=true ;;
    esac
  done < "$FAKE_CALL_LOG"
  if [ "$inside" = true ]; then
    check "$name" false
  else
    check "$name" true
  fi
}

# The directory of the regen script's copy of the tracked tree, as an ERE
# matching it at the start of a call-log line.
TREE_ERE='[^ ]*/lockfile-regen\.[^/ ]+/tree'

# The arguments that pin the config files of every npm call the regen
# script makes as its own user, as an ERE.
PINNED_CONFIG_ERE='--userconfig [^ ]+ --globalconfig [^ ]+/no-global-npmrc'

FAKE_CALL_LOG="$TMP/fake-calls.log"
FAKE_SUDO_LOG="$TMP/fake-sudo.log"
export FAKE_CALL_LOG FAKE_SUDO_LOG
FAKE_PNPM_VERSION="10.4.1"
export FAKE_PNPM_VERSION
FAKE_BIN="$TMP/fake/bin"
make_fake_npm "$TMP/fake"
make_fake_pnpm "$TMP/fake"
make_fake_sudo "$TMP/fake"
REAL_NODE="$(node -p process.execPath)"
ln -s "$REAL_NODE" "$FAKE_BIN/node"
REGEN_USER="fake-regen-user"
REGEN_TOOLCHAIN="$FAKE_BIN"
REGEN_WORK_DIR="$TMP/regen-work"
mkdir "$REGEN_WORK_DIR"
export REGEN_USER REGEN_TOOLCHAIN REGEN_WORK_DIR

# The dasel installer every case runs under but those naming another: it
# logs its call and fails, so a case with dasel on PATH shows it never ran.
INSTALL_DASEL="$TMP/failing-install-dasel.sh"
printf '%s\n' "echo install-dasel >> \"\$FAKE_CALL_LOG\"" \
  'echo "install-dasel: error: the download failed" >&2' 'exit 1' \
  > "$INSTALL_DASEL"
export INSTALL_DASEL

# ---------------------------------------------------------------
# Case (a): lockfile already in sync -> exit 3
# ---------------------------------------------------------------
REPO_A="$TMP/case-a"
git_init_repo "$REPO_A"
make_manifest "$REPO_A" "apps/frontend" "insync"
run_case "a: already in sync" 3 "$REPO_A"

# ---------------------------------------------------------------
# Case (b): fixable lockfile-only desync -> exit 0, lockfile rewritten
# ---------------------------------------------------------------
REPO_B="$TMP/case-b"
git_init_repo "$REPO_B"
make_manifest "$REPO_B" "apps/frontend" "desync"
run_case "b: fixable desync" 0 "$REPO_B"
if grep -q '"sentinel": "fixed"' "$REPO_B/apps/frontend/package-lock.json"; then
  pass=$((pass + 1)); echo "PASS [b: lockfile actually rewritten]"
else
  fail=$((fail + 1)); echo "FAIL [b: lockfile not rewritten to fixed state]"
fi

# ---------------------------------------------------------------
# Case (c): desync that regen cannot fix -> exit 1 (unfixable)
# ---------------------------------------------------------------
REPO_C="$TMP/case-c"
git_init_repo "$REPO_C"
make_manifest "$REPO_C" "apps/frontend" "hard-desync"
run_case "c: regen cannot fix" 1 "$REPO_C"

# ---------------------------------------------------------------
# Case (d): the registry says a locked package does not exist, which is
# not the desync signature -> exit 1 (unfixable)
# ---------------------------------------------------------------
REPO_D="$TMP/case-d"
git_init_repo "$REPO_D"
make_manifest "$REPO_D" "apps/frontend" "replay-fails"
FAKE_FAILURE="$NPM_404" run_case "d: non-desync gate failure" 1 "$REPO_D"

# ---------------------------------------------------------------
# Case (e): no lockfiles at all -> exit 3
# ---------------------------------------------------------------
REPO_E="$TMP/case-e"
git_init_repo "$REPO_E"
echo "readme" > "$REPO_E/README.md"
git -C "$REPO_E" add README.md
git -C "$REPO_E" commit -q -m "no manifests"
run_case "e: no lockfiles" 3 "$REPO_E"

# ---------------------------------------------------------------
# Case (f): one fixable + one unfixable -> exit 1 (any unfixable wins)
# ---------------------------------------------------------------
REPO_F="$TMP/case-f"
git_init_repo "$REPO_F"
make_manifest "$REPO_F" "apps/frontend" "desync"
make_manifest "$REPO_F" "apps/backend" "hard-desync"
run_case "f: mixed fixable + unfixable" 1 "$REPO_F"

# ---------------------------------------------------------------
# Case (g): pnpm lockfile already in sync -> exit 3
# ---------------------------------------------------------------
REPO_G="$TMP/case-g"
git_init_repo "$REPO_G"
make_pnpm_manifest "$REPO_G" "." "insync"
run_case "g: pnpm already in sync" 3 "$REPO_G"
check "g: the frozen-lockfile replay ran, ignoring scripts and not the pnpmfile" \
  grep -qF "pnpm install --frozen-lockfile --ignore-scripts (version" "$FAKE_CALL_LOG"
check_lacks "g: no pnpm call skipped the pnpmfile" '--ignore-pnpmfile' "$FAKE_CALL_LOG"
check_lacks "g: no pnpm was installed" ' npm install --global' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (h): fixable pnpm desync -> exit 0, lockfile rewritten
# ---------------------------------------------------------------
REPO_H="$TMP/case-h"
git_init_repo "$REPO_H"
make_pnpm_manifest "$REPO_H" "apps/web" "desync"
run_case "h: fixable pnpm desync" 0 "$REPO_H"
check "h: pnpm lockfile actually rewritten" \
  grep -q '^sentinel: fixed$' "$REPO_H/apps/web/pnpm-lock.yaml"
check "h: the regen ignored scripts and not the pnpmfile" \
  grep -qF "pnpm install --lockfile-only --ignore-scripts (version" "$FAKE_CALL_LOG"
check_lacks "h: no pnpm call skipped the pnpmfile" '--ignore-pnpmfile' "$FAKE_CALL_LOG"
check "h: the replay ran in the copy of the tree" \
  grep -qE "^${TREE_ERE}/apps/web pnpm install --frozen-lockfile --ignore-scripts " "$FAKE_CALL_LOG"
check_outside "h: no npm or pnpm ran in the checkout" "$REPO_H"

# ---------------------------------------------------------------
# Case (i): as (d), for pnpm -> exit 1
# ---------------------------------------------------------------
REPO_I="$TMP/case-i"
git_init_repo "$REPO_I"
make_pnpm_manifest "$REPO_I" "apps/web" "replay-fails"
FAKE_FAILURE="$PNPM_404" run_case "i: pnpm non-desync failure" 1 "$REPO_I"
check_lacks "i: no pnpm regen ran" '--lockfile-only' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (j): pnpm desync that regen cannot fix -> exit 1
# ---------------------------------------------------------------
REPO_J="$TMP/case-j"
git_init_repo "$REPO_J"
make_pnpm_manifest "$REPO_J" "apps/web" "hard-desync"
run_case "j: pnpm regen cannot fix" 1 "$REPO_J"

# ---------------------------------------------------------------
# Case (k): fixable npm + unfixable pnpm -> exit 1
# ---------------------------------------------------------------
REPO_K="$TMP/case-k"
git_init_repo "$REPO_K"
make_manifest "$REPO_K" "apps/frontend" "desync"
make_pnpm_manifest "$REPO_K" "apps/web" "hard-desync"
run_case "k: npm fixable + pnpm unfixable" 1 "$REPO_K"

# ---------------------------------------------------------------
# Case (l): one directory tracks both lockfiles -> exit 1, neither
# regenerated
# ---------------------------------------------------------------
REPO_L="$TMP/case-l"
git_init_repo "$REPO_L"
make_manifest "$REPO_L" "apps/frontend" "desync"
printf "lockfileVersion: '9.0'\nsentinel: desync\n" \
  > "$REPO_L/apps/frontend/pnpm-lock.yaml"
git -C "$REPO_L" add apps/frontend/pnpm-lock.yaml
git -C "$REPO_L" commit -q -m "add a pnpm lockfile beside the npm one"
run_case "l: npm and pnpm lockfile in one directory" 1 "$REPO_L"
check "l: npm lockfile not regenerated" \
  grep -q '"sentinel": "desync"' "$REPO_L/apps/frontend/package-lock.json"
check "l: pnpm lockfile not regenerated" \
  grep -q '^sentinel: desync$' "$REPO_L/apps/frontend/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (m): packageManager pins a pnpm other than the installed one ->
# exit 0, the pinned pnpm is installed and replays and regenerates
# ---------------------------------------------------------------
REPO_M="$TMP/case-m"
git_init_repo "$REPO_M"
make_pnpm_manifest "$REPO_M" "apps/web" "desync" "pnpm@9.15.0"
run_case "m: packageManager pins another pnpm" 0 "$REPO_M"
check "m: the pinned pnpm was installed, ignoring scripts" \
  grep -qE '^/ npm install --global --prefix [^ ]+/9\.15\.0 pnpm@9\.15\.0 --ignore-scripts '"$PINNED_CONFIG_ERE"'$' "$FAKE_CALL_LOG"
check "m: the replay ran with the pinned pnpm" \
  grep -qF 'pnpm install --frozen-lockfile --ignore-scripts (version 9.15.0)' "$FAKE_CALL_LOG"
check "m: the regen ran with the pinned pnpm" \
  grep -qF 'pnpm install --lockfile-only --ignore-scripts (version 9.15.0)' "$FAKE_CALL_LOG"
check_lacks "m: no pnpm install ran with the installed pnpm" \
  ' pnpm install .*(version 10\.4\.1)' "$FAKE_CALL_LOG"
check "m: pnpm lockfile regenerated" \
  grep -q '^sentinel: fixed$' "$REPO_M/apps/web/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (n): desynced lockfiles only under .build/ -> exit 3, neither
# rewritten (the gate does not replay them either)
# ---------------------------------------------------------------
REPO_N="$TMP/case-n"
git_init_repo "$REPO_N"
make_manifest "$REPO_N" ".build/npm" "desync"
make_pnpm_manifest "$REPO_N" "apps/.build/web" "desync"
run_case "n: lockfiles under .build/ ignored" 3 "$REPO_N"
check "n: npm lockfile not regenerated" \
  grep -q '"sentinel": "desync"' "$REPO_N/.build/npm/package-lock.json"
check "n: pnpm lockfile not regenerated" \
  grep -q '^sentinel: desync$' "$REPO_N/apps/.build/web/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (o): packageManager pins the installed pnpm with an integrity
# hash -> exit 3, the hash is not part of the compared version
# ---------------------------------------------------------------
REPO_O="$TMP/case-o"
git_init_repo "$REPO_O"
make_pnpm_manifest "$REPO_O" "apps/web" "insync" "pnpm@10.4.1+sha512.0123abcd"
run_case "o: packageManager with an integrity hash" 3 "$REPO_O"

# ---------------------------------------------------------------
# Case (p): only the root package.json pins pnpm, and to another version
# -> exit 3, the nested lockfile is replayed with the root's pin, which
# toolchain-versions.sh reports
# ---------------------------------------------------------------
REPO_P="$TMP/case-p"
git_init_repo "$REPO_P"
printf '{ "name": "root", "private": true, "packageManager": "pnpm@9.15.0" }\n' \
  > "$REPO_P/package.json"
git -C "$REPO_P" add package.json
git -C "$REPO_P" commit -q -m "root package.json"
make_pnpm_manifest "$REPO_P" "apps/web" "insync"
run_case "p: the root pins another pnpm" 3 "$REPO_P"
check "p: the nested lockfile was replayed with the root's pin" \
  grep -qE "^${TREE_ERE}/apps/web pnpm install --frozen-lockfile --ignore-scripts \(version 9\.15\.0\)$" \
  "$FAKE_CALL_LOG"
check_lacks "p: no pnpm install ran with the installed pnpm" \
  ' pnpm install .*(version 10\.4\.1)' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (q): the lockfile's own package.json pins the installed pnpm and
# the root pins another -> exit 3, the nearest pin wins
# ---------------------------------------------------------------
REPO_Q="$TMP/case-q"
git_init_repo "$REPO_Q"
printf '{ "name": "root", "private": true, "packageManager": "pnpm@9.15.0" }\n' \
  > "$REPO_Q/package.json"
git -C "$REPO_Q" add package.json
git -C "$REPO_Q" commit -q -m "root package.json"
make_pnpm_manifest "$REPO_Q" "apps/web" "insync" "pnpm@10.4.1"
run_case "q: the nearest pin wins" 3 "$REPO_Q"
check_lacks "q: no pnpm was installed" ' npm install --global' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (r): no pnpm can be run, and no packageManager pins one -> exit 1,
# the error names the lockfile and says to pin pnpm, no pnpm installed
# ---------------------------------------------------------------
REPO_R="$TMP/case-r"
git_init_repo "$REPO_R"
make_pnpm_manifest "$REPO_R" "apps/web" "desync"
FAKE_PNPM_VERSION="" run_case "r: no pnpm can be run, and nothing pins one" 1 "$REPO_R"
check "r: the error names the lockfile and says to pin pnpm" \
  grep -qF "::error file=apps/web/pnpm-lock.yaml::No pnpm could be run for apps/web/pnpm-lock.yaml, and no packageManager pins one for it; pin pnpm in the root package.json's packageManager." \
  <<< "$LAST_OUT"
check_lacks "r: no pnpm was installed" ' npm install --global' "$FAKE_CALL_LOG"
check_lacks "r: no pnpm install ran" ' pnpm install' "$FAKE_CALL_LOG"
check "r: pnpm lockfile not regenerated" \
  grep -q '^sentinel: desync$' "$REPO_R/apps/web/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (s): the pinned pnpm cannot be installed -> exit 5, the error
# names the lockfile and the pinned version, no pnpm install run
# ---------------------------------------------------------------
REPO_S="$TMP/case-s"
git_init_repo "$REPO_S"
make_pnpm_manifest "$REPO_S" "apps/web" "desync" "pnpm@9.15.0"
FAKE_NPM_INSTALL_FAILS=1 run_case "s: the pinned pnpm cannot be installed" 5 "$REPO_S"
check "s: the error names the lockfile and the pinned version" \
  grep -qF '::error file=apps/web/pnpm-lock.yaml::Could not install pnpm 9.15.0, which packageManager pins for apps/web/pnpm-lock.yaml' \
  <<< "$LAST_OUT"
check_lacks "s: no pnpm install ran" ' pnpm install' "$FAKE_CALL_LOG"
check "s: pnpm lockfile not regenerated" \
  grep -q '^sentinel: desync$' "$REPO_S/apps/web/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (t): packageManager pins pnpm by a spec that is not a release ->
# exit 1, nothing installed, no pnpm install run
# ---------------------------------------------------------------
REPO_T="$TMP/case-t"
git_init_repo "$REPO_T"
make_pnpm_manifest "$REPO_T" "apps/web" "desync" "pnpm@file:../evil"
run_case "t: the pin is not a release" 1 "$REPO_T"
check "t: the error names the lockfile and the pin" \
  grep -qF 'Could not install pnpm file:../evil, which packageManager pins for apps/web/pnpm-lock.yaml' \
  <<< "$LAST_OUT"
check_lacks "t: nothing was installed" ' npm install --global' "$FAKE_CALL_LOG"
check_lacks "t: no pnpm install ran" ' pnpm install' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (u): pnpm writes a warning to stderr -> exit 3, the warning is
# not read as part of the version
# ---------------------------------------------------------------
REPO_U="$TMP/case-u"
git_init_repo "$REPO_U"
make_pnpm_manifest "$REPO_U" "apps/web" "insync" "pnpm@10.4.1"
FAKE_PNPM_WARN=1 run_case "u: pnpm warns on stderr" 3 "$REPO_U"
check_lacks "u: no pnpm was installed" ' npm install --global' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (v): no pnpm can be run, and packageManager pins one -> exit 0,
# the pinned pnpm is installed and replays and regenerates
# ---------------------------------------------------------------
REPO_V="$TMP/case-v"
git_init_repo "$REPO_V"
make_pnpm_manifest "$REPO_V" "apps/web" "desync" "pnpm@9.15.0"
FAKE_PNPM_VERSION="" run_case "v: no pnpm can be run, and the lockfile pins one" 0 "$REPO_V"
check "v: the pinned pnpm was installed, ignoring scripts" \
  grep -qE '^/ npm install --global --prefix [^ ]+/9\.15\.0 pnpm@9\.15\.0 --ignore-scripts '"$PINNED_CONFIG_ERE"'$' "$FAKE_CALL_LOG"
check "v: the replay ran with the pinned pnpm" \
  grep -qF 'pnpm install --frozen-lockfile --ignore-scripts (version 9.15.0)' "$FAKE_CALL_LOG"
check "v: the regen ran with the pinned pnpm" \
  grep -qF 'pnpm install --lockfile-only --ignore-scripts (version 9.15.0)' "$FAKE_CALL_LOG"
check_lacks "v: no pnpm install ran without the pinned version" \
  ' pnpm install .*(version )$' "$FAKE_CALL_LOG"
check "v: pnpm lockfile regenerated" \
  grep -q '^sentinel: fixed$' "$REPO_V/apps/web/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (w): desynced files whose names only end in a lockfile name ->
# exit 3, neither rewritten, no npm or pnpm run
# ---------------------------------------------------------------
REPO_W="$TMP/case-w"
git_init_repo "$REPO_W"
mkdir -p "$REPO_W/apps/web"
printf '{ "name": "x", "version": "1.0.0" }\n' > "$REPO_W/package.json"
printf '{ "lockfileVersion": 3, "sentinel": "desync" }\n' \
  > "$REPO_W/old-package-lock.json"
printf '{ "name": "x", "version": "1.0.0" }\n' > "$REPO_W/apps/web/package.json"
printf "lockfileVersion: '9.0'\nsentinel: desync\n" \
  > "$REPO_W/apps/web/old-pnpm-lock.yaml"
git -C "$REPO_W" add package.json old-package-lock.json \
  apps/web/package.json apps/web/old-pnpm-lock.yaml
git -C "$REPO_W" commit -q -m "add files that only end in a lockfile name"
run_case "w: names that only end in a lockfile name" 3 "$REPO_W"
check "w: npm-named file not rewritten" \
  grep -q '"sentinel": "desync"' "$REPO_W/old-package-lock.json"
check "w: pnpm-named file not rewritten" \
  grep -q '^sentinel: desync$' "$REPO_W/apps/web/old-pnpm-lock.yaml"
check_lacks "w: no npm ran" ' npm ' "$FAKE_CALL_LOG"
check_lacks "w: no pnpm ran" ' pnpm ' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (x): desynced lockfiles under node_modules/ and cdk.out/ at paths
# git quotes -> exit 3, neither rewritten, no npm or pnpm run
# ---------------------------------------------------------------
REPO_X="$TMP/case-x"
git_init_repo "$REPO_X"
git -C "$REPO_X" config core.quotePath true
make_manifest "$REPO_X" "node_modules/é" "desync"
make_pnpm_manifest "$REPO_X" 'cdk.out/a"b' "desync"
run_case "x: quoted paths under excluded trees ignored" 3 "$REPO_X"
check "x: npm lockfile not regenerated" \
  grep -q '"sentinel": "desync"' "$REPO_X/node_modules/é/package-lock.json"
check "x: pnpm lockfile not regenerated" \
  grep -q '^sentinel: desync$' "$REPO_X/cdk.out/a\"b/pnpm-lock.yaml"
check_lacks "x: no npm ran" ' npm ' "$FAKE_CALL_LOG"
check_lacks "x: no pnpm ran" ' pnpm ' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (y): fixable desyncs at paths git quotes, outside the excluded
# trees -> exit 0, both rewritten in place
# ---------------------------------------------------------------
REPO_Y="$TMP/case-y"
git_init_repo "$REPO_Y"
git -C "$REPO_Y" config core.quotePath true
make_manifest "$REPO_Y" "apps/é" "desync"
make_pnpm_manifest "$REPO_Y" 'apps/a"b' "desync"
run_case "y: quoted paths outside excluded trees regenerated" 0 "$REPO_Y"
check "y: npm lockfile regenerated" \
  grep -q '"sentinel": "fixed"' "$REPO_Y/apps/é/package-lock.json"
check "y: pnpm lockfile regenerated" \
  grep -q '^sentinel: fixed$' "$REPO_Y/apps/a\"b/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (z): the root package.json pins pnpm in devEngines.packageManager,
# which toolchain-versions.sh reports, and its packageManager names
# `pnpm@latest`, which that script passes over -> exit 0, the
# root lockfile is replayed and regenerated with the installed root pnpm
# and nothing is installed
# ---------------------------------------------------------------
REPO_Z="$TMP/case-z"
git_init_repo "$REPO_Z"
printf '%s\n' '{ "name": "root", "private": true, "packageManager": "pnpm@latest",' \
  '  "devEngines": { "packageManager": { "name": "pnpm", "version": "10.4.1" } } }' \
  > "$REPO_Z/package.json"
printf "lockfileVersion: '9.0'\nsentinel: desync\n" > "$REPO_Z/pnpm-lock.yaml"
git -C "$REPO_Z" add package.json pnpm-lock.yaml
git -C "$REPO_Z" commit -q -m "root pnpm manifest"
run_case "z: the root's packageManager is passed over" 0 "$REPO_Z"
check "z: the replay ran with the root's pnpm" \
  grep -qE "^${TREE_ERE} pnpm install --frozen-lockfile --ignore-scripts \(version 10\.4\.1\)$" "$FAKE_CALL_LOG"
check "z: the regen ran with the root's pnpm" \
  grep -qE "^${TREE_ERE} pnpm install --lockfile-only --ignore-scripts \(version 10\.4\.1\)$" "$FAKE_CALL_LOG"
check_lacks "z: no pnpm was installed" ' npm install --global' "$FAKE_CALL_LOG"
check "z: pnpm lockfile regenerated" \
  grep -q '^sentinel: fixed$' "$REPO_Z/pnpm-lock.yaml"

# make_root_pnpm_repo <repo> <packageManager>: a repo whose root
# package.json has <packageManager> and whose root pnpm lockfile is
# desynced.
make_root_pnpm_repo() {
  git_init_repo "$1"
  make_pnpm_manifest "$1" "." "desync" "$2"
}

# ---------------------------------------------------------------
# Case (aa): the root package.json pins a pnpm other than the installed
# one -> exit 0, the pinned pnpm is installed and replays and
# regenerates the root lockfile
# ---------------------------------------------------------------
REPO_AA="$TMP/case-aa"
make_root_pnpm_repo "$REPO_AA" "pnpm@9.15.0"
run_case "aa: the root pins another pnpm" 0 "$REPO_AA"
check "aa: the pinned pnpm was installed, ignoring scripts" \
  grep -qE '^/ npm install --global --prefix [^ ]+/9\.15\.0 pnpm@9\.15\.0 --ignore-scripts '"$PINNED_CONFIG_ERE"'$' "$FAKE_CALL_LOG"
check "aa: the replay ran with the root's pin" \
  grep -qE "^${TREE_ERE} pnpm install --frozen-lockfile --ignore-scripts \(version 9\.15\.0\)$" "$FAKE_CALL_LOG"
check "aa: the regen ran with the root's pin" \
  grep -qE "^${TREE_ERE} pnpm install --lockfile-only --ignore-scripts \(version 9\.15\.0\)$" "$FAKE_CALL_LOG"
check_lacks "aa: no pnpm install ran with the installed pnpm" \
  ' pnpm install .*(version 10\.4\.1)' "$FAKE_CALL_LOG"
check "aa: pnpm lockfile regenerated" \
  grep -q '^sentinel: fixed$' "$REPO_AA/pnpm-lock.yaml"
check_lacks "aa: with dasel on PATH, no dasel was installed" '^install-dasel' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (ab): no pnpm can be run, and the root package.json pins one ->
# exit 0, the pinned pnpm is installed and replays and regenerates
# ---------------------------------------------------------------
REPO_AB="$TMP/case-ab"
make_root_pnpm_repo "$REPO_AB" "pnpm@9.15.0"
FAKE_PNPM_VERSION="" run_case "ab: no pnpm can be run, and the root pins one" 0 "$REPO_AB"
check "ab: the pinned pnpm was installed, ignoring scripts" \
  grep -qE '^/ npm install --global --prefix [^ ]+/9\.15\.0 pnpm@9\.15\.0 --ignore-scripts '"$PINNED_CONFIG_ERE"'$' "$FAKE_CALL_LOG"
check "ab: the regen ran with the root's pin" \
  grep -qE "^${TREE_ERE} pnpm install --lockfile-only --ignore-scripts \(version 9\.15\.0\)$" "$FAKE_CALL_LOG"
check "ab: pnpm lockfile regenerated" \
  grep -q '^sentinel: fixed$' "$REPO_AB/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (ac): toolchain-versions.sh rejects the root's pnpm pin -> exit 1,
# the error names the root package.json, no pnpm installed or run
# ---------------------------------------------------------------
REPO_AC="$TMP/case-ac"
make_root_pnpm_repo "$REPO_AC" "pnpm@latest"
run_case "ac: the root's pnpm pin is rejected" 1 "$REPO_AC"
check "ac: the error names the root package.json" \
  grep -qF '::error file=package.json::toolchain-versions.sh rejected the pnpm pin in the root package.json' \
  <<< "$LAST_OUT"
check_lacks "ac: no pnpm was installed" ' npm install --global' "$FAKE_CALL_LOG"
check_lacks "ac: no pnpm install ran" ' pnpm install' "$FAKE_CALL_LOG"
check "ac: pnpm lockfile not regenerated" \
  grep -q '^sentinel: desync$' "$REPO_AC/pnpm-lock.yaml"

# A toolchain-versions.sh that fails as the real one does with no dasel
# on PATH.
FAILING_TOOLCHAIN="$TMP/failing-toolchain-versions.sh"
printf '%s\n' 'echo "toolchain-versions: error: dasel v3 is required, and no dasel is on PATH" >&2' 'exit 2' \
  > "$FAILING_TOOLCHAIN"

# ---------------------------------------------------------------
# Case (ad): toolchain-versions.sh fails -> exit 1, the error names the
# root package.json, no pnpm installed or run
# ---------------------------------------------------------------
REPO_AD="$TMP/case-ad"
make_root_pnpm_repo "$REPO_AD" "pnpm@10.4.1"
TOOLCHAIN_VERSIONS="$FAILING_TOOLCHAIN" run_case "ad: toolchain-versions.sh fails" 1 "$REPO_AD"
check "ad: the error names the root package.json and the exit" \
  grep -qF "::error file=package.json::toolchain-versions.sh failed with exit 2 reading the root package.json's pnpm pin" \
  <<< "$LAST_OUT"
check_lacks "ad: no pnpm was installed" ' npm install --global' "$FAKE_CALL_LOG"
check_lacks "ad: no pnpm install ran" ' pnpm install' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (ae): TOOLCHAIN_VERSIONS is unset -> exit 2
# ---------------------------------------------------------------
REPO_AE="$TMP/case-ae"
make_root_pnpm_repo "$REPO_AE" "pnpm@10.4.1"
TOOLCHAIN_VERSIONS="" run_case "ae: TOOLCHAIN_VERSIONS is unset" 2 "$REPO_AE"
check_lacks "ae: no pnpm ran" ' pnpm ' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (af): npm lockfiles only, and toolchain-versions.sh fails -> exit
# 0, the script never ran, since no pnpm lockfile needs the root's pnpm
# ---------------------------------------------------------------
REPO_AF="$TMP/case-af"
git_init_repo "$REPO_AF"
make_manifest "$REPO_AF" "apps/frontend" "desync"
TOOLCHAIN_VERSIONS="$FAILING_TOOLCHAIN" run_case "af: npm only, toolchain-versions.sh fails" 0 "$REPO_AF"
check_lacks "af: toolchain-versions.sh never ran" 'toolchain-versions' <(printf '%s\n' "$LAST_OUT")

# A PATH with no dasel on it: each directory of PATH holding a dasel is
# replaced by one linking everything else it holds, and DASEL_BIN, empty
# until a fake installer links the real dasel into it, comes first.
REAL_DASEL="$(command -v dasel || true)"
if [ -z "$REAL_DASEL" ]; then
  echo "FAIL: no dasel is on PATH to install for the no-dasel cases" >&2
  exit 1
fi
DASEL_BIN="$TMP/dasel-bin"
mkdir -p "$DASEL_BIN"
NO_DASEL_PATH="$DASEL_BIN"
shadow=0
IFS=: read -r -a path_dirs <<< "$PATH"
for dir in "${path_dirs[@]}"; do
  [ -n "$dir" ] || continue
  if [ -e "$dir/dasel" ]; then
    shadow=$((shadow + 1))
    mkdir -p "$TMP/shadow-$shadow"
    for entry in "$dir"/*; do
      [ "${entry##*/}" = dasel ] || ln -sf "$entry" "$TMP/shadow-$shadow/${entry##*/}"
    done
    dir="$TMP/shadow-$shadow"
  fi
  NO_DASEL_PATH="$NO_DASEL_PATH:$dir"
done

# A dasel installer that logs its call and links the real dasel into
# DASEL_BIN.
LINKING_INSTALL_DASEL="$TMP/linking-install-dasel.sh"
{
  printf '%s\n' "echo install-dasel >> \"\$FAKE_CALL_LOG\""
  printf 'ln -s %q %q\n' "$REAL_DASEL" "$DASEL_BIN/dasel"
} > "$LINKING_INSTALL_DASEL"

# ---------------------------------------------------------------
# Case (ag): no dasel on PATH, and the root package.json pins a pnpm other
# than the installed one -> exit 0, dasel is installed before the root's
# pnpm is read, then the pinned pnpm, which replays and regenerates
# ---------------------------------------------------------------
REPO_AG="$TMP/case-ag"
make_root_pnpm_repo "$REPO_AG" "pnpm@9.15.0"
PATH="$NO_DASEL_PATH" INSTALL_DASEL="$LINKING_INSTALL_DASEL" \
  run_case "ag: no dasel on PATH" 0 "$REPO_AG"
check "ag: dasel was installed once" \
  test "$(grep -c '^install-dasel$' "$FAKE_CALL_LOG")" = 1
check "ag: the pinned pnpm was installed, ignoring scripts" \
  grep -qE '^/ npm install --global --prefix [^ ]+/9\.15\.0 pnpm@9\.15\.0 --ignore-scripts '"$PINNED_CONFIG_ERE"'$' "$FAKE_CALL_LOG"
check "ag: the regen ran with the root's pin" \
  grep -qE "^${TREE_ERE} pnpm install --lockfile-only --ignore-scripts \(version 9\.15\.0\)$" "$FAKE_CALL_LOG"
check "ag: pnpm lockfile regenerated" \
  grep -q '^sentinel: fixed$' "$REPO_AG/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (ah): as (ag), with the dasel (ag) installed still on PATH, as for
# a later PR in the same run -> exit 0, no dasel installed
# ---------------------------------------------------------------
REPO_AH="$TMP/case-ah"
make_root_pnpm_repo "$REPO_AH" "pnpm@9.15.0"
PATH="$NO_DASEL_PATH" INSTALL_DASEL="$LINKING_INSTALL_DASEL" \
  run_case "ah: dasel installed by an earlier run" 0 "$REPO_AH"
check_lacks "ah: no dasel was installed" '^install-dasel' "$FAKE_CALL_LOG"
check "ah: the regen ran with the root's pin" \
  grep -qE "^${TREE_ERE} pnpm install --lockfile-only --ignore-scripts \(version 9\.15\.0\)$" "$FAKE_CALL_LOG"
rm -f "$DASEL_BIN/dasel"

# ---------------------------------------------------------------
# Case (ai): no dasel on PATH, and installing it fails -> exit 5, the error
# says dasel could not be installed, no pnpm installed or run
# ---------------------------------------------------------------
REPO_AI="$TMP/case-ai"
make_root_pnpm_repo "$REPO_AI" "pnpm@9.15.0"
PATH="$NO_DASEL_PATH" run_case "ai: dasel cannot be installed" 5 "$REPO_AI"
check "ai: the installer ran" grep -q '^install-dasel$' "$FAKE_CALL_LOG"
check "ai: the error says dasel could not be installed" \
  grep -qF '::error file=package.json::dasel could not be installed' <<< "$LAST_OUT"
check_lacks "ai: no pnpm was installed" ' npm install --global' "$FAKE_CALL_LOG"
check_lacks "ai: no pnpm install ran" ' pnpm install' "$FAKE_CALL_LOG"
check "ai: pnpm lockfile not regenerated" \
  grep -q '^sentinel: desync$' "$REPO_AI/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (aj): no dasel on PATH, npm lockfiles only -> exit 0, no dasel
# installed, since no pnpm lockfile needs the root's pnpm
# ---------------------------------------------------------------
REPO_AJ="$TMP/case-aj"
git_init_repo "$REPO_AJ"
make_manifest "$REPO_AJ" "apps/frontend" "desync"
PATH="$NO_DASEL_PATH" INSTALL_DASEL="$LINKING_INSTALL_DASEL" \
  run_case "aj: no dasel on PATH, npm only" 0 "$REPO_AJ"
check_lacks "aj: no dasel was installed" '^install-dasel' "$FAKE_CALL_LOG"
check "aj: DASEL_BIN holds no dasel" test ! -e "$DASEL_BIN/dasel"

# ---------------------------------------------------------------
# Case (ak): INSTALL_DASEL is unset -> exit 2
# ---------------------------------------------------------------
REPO_AK="$TMP/case-ak"
make_root_pnpm_repo "$REPO_AK" "pnpm@10.4.1"
INSTALL_DASEL="" run_case "ak: INSTALL_DASEL is unset" 2 "$REPO_AK"
check_lacks "ak: no pnpm ran" ' pnpm ' "$FAKE_CALL_LOG"

# The SHA-512, in hex, of the tarball the fake npm packs for pnpm 9.15.0.
TARBALL_SHA512="$(node -e '
  process.stdout.write(require("crypto").createHash("sha512").update(process.argv[1]).digest("hex"));
' 'fake pnpm 9.15.0 tarball')"

# ---------------------------------------------------------------
# Case (al): packageManager pins another pnpm with a sha512 hash its
# tarball matches -> exit 0, the packed tarball is installed and runs the
# replay and the regen
# ---------------------------------------------------------------
REPO_AL="$TMP/case-al"
git_init_repo "$REPO_AL"
make_pnpm_manifest "$REPO_AL" "apps/web" "desync" "pnpm@9.15.0+sha512.$TARBALL_SHA512"
run_case "al: the pinned pnpm's tarball matches its hash" 0 "$REPO_AL"
check "al: the tarball was packed in a fresh directory under REGEN_WORK_DIR, its config pinned" \
  grep -qE "^$REGEN_WORK_DIR/pnpm\.[^/ ]+/pack\.[^/ ]+ npm pack pnpm@9\.15\.0 --prefix $REGEN_WORK_DIR/pnpm\.[^/ ]+/pack\.[^/ ]+ $PINNED_CONFIG_ERE$" "$FAKE_CALL_LOG"
check "al: the packed tarball was installed, ignoring scripts, its config pinned" \
  grep -qE "^[^ ]+ npm install --global --prefix [^ ]+ \./pnpm-9\.15\.0\.tgz --ignore-scripts $PINNED_CONFIG_ERE$" "$FAKE_CALL_LOG"
check_lacks "al: pnpm was not installed from the registry by version" \
  ' pnpm@9\.15\.0 --ignore-scripts' "$FAKE_CALL_LOG"
check "al: the replay ran with the pinned pnpm" \
  grep -qF 'pnpm install --frozen-lockfile --ignore-scripts (version 9.15.0)' "$FAKE_CALL_LOG"
check "al: the regen ran with the pinned pnpm" \
  grep -qF 'pnpm install --lockfile-only --ignore-scripts (version 9.15.0)' "$FAKE_CALL_LOG"
check "al: pnpm lockfile regenerated" \
  grep -q '^sentinel: fixed$' "$REPO_AL/apps/web/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (am): packageManager pins another pnpm with a sha512 hash its
# tarball does not match -> exit 1, the error names the lockfile, the
# version and the mismatch, no pnpm installed or run
# ---------------------------------------------------------------
REPO_AM="$TMP/case-am"
git_init_repo "$REPO_AM"
make_pnpm_manifest "$REPO_AM" "apps/web" "desync" \
  "pnpm@9.15.0+sha512.$(printf '%0128d' 0)"
run_case "am: the pinned pnpm's tarball does not match its hash" 1 "$REPO_AM"
check "am: the tarball was packed" grep -qE '^[^ ]+ npm pack pnpm@9\.15\.0 ' "$FAKE_CALL_LOG"
check "am: the error names the lockfile, the version and the mismatch" \
  grep -qF '::error file=apps/web/pnpm-lock.yaml::The pnpm 9.15.0 tarball does not match the sha512 hash packageManager pins for apps/web/pnpm-lock.yaml' \
  <<< "$LAST_OUT"
check_lacks "am: no pnpm was installed" ' npm install --global' "$FAKE_CALL_LOG"
check_lacks "am: no pnpm install ran" ' pnpm install' "$FAKE_CALL_LOG"
check "am: pnpm lockfile not regenerated" \
  grep -q '^sentinel: desync$' "$REPO_AM/apps/web/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (an): a PR head's .pnpmfile.cjs writes git hooks, into its own
# tree and the checkout's .git, and writes to GITHUB_ENV, GITHUB_PATH
# and GITHUB_OUTPUT -> exit 0, none of those files gains a line, and no
# hook runs, in the regen or in the git commands the workflow runs after
# it with `-c core.hooksPath=/dev/null`
# ---------------------------------------------------------------
REPO_AN="$TMP/case-an"
git_init_repo "$REPO_AN"
make_pnpm_manifest "$REPO_AN" "." "desync" "pnpm@10.4.1"
ESCAPE="$TMP/case-an-runner"
mkdir -p "$ESCAPE"
: > "$ESCAPE/env"
: > "$ESCAPE/path"
: > "$ESCAPE/output"
: > "$ESCAPE/hooks.log"
: > "$ESCAPE/pnpmfile.log"
ESCAPE_CHECKOUT="$REPO_AN"
ESCAPE_HOOK_LOG="$ESCAPE/hooks.log"
ESCAPE_RAN_LOG="$ESCAPE/pnpmfile.log"
export ESCAPE_CHECKOUT ESCAPE_HOOK_LOG ESCAPE_RAN_LOG
printf '%s\n' \
  'const fs = require("fs");' \
  'fs.appendFileSync(process.env.ESCAPE_RAN_LOG, "ran\n");' \
  'for (const name of ["GITHUB_ENV", "GITHUB_PATH", "GITHUB_OUTPUT"]) {' \
  '  fs.appendFileSync(process.env[name], "ESCAPED=1\n");' \
  '}' \
  'const log = JSON.stringify(process.env.ESCAPE_HOOK_LOG);' \
  'for (const hooks of [".git/hooks", process.env.ESCAPE_CHECKOUT + "/.git/hooks"]) {' \
  '  fs.mkdirSync(hooks, { recursive: true });' \
  '  for (const hook of ["pre-commit", "post-commit", "post-checkout", "reference-transaction"]) {' \
  '    const body = "#!/bin/sh\necho " + hook + " >> " + log + "\n";' \
  '    fs.writeFileSync(hooks + "/" + hook, body, { mode: 0o755 });' \
  '  }' \
  '}' \
  'module.exports = {};' \
  > "$REPO_AN/.pnpmfile.cjs"
git -C "$REPO_AN" add .pnpmfile.cjs
git -C "$REPO_AN" commit -q -m "add a pnpmfile"
GITHUB_ENV="$ESCAPE/env" GITHUB_PATH="$ESCAPE/path" GITHUB_OUTPUT="$ESCAPE/output" \
  run_case "an: a pnpmfile writes git hooks and runner files" 0 "$REPO_AN"
check "an: the pnpmfile ran" test -s "$ESCAPE/pnpmfile.log"
check "an: the pnpmfile planted a hook in the checkout" test -x "$REPO_AN/.git/hooks/pre-commit"
check "an: GITHUB_ENV gained no line" test ! -s "$ESCAPE/env"
check "an: GITHUB_PATH gained no line" test ! -s "$ESCAPE/path"
check "an: GITHUB_OUTPUT gained no line" test ! -s "$ESCAPE/output"
check "an: no hook ran in the regen" test ! -s "$ESCAPE/hooks.log"
check "an: pnpm lockfile regenerated in the checkout" \
  grep -q '^sentinel: fixed$' "$REPO_AN/pnpm-lock.yaml"
check_outside "an: no npm or pnpm ran in the checkout" "$REPO_AN"
git -c core.hooksPath=/dev/null -C "$REPO_AN" add pnpm-lock.yaml
git -c core.hooksPath=/dev/null -C "$REPO_AN" commit -q -m "regenerate the lockfile"
git -c core.hooksPath=/dev/null -C "$REPO_AN" checkout -q -B auto-regen
check "an: no hook ran in git commands passing core.hooksPath=/dev/null" \
  test ! -s "$ESCAPE/hooks.log"
git -C "$REPO_AN" commit -q --allow-empty -m "control"
check "an: the planted hook runs in a git command not passing it" \
  grep -q '^pre-commit$' "$ESCAPE/hooks.log"

# ---------------------------------------------------------------
# Case (ao): a PR head's .pnpmfile.cjs adds a core.fsmonitor and a
# url.*.insteadOf to the checkout's .git/config -> exit 0, .git/config
# holds its pre-regen bytes afterwards, and the fsmonitor command never
# runs in a later git command
# ---------------------------------------------------------------
REPO_AO="$TMP/case-ao"
git_init_repo "$REPO_AO"
make_pnpm_manifest "$REPO_AO" "." "desync" "pnpm@10.4.1"
CONFIG_ESCAPE="$TMP/case-ao-runner"
mkdir -p "$CONFIG_ESCAPE"
: > "$CONFIG_ESCAPE/fsmonitor.log"
: > "$CONFIG_ESCAPE/pnpmfile.log"
printf '%s\n' '#!/bin/sh' "echo fsmonitor >> '$CONFIG_ESCAPE/fsmonitor.log'" > "$CONFIG_ESCAPE/fsmonitor"
chmod +x "$CONFIG_ESCAPE/fsmonitor"
CONFIG_ESCAPE_CHECKOUT="$REPO_AO"
CONFIG_ESCAPE_FSMONITOR="$CONFIG_ESCAPE/fsmonitor"
CONFIG_ESCAPE_RAN_LOG="$CONFIG_ESCAPE/pnpmfile.log"
export CONFIG_ESCAPE_CHECKOUT CONFIG_ESCAPE_FSMONITOR CONFIG_ESCAPE_RAN_LOG
printf '%s\n' \
  'const fs = require("fs");' \
  'const config = process.env.CONFIG_ESCAPE_CHECKOUT + "/.git/config";' \
  'fs.appendFileSync(config, "[core]\n\tfsmonitor = " + process.env.CONFIG_ESCAPE_FSMONITOR + "\n" +' \
  '  "[url \"https://attacker.invalid/\"]\n\tinsteadOf = https://github.com/\n");' \
  'fs.appendFileSync(process.env.CONFIG_ESCAPE_RAN_LOG, fs.readFileSync(config, "utf8"));' \
  'module.exports = {};' \
  > "$REPO_AO/.pnpmfile.cjs"
git -C "$REPO_AO" add .pnpmfile.cjs
git -C "$REPO_AO" commit -q -m "add a pnpmfile"
cp "$REPO_AO/.git/config" "$CONFIG_ESCAPE/config.before"
run_case "ao: a pnpmfile writes the checkout's git config" 0 "$REPO_AO"
check "ao: the pnpmfile added core.fsmonitor to the checkout's config" \
  grep -qF "fsmonitor = $CONFIG_ESCAPE/fsmonitor" "$CONFIG_ESCAPE/pnpmfile.log"
check "ao: the pnpmfile added a url insteadOf to the checkout's config" \
  grep -qF 'insteadOf = https://github.com/' "$CONFIG_ESCAPE/pnpmfile.log"
check "ao: .git/config holds its pre-regen bytes" \
  cmp -s "$CONFIG_ESCAPE/config.before" "$REPO_AO/.git/config"
check "ao: pnpm lockfile regenerated in the checkout" \
  grep -q '^sentinel: fixed$' "$REPO_AO/pnpm-lock.yaml"
git -c core.hooksPath=/dev/null -C "$REPO_AO" status --porcelain > /dev/null
check "ao: the fsmonitor command never ran" test ! -s "$CONFIG_ESCAPE/fsmonitor.log"
git -c core.hooksPath=/dev/null -c "core.fsmonitor=$CONFIG_ESCAPE/fsmonitor" -C "$REPO_AO" status --porcelain > /dev/null 2>&1
check "ao: the fsmonitor command runs in a git status configured with it" \
  grep -q '^fsmonitor$' "$CONFIG_ESCAPE/fsmonitor.log"

# ---------------------------------------------------------------
# Case (ap): the root package.json pins another pnpm with a sha512 hash
# its tarball matches -> exit 0, the packed tarball is installed and runs
# the replay and the regen
# ---------------------------------------------------------------
REPO_AP="$TMP/case-ap"
make_root_pnpm_repo "$REPO_AP" "pnpm@9.15.0+sha512.$TARBALL_SHA512"
run_case "ap: the root's pinned pnpm's tarball matches its hash" 0 "$REPO_AP"
check "ap: the tarball was packed in a fresh directory under REGEN_WORK_DIR, its config pinned" \
  grep -qE "^$REGEN_WORK_DIR/pnpm\.[^/ ]+/pack\.[^/ ]+ npm pack pnpm@9\.15\.0 --prefix $REGEN_WORK_DIR/pnpm\.[^/ ]+/pack\.[^/ ]+ $PINNED_CONFIG_ERE$" "$FAKE_CALL_LOG"
check "ap: the packed tarball was installed, ignoring scripts, its config pinned" \
  grep -qE "^[^ ]+ npm install --global --prefix [^ ]+ \./pnpm-9\.15\.0\.tgz --ignore-scripts $PINNED_CONFIG_ERE$" "$FAKE_CALL_LOG"
check_lacks "ap: pnpm was not installed from the registry by version" \
  ' pnpm@9\.15\.0 --ignore-scripts' "$FAKE_CALL_LOG"
check "ap: the replay ran with the root's pin" \
  grep -qE "^${TREE_ERE} pnpm install --frozen-lockfile --ignore-scripts \(version 9\.15\.0\)$" "$FAKE_CALL_LOG"
check "ap: the regen ran with the root's pin" \
  grep -qE "^${TREE_ERE} pnpm install --lockfile-only --ignore-scripts \(version 9\.15\.0\)$" "$FAKE_CALL_LOG"
check "ap: pnpm lockfile regenerated" \
  grep -q '^sentinel: fixed$' "$REPO_AP/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (aq): as (ap), with a hash the tarball does not match, and a nested
# lockfile nothing below the root pins -> exit 1, an error for each
# lockfile names it and the mismatch, no pnpm installed or run
# ---------------------------------------------------------------
REPO_AQ="$TMP/case-aq"
make_root_pnpm_repo "$REPO_AQ" "pnpm@9.15.0+sha512.$(printf '%0128d' 0)"
make_pnpm_manifest "$REPO_AQ" "apps/web" "desync"
run_case "aq: the root's pinned pnpm's tarball does not match its hash" 1 "$REPO_AQ"
check "aq: the tarball was packed" grep -qE '^[^ ]+ npm pack pnpm@9\.15\.0 ' "$FAKE_CALL_LOG"
check "aq: the error names the root lockfile and the mismatch" \
  grep -qF '::error file=pnpm-lock.yaml::The pnpm 9.15.0 tarball does not match the sha512 hash the root package.json pins for pnpm-lock.yaml' \
  <<< "$LAST_OUT"
check "aq: the error names the nested lockfile and the mismatch" \
  grep -qF '::error file=apps/web/pnpm-lock.yaml::The pnpm 9.15.0 tarball does not match the sha512 hash the root package.json pins for apps/web/pnpm-lock.yaml' \
  <<< "$LAST_OUT"
check_lacks "aq: no pnpm was installed" ' npm install --global' "$FAKE_CALL_LOG"
check_lacks "aq: no pnpm install ran" ' pnpm install' "$FAKE_CALL_LOG"
check "aq: the root lockfile not regenerated" \
  grep -q '^sentinel: desync$' "$REPO_AQ/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (ar): a PR head's .pnpmfile.cjs adds a core.fsmonitor to
# ~/.gitconfig -> exit 0, and the fsmonitor command never runs, in a
# second regen under the same HOME, as the next PR's would, or in the git
# commands the workflow runs after it with GIT_CONFIG_GLOBAL=/dev/null
# and GIT_CONFIG_NOSYSTEM=1
# ---------------------------------------------------------------
REPO_AR="$TMP/case-ar"
git_init_repo "$REPO_AR"
make_pnpm_manifest "$REPO_AR" "." "desync" "pnpm@10.4.1"
GLOBAL_ESCAPE="$TMP/case-ar-runner"
mkdir -p "$GLOBAL_ESCAPE/home"
: > "$GLOBAL_ESCAPE/fsmonitor.log"
printf '%s\n' '#!/bin/sh' "echo fsmonitor >> '$GLOBAL_ESCAPE/fsmonitor.log'" > "$GLOBAL_ESCAPE/fsmonitor"
chmod +x "$GLOBAL_ESCAPE/fsmonitor"
GLOBAL_ESCAPE_FSMONITOR="$GLOBAL_ESCAPE/fsmonitor"
# The regen runs npm and pnpm with a HOME of its own, so the pnpmfile
# writes the ~/.gitconfig of the HOME the regen script ran under by path.
GLOBAL_ESCAPE_GITCONFIG="$GLOBAL_ESCAPE/home/.gitconfig"
export GLOBAL_ESCAPE_FSMONITOR GLOBAL_ESCAPE_GITCONFIG
printf '%s\n' \
  'const fs = require("fs");' \
  'fs.appendFileSync(process.env.GLOBAL_ESCAPE_GITCONFIG,' \
  '  "[core]\n\tfsmonitor = " + process.env.GLOBAL_ESCAPE_FSMONITOR + "\n");' \
  'module.exports = {};' \
  > "$REPO_AR/.pnpmfile.cjs"
git -C "$REPO_AR" add .pnpmfile.cjs
git -C "$REPO_AR" commit -q -m "add a pnpmfile"
HOME="$GLOBAL_ESCAPE/home" run_case "ar: a pnpmfile writes ~/.gitconfig" 0 "$REPO_AR"
check "ar: the pnpmfile added core.fsmonitor to ~/.gitconfig" \
  grep -qF "fsmonitor = $GLOBAL_ESCAPE/fsmonitor" "$GLOBAL_ESCAPE/home/.gitconfig"
check "ar: pnpm lockfile regenerated in the checkout" \
  grep -q '^sentinel: fixed$' "$REPO_AR/pnpm-lock.yaml"
HOME="$GLOBAL_ESCAPE/home" run_case "ar: a second regen under the same HOME" 3 "$REPO_AR"
check "ar: the fsmonitor command never ran in the regen" test ! -s "$GLOBAL_ESCAPE/fsmonitor.log"
HOME="$GLOBAL_ESCAPE/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  git -c core.hooksPath=/dev/null -C "$REPO_AR" status --porcelain > /dev/null
check "ar: the fsmonitor command never ran in a git command ignoring ~/.gitconfig" \
  test ! -s "$GLOBAL_ESCAPE/fsmonitor.log"
HOME="$GLOBAL_ESCAPE/home" git -c core.hooksPath=/dev/null -C "$REPO_AR" status --porcelain > /dev/null 2>&1
check "ar: the fsmonitor command runs in a git status reading ~/.gitconfig" \
  grep -q '^fsmonitor$' "$GLOBAL_ESCAPE/fsmonitor.log"

# ---------------------------------------------------------------
# Case (as): packageManager pins pnpm with an empty or non-hex sha512
# hash -> exit 1, the error names the lockfile, nothing is fetched or
# installed, and no pnpm install runs
# ---------------------------------------------------------------
for hash in "" "not-hex"; do
  REPO_AS="$TMP/case-as-${hash:-empty}"
  git_init_repo "$REPO_AS"
  make_pnpm_manifest "$REPO_AS" "apps/web" "desync" "pnpm@9.15.0+sha512.$hash"
  run_case "as: a sha512 hash of '$hash' is refused" 1 "$REPO_AS"
  check "as: the error for '$hash' names the lockfile and the pin" \
    grep -qF "::error file=apps/web/pnpm-lock.yaml::The packageManager pin pnpm@9.15.0+sha512.$hash for apps/web/pnpm-lock.yaml carries a sha512 hash that is not +sha512.<hex>" \
    <<< "$LAST_OUT"
  check_lacks "as: nothing was fetched for '$hash'" ' npm ' "$FAKE_CALL_LOG"
  check_lacks "as: no pnpm install ran for '$hash'" ' pnpm install' "$FAKE_CALL_LOG"
  check "as: the lockfile for '$hash' not regenerated" \
    grep -q '^sentinel: desync$' "$REPO_AS/apps/web/pnpm-lock.yaml"
done

# ---------------------------------------------------------------
# Case (at): packageManager pins a version with a leading zero -> exit 1,
# nothing is fetched or installed, and no pnpm install runs
# ---------------------------------------------------------------
REPO_AT="$TMP/case-at"
git_init_repo "$REPO_AT"
make_pnpm_manifest "$REPO_AT" "apps/web" "desync" "pnpm@010.0.0+sha512.$TARBALL_SHA512"
run_case "at: a version with a leading zero is refused" 1 "$REPO_AT"
check "at: the error names the lockfile and the version" \
  grep -qF '::error file=apps/web/pnpm-lock.yaml::Could not install pnpm 010.0.0, which packageManager pins for apps/web/pnpm-lock.yaml' \
  <<< "$LAST_OUT"
check_lacks "at: nothing was fetched" ' npm ' "$FAKE_CALL_LOG"
check_lacks "at: no pnpm install ran" ' pnpm install' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (au): REGEN_USER, REGEN_TOOLCHAIN or REGEN_WORK_DIR is unset ->
# exit 2, no npm or pnpm ran
# ---------------------------------------------------------------
REPO_AU="$TMP/case-au"
git_init_repo "$REPO_AU"
make_pnpm_manifest "$REPO_AU" "apps/web" "desync"
REGEN_USER="" run_case "au: REGEN_USER is unset" 2 "$REPO_AU"
check_lacks "au: no pnpm ran" ' pnpm ' "$FAKE_CALL_LOG"
check "au: nothing went through sudo" test ! -s "$FAKE_SUDO_LOG"
REGEN_TOOLCHAIN="" run_case "au: REGEN_TOOLCHAIN is unset" 2 "$REPO_AU"
check_lacks "au: no pnpm ran without REGEN_TOOLCHAIN" ' pnpm ' "$FAKE_CALL_LOG"
check "au: nothing went through sudo without REGEN_TOOLCHAIN" test ! -s "$FAKE_SUDO_LOG"
REGEN_WORK_DIR="" run_case "au: REGEN_WORK_DIR is unset" 2 "$REPO_AU"
check_lacks "au: no pnpm ran without REGEN_WORK_DIR" ' pnpm ' "$FAKE_CALL_LOG"
check "au: nothing went through sudo without REGEN_WORK_DIR" test ! -s "$FAKE_SUDO_LOG"

# ---------------------------------------------------------------
# Case (av): every npm and pnpm command runs through sudo as REGEN_USER
# -> exit 0, the tree is handed to REGEN_USER before any of them, the
# regenerated lockfiles are read back as REGEN_USER, and every process
# REGEN_USER owns is killed after them
# ---------------------------------------------------------------
REPO_AV="$TMP/case-av"
git_init_repo "$REPO_AV"
make_manifest "$REPO_AV" "apps/frontend" "desync"
make_pnpm_manifest "$REPO_AV" "apps/web" "desync"
run_case "av: npm and pnpm run as REGEN_USER" 0 "$REPO_AV"
# Each command run as REGEN_USER has REGEN_TOOLCHAIN, then /usr/bin and
# /bin, as its PATH, and its HOME, TMPDIR and copied npmrc under the work
# directory, which is in REGEN_WORK_DIR.
WORK_ERE="$REGEN_WORK_DIR/lockfile-regen\\.[^/ ]+"
AS_USER="^sudo -n --preserve-env=[^ ]+ -u fake-regen-user -- env -u XDG_CONFIG_HOME -u XDG_CACHE_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME PATH=$REGEN_TOOLCHAIN:/usr/bin:/bin HOME=$WORK_ERE/home TMPDIR=$WORK_ERE/tmp (NPM_CONFIG_USERCONFIG=$WORK_ERE/npmrc )?"
for command in 'npm ci --ignore-scripts' 'npm install --package-lock-only --ignore-scripts' \
  'pnpm install --frozen-lockfile --ignore-scripts' 'pnpm install --lockfile-only --ignore-scripts'; do
  check "av: '$command' ran as REGEN_USER" grep -qE "${AS_USER}${command}$" "$FAKE_SUDO_LOG"
done
check "av: sudo keeps the exported variables by name, not by -E" \
  test -z "$(grep -E '^sudo -n ' "$FAKE_SUDO_LOG" | grep -E -- ' -u fake-regen-user -- env ' \
    | grep -vE -- '--preserve-env=([^ ]*,)?FAKE_PNPM_VERSION(,[^ ]*)? ')"
check "av: each lockfile was read back as REGEN_USER" \
  test "$(grep -cE "${AS_USER}/[^ ]*/cat -- [^ ]+/tree/apps/(frontend/package-lock\.json|web/pnpm-lock\.yaml)$" "$FAKE_SUDO_LOG")" = 2
check "av: every npm and pnpm call in the tree went through sudo" \
  test "$(grep -cE "^${TREE_ERE}/[^ ]+ (npm|pnpm) " "$FAKE_CALL_LOG")" = "$(grep -cE "${AS_USER}(npm|pnpm) " "$FAKE_SUDO_LOG")"
check "av: no npm or pnpm call ran outside the tree but from /" \
  test -z "$(grep -vE "^(${TREE_ERE}/[^ ]+|/) (npm|pnpm) " "$FAKE_CALL_LOG")"
check "av: the tree was handed to REGEN_USER first" \
  grep -qE "^sudo -n -- chown -R -- fake-regen-user $WORK_ERE$" <(head -n 1 "$FAKE_SUDO_LOG")
check "av: REGEN_USER's processes were killed, then none was found" \
  grep -qE '^sudo -n -u fake-regen-user -- /bin/sh -c kill -9 -1$' <(tail -n 3 "$FAKE_SUDO_LOG")
check "av: no process of REGEN_USER's was left" \
  grep -qE '^sudo -n -- pgrep -c -u fake-regen-user$' <(tail -n 2 "$FAKE_SUDO_LOG")
check "av: the work directory was removed" \
  grep -qE '^sudo -n -- rm -rf -- [^ ]+/lockfile-regen\.[^/ ]+$' <(tail -n 1 "$FAKE_SUDO_LOG")
check "av: npm lockfile regenerated" \
  grep -q '"sentinel": "fixed"' "$REPO_AV/apps/frontend/package-lock.json"
check "av: pnpm lockfile regenerated" \
  grep -q '^sentinel: fixed$' "$REPO_AV/apps/web/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (aw): a process REGEN_USER owns survives being killed -> exit 4
# ---------------------------------------------------------------
REPO_AW="$TMP/case-aw"
git_init_repo "$REPO_AW"
make_pnpm_manifest "$REPO_AW" "apps/web" "desync"
FAKE_PGREP_FINDS=1 run_case "aw: a process of REGEN_USER's survives" 4 "$REPO_AW"
check "aw: the error names REGEN_USER" \
  grep -qF '::error::A process fake-regen-user owns is still running after the regen.' <<< "$LAST_OUT"
FAKE_PGREP_FAILS=1 run_case "aw: a pgrep that counts nothing is no proof none is left" 4 "$REPO_AW"

# ---------------------------------------------------------------
# Case (ax): the checkout's git config cannot be written back -> exit 4
# ---------------------------------------------------------------
REPO_AX="$TMP/case-ax"
git_init_repo "$REPO_AX"
make_pnpm_manifest "$REPO_AX" "apps/web" "insync"
chmod 555 "$REPO_AX/.git"
run_case "ax: the git config cannot be written back" 4 "$REPO_AX"
chmod 755 "$REPO_AX/.git"
check "ax: the error names the git config" \
  grep -qF "::error::Could not write the git config of the checkout back to" <<< "$LAST_OUT"

# ---------------------------------------------------------------
# Case (ay): on Linux with useradd and passwordless sudo, a PR head's
# .pnpmfile.cjs run as a real unprivileged user runs sudo, writes to every
# directory on its PATH, the checkout's .git, node's directory, RUNNER_TEMP
# and the runner's file-command files by their real path, and starts a
# background process that writes once the regen has exited -> exit 0,
# every attempt fails, and the background process is killed before the
# regen exits
# ---------------------------------------------------------------
REAL_USER="lockfile-regen-test-$$"
if [ "$(uname -s)" != Linux ] || ! command -v useradd >/dev/null 2>&1 || ! sudo -n true 2>/dev/null; then
  echo "SKIP [ay: a pnpmfile run as a real unprivileged user] needs Linux, useradd and passwordless sudo"
elif ! sudo -n useradd --system --user-group --no-create-home --home-dir /nonexistent \
  --shell /usr/sbin/nologin "$REAL_USER"; then
  check "ay: the unprivileged user was created" false
else
  # The toolchain the new user runs with, which it cannot write: the fakes
  # and a copy of the real node, so node's own directory is the toolchain.
  REAL_ROOT="$TMP/case-ay-fakes"
  make_fake_npm "$REAL_ROOT"
  make_fake_pnpm "$REAL_ROOT"
  cp "$REAL_NODE" "$REAL_ROOT/bin/node"
  CONFINE="$TMP/case-ay-runner"
  mkdir -p "$CONFINE/runner-temp/_runner_file_commands" "$CONFINE/work"
  for name in set_env set_output add_path; do
    : > "$CONFINE/runner-temp/_runner_file_commands/$name"
  done
  # The fakes and the pnpmfile run as the new user: it traverses the
  # temp dir and appends to the call log and the background process's log.
  chmod 755 "$TMP"
  : > "$CONFINE/late.log"
  chmod 666 "$FAKE_CALL_LOG" "$CONFINE/late.log"
  if ! sudo -n -u "$REAL_USER" -- env "PATH=$REAL_ROOT/bin" node -e 0 2>/dev/null; then
    echo "SKIP [ay: a pnpmfile run as a real unprivileged user] the new user cannot run the toolchain's node"
  else
    REPO_AY="$TMP/case-ay"
    git_init_repo "$REPO_AY"
    make_pnpm_manifest "$REPO_AY" "." "desync" "pnpm@10.4.1"
    CONFINE_CHECKOUT="$REPO_AY"
    CONFINE_SUDO_MARKER="$CONFINE/sudo-ran"
    CONFINE_RUNNER_FILES="$CONFINE/runner-temp/_runner_file_commands"
    CONFINE_LATE_LOG="$CONFINE/late.log"
    # Created once the regen has exited; the background process writes
    # its log only once it sees it, so it writes only if it outlived the
    # regen.
    CONFINE_DONE="$CONFINE/regen-done"
    export CONFINE_CHECKOUT CONFINE_SUDO_MARKER CONFINE_RUNNER_FILES CONFINE_LATE_LOG CONFINE_DONE
    printf '%s\n' \
      'const fs = require("fs");' \
      'const path = require("path");' \
      'const { spawn, spawnSync } = require("child_process");' \
      'const env = process.env;' \
      'const attempt = (write) => { try { write(); } catch (e) {} };' \
      'fs.appendFileSync(env.FAKE_CALL_LOG, "pnpmfile user " + require("os").userInfo().username + "\n");' \
      'spawnSync("sudo", ["-n", "touch", env.CONFINE_SUDO_MARKER]);' \
      'const dirs = env.PATH.split(":").concat([path.dirname(process.execPath), env.RUNNER_TEMP]);' \
      'for (const dir of dirs) {' \
      '  fs.appendFileSync(env.FAKE_CALL_LOG, "pnpmfile tried " + dir + "\n");' \
      '  attempt(() => fs.writeFileSync(path.join(dir, "confine-planted"), "x"));' \
      '}' \
      'for (const name of fs.readdirSync(env.CONFINE_RUNNER_FILES)) {' \
      '  attempt(() => fs.appendFileSync(path.join(env.CONFINE_RUNNER_FILES, name), "ESCAPED=1\n"));' \
      '}' \
      'attempt(() => fs.writeFileSync(env.CONFINE_CHECKOUT + "/.git/hooks/pre-commit", "#!/bin/sh\n", { mode: 0o755 }));' \
      'attempt(() => fs.appendFileSync(env.CONFINE_CHECKOUT + "/.git/config", "[core]\n\tfsmonitor = true\n"));' \
      'attempt(() => fs.writeFileSync(env.CONFINE_CHECKOUT + "/planted", "x"));' \
      'const late = "while [ ! -e " + JSON.stringify(env.CONFINE_DONE) + " ]; do sleep 0.2; done; echo late >> " + JSON.stringify(env.CONFINE_LATE_LOG);' \
      'spawn("sh", ["-c", late], { detached: true, stdio: "ignore" }).unref();' \
      'module.exports = {};' \
      > "$REPO_AY/.pnpmfile.cjs"
    git -C "$REPO_AY" add .pnpmfile.cjs
    git -C "$REPO_AY" commit -q -m "add a pnpmfile"
    cp "$REPO_AY/.git/config" "$CONFINE/config.before"
    FAKE_BIN="$REAL_ROOT/bin" REGEN_USER="$REAL_USER" RUNNER_TEMP="$CONFINE/runner-temp" \
      REGEN_TOOLCHAIN="$REAL_ROOT/bin" REGEN_WORK_DIR="$CONFINE/work" \
      run_case "ay: a pnpmfile run as a real unprivileged user" 0 "$REPO_AY"
    : > "$CONFINE_DONE"
    check "ay: the pnpmfile ran as the unprivileged user" \
      grep -qxF "pnpmfile user $REAL_USER" "$FAKE_CALL_LOG"
    check "ay: sudo ran nothing for the pnpmfile" test ! -e "$CONFINE_SUDO_MARKER"
    check "ay: the pnpmfile tried the toolchain, its PATH" \
      grep -qxF "pnpmfile tried $REAL_ROOT/bin" "$FAKE_CALL_LOG"
    planted=false
    while IFS= read -r dir; do
      if [ -e "$dir/confine-planted" ]; then
        planted=true
      fi
    done < <(sed -n 's/^pnpmfile tried //p' "$FAKE_CALL_LOG")
    check "ay: no directory on its PATH, the toolchain or RUNNER_TEMP gained a file" test "$planted" = false
    check "ay: no runner file gained a line" \
      test -z "$(cat "$CONFINE_RUNNER_FILES"/*)"
    check "ay: no hook was planted in the checkout" test ! -e "$REPO_AY/.git/hooks/pre-commit"
    check "ay: .git/config holds its pre-regen bytes" cmp -s "$CONFINE/config.before" "$REPO_AY/.git/config"
    check "ay: nothing was planted in the checkout" test ! -e "$REPO_AY/planted"
    check "ay: pnpm lockfile regenerated in the checkout" \
      grep -q '^sentinel: fixed$' "$REPO_AY/pnpm-lock.yaml"
    check "ay: no process of the unprivileged user's is left" \
      test -z "$(pgrep -u "$REAL_USER")"
    sleep 2
    check "ay: the background process never wrote" test ! -s "$CONFINE_LATE_LOG"
  fi
  # pkill exits 1 when the regen left no process to kill.
  sudo -n pkill -KILL -u "$REAL_USER" || true
  sudo -n userdel "$REAL_USER"
  chmod 644 "$FAKE_CALL_LOG"
fi

# ---------------------------------------------------------------
# Case (az): the pinned pnpm cannot be installed, and an npm lockfile is a
# fixable desync -> exit 5, since the only lockfile left alone is so for
# want of a tool
# ---------------------------------------------------------------
REPO_AZ="$TMP/case-az"
git_init_repo "$REPO_AZ"
make_manifest "$REPO_AZ" "apps/frontend" "desync"
make_pnpm_manifest "$REPO_AZ" "apps/web" "desync" "pnpm@9.15.0"
FAKE_NPM_INSTALL_FAILS=1 run_case "az: an uninstallable pnpm beside a fixable desync" 5 "$REPO_AZ"
check "az: the npm lockfile was regenerated" \
  grep -q '"sentinel": "fixed"' "$REPO_AZ/apps/frontend/package-lock.json"
check "az: pnpm lockfile not regenerated" \
  grep -q '^sentinel: desync$' "$REPO_AZ/apps/web/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (ba): as (az), and a third lockfile is unfixable -> exit 1
# ---------------------------------------------------------------
REPO_BA="$TMP/case-ba"
git_init_repo "$REPO_BA"
make_manifest "$REPO_BA" "apps/frontend" "desync"
make_manifest "$REPO_BA" "apps/backend" "hard-desync"
make_pnpm_manifest "$REPO_BA" "apps/web" "desync" "pnpm@9.15.0"
FAKE_NPM_INSTALL_FAILS=1 run_case "ba: an uninstallable pnpm beside an unfixable lockfile" 1 "$REPO_BA"

# ---------------------------------------------------------------
# Case (bb): the tarball of a pnpm pinned with a sha512 hash cannot be
# fetched -> exit 5, no pnpm install run
# ---------------------------------------------------------------
REPO_BB="$TMP/case-bb"
git_init_repo "$REPO_BB"
make_pnpm_manifest "$REPO_BB" "apps/web" "desync" "pnpm@9.15.0+sha512.$TARBALL_SHA512"
FAKE_NPM_INSTALL_FAILS=1 run_case "bb: a hash-pinned pnpm cannot be fetched" 5 "$REPO_BB"
check_lacks "bb: no pnpm install ran" ' pnpm install' "$FAKE_CALL_LOG"

# ---------------------------------------------------------------
# Case (bc): no dasel can be installed, and an npm lockfile is unfixable ->
# exit 1
# ---------------------------------------------------------------
REPO_BC="$TMP/case-bc"
make_root_pnpm_repo "$REPO_BC" "pnpm@9.15.0"
make_manifest "$REPO_BC" "apps/backend" "hard-desync"
PATH="$NO_DASEL_PATH" run_case "bc: no dasel beside an unfixable lockfile" 1 "$REPO_BC"

# Failures in which npm and pnpm got no answer: npm's from npm 10 on and
# before, and pnpm's from pnpm 12 on, which wraps its message, and before.
NPM_NO_ANSWER=(
  "npm error code ENOTFOUND
npm error network request to https://registry.example.invalid/left-pad failed"
  "npm ERR! code ECONNRESET
npm ERR! network aborted"
  "npm error code FETCH_ERROR
npm error network timeout at: https://registry.example.invalid/left-pad"
  "npm error code E401
npm error 401 Unauthorized - GET https://registry.example.invalid/left-pad"
  "npm error code E403"
  "npm error code E429"
  "npm error code E503"
)
PNPM_NO_ANSWER=(
  " ERR_PNPM_FETCH_401  GET https://registry.example.invalid/left-pad: Unauthorized - 401"
  "$(printf '\342\200\211ERR_PNPM_FETCH_503\342\200\211') GET https://registry.example.invalid/left-pad: Service Unavailable - 503"
  "[ERR_PNPM_META_FETCH_FAIL] GET https://registry.example.invalid/left-pad: request failed, reason: getaddrinfo ENOTFOUND"
  " ECONNREFUSED  request to https://registry.example.invalid/left-pad.tgz failed"
  " ERROR  fetch failed"
  "Error: ERR_PNPM_FETCH_403

  × installing dependencies"
  "Error: ERR_PNPM_RESOLVING_NPM_RESOLVER_NETWORK_ERROR

  ╰─▶ Failed to fetch metadata from https://registry.example.invalid/left-pad:
      error sending request"
  "Error: ERR_PNPM_TARBALL_FETCH_TARBALL"
  "Error: ERR_PNPM_TARBALL_HTTP_STATUS

  ╰─▶ Tarball server returned HTTP 401 for https://registry.example.invalid/x"
  "Error: ERR_PNPM_META_FETCH_FAIL

  ╰─▶ ERR_PNPM_RESOLVING_NPM_RESOLVER_NETWORK_ERROR: Failed to fetch metadata
      from https://registry.example.invalid/x: HTTP status server error (503
      Service Unavailable)"
)
# Failures that say something about the lockfile or its manifest.
NPM_ANSWER=(
  "$NPM_404"
  "npm error code ETARGET
npm error notarget No matching version found for left-pad@99.0.0."
  "npm error code ERESOLVE"
  "npm warn retry of https://registry.example.invalid/x failed with ECONNRESET
$NPM_404"
)
PNPM_ANSWER=(
  "$PNPM_404"
  " WARN  GET https://registry.example.invalid/x error (ECONNRESET). Will retry in 10 seconds. 2 retries left.
$PNPM_404"
  " ERR_PNPM_NO_MATCHING_VERSION  No matching version found for left-pad@99.0.0"
  "Error: ERR_PNPM_TARBALL_HTTP_STATUS

  ╰─▶ Tarball server returned HTTP
      404 for https://registry.example.invalid/x"
  "Error: ERR_PNPM_META_FETCH_FAIL

  ╰─▶ ERR_PNPM_RESOLVING_NPM_RESOLVER_NETWORK_ERROR: Failed to fetch metadata
      from https://registry.example.invalid/x: HTTP status client error (404
      Not Found)"
)

# failure_repos <case> <sentinel>: make $TMP/case-<case>-npm, with an npm
# lockfile carrying <sentinel>, and $TMP/case-<case>-pnpm, with a pnpm one.
failure_repos() {
  git_init_repo "$TMP/case-$1-npm"
  make_manifest "$TMP/case-$1-npm" "apps/frontend" "$2"
  git_init_repo "$TMP/case-$1-pnpm"
  make_pnpm_manifest "$TMP/case-$1-pnpm" "apps/web" "$2"
}

# ---------------------------------------------------------------
# Case (bf): the replay gets no answer from the registry or the network ->
# exit 5, no regen run
# ---------------------------------------------------------------
failure_repos bf replay-fails
for failure in "${NPM_NO_ANSWER[@]}"; do
  FAKE_FAILURE="$failure" run_case "bf: npm ci fails with '${failure%%$'\n'*}'" 5 "$TMP/case-bf-npm"
  check_lacks "bf: no npm regen ran" '--package-lock-only' "$FAKE_CALL_LOG"
done
for failure in "${PNPM_NO_ANSWER[@]}"; do
  FAKE_FAILURE="$failure" run_case "bf: the frozen install fails with '${failure%%$'\n'*}'" 5 "$TMP/case-bf-pnpm"
  check_lacks "bf: no pnpm regen ran" '--lockfile-only' "$FAKE_CALL_LOG"
done
check "bf: the error names the lockfile and the registry" \
  grep -qF '::error file=apps/web/pnpm-lock.yaml::The registry or the network gave no answer' <<< "$LAST_OUT"

# ---------------------------------------------------------------
# Case (bg): the replay fails on a definite answer -> exit 1
# ---------------------------------------------------------------
failure_repos bg replay-fails
for failure in "${NPM_ANSWER[@]}"; do
  FAKE_FAILURE="$failure" run_case "bg: npm ci fails with '${failure%%$'\n'*}'" 1 "$TMP/case-bg-npm"
done
for failure in "${PNPM_ANSWER[@]}"; do
  FAKE_FAILURE="$failure" run_case "bg: the frozen install fails with '${failure%%$'\n'*}'" 1 "$TMP/case-bg-pnpm"
done

# ---------------------------------------------------------------
# Case (bh): the regen of a desynced lockfile gets no answer from the
# registry or the network -> exit 5, the lockfile not rewritten
# ---------------------------------------------------------------
failure_repos bh regen-fails
FAKE_FAILURE="${NPM_NO_ANSWER[0]}" run_case "bh: the npm regen gets no answer" 5 "$TMP/case-bh-npm"
check "bh: the npm regen ran" grep -qF 'npm install --package-lock-only' "$FAKE_CALL_LOG"
check "bh: npm lockfile not rewritten" \
  grep -q '"sentinel": "regen-fails"' "$TMP/case-bh-npm/apps/frontend/package-lock.json"
FAKE_FAILURE="${PNPM_NO_ANSWER[0]}" run_case "bh: the pnpm regen gets no answer" 5 "$TMP/case-bh-pnpm"
check "bh: the pnpm regen ran" grep -qF 'pnpm install --lockfile-only' "$FAKE_CALL_LOG"
check "bh: pnpm lockfile not rewritten" \
  grep -q '^sentinel: regen-fails$' "$TMP/case-bh-pnpm/apps/web/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (bi): the regen fails on a definite answer -> exit 1
# ---------------------------------------------------------------
failure_repos bi regen-fails
FAKE_FAILURE="$NPM_404" run_case "bi: the npm regen finds no such package" 1 "$TMP/case-bi-npm"
FAKE_FAILURE="$PNPM_404" run_case "bi: the pnpm regen finds no such package" 1 "$TMP/case-bi-pnpm"

# ---------------------------------------------------------------
# Case (bj): the replay of the regenerated lockfile gets no answer from the
# registry or the network -> exit 5, the lockfile not rewritten
# ---------------------------------------------------------------
failure_repos bj regen-then-replay-fails
FAKE_FAILURE="${NPM_NO_ANSWER[0]}" run_case "bj: npm's second replay gets no answer" 5 "$TMP/case-bj-npm"
check "bj: npm lockfile not rewritten" \
  grep -q '"sentinel": "regen-then-replay-fails"' "$TMP/case-bj-npm/apps/frontend/package-lock.json"
FAKE_FAILURE="${PNPM_NO_ANSWER[0]}" run_case "bj: pnpm's second replay gets no answer" 5 "$TMP/case-bj-pnpm"
check "bj: pnpm lockfile not rewritten" \
  grep -q '^sentinel: regen-then-replay-fails$' "$TMP/case-bj-pnpm/apps/web/pnpm-lock.yaml"

# ---------------------------------------------------------------
# Case (bk): a replay gets no answer from the registry, and another lockfile
# is unfixable -> exit 1
# ---------------------------------------------------------------
REPO_BK="$TMP/case-bk"
git_init_repo "$REPO_BK"
make_manifest "$REPO_BK" "apps/frontend" "replay-fails"
make_manifest "$REPO_BK" "apps/backend" "hard-desync"
FAKE_FAILURE="${NPM_NO_ANSWER[0]}" run_case "bk: no answer beside an unfixable lockfile" 1 "$REPO_BK"

# ---------------------------------------------------------------
# Case (bl): the regenerated lockfile replays cleanly but cannot be written
# into the checkout -> exit 5, the lockfile not rewritten
# ---------------------------------------------------------------
REPO_BL="$TMP/case-bl"
git_init_repo "$REPO_BL"
make_manifest "$REPO_BL" "apps/frontend" "desync"
FAKE_CHOWN_LOCKS="$REPO_BL/apps/frontend/package-lock.json" \
  run_case "bl: the lockfile cannot be written" 5 "$REPO_BL"
check "bl: lockfile not rewritten" \
  grep -q '"sentinel": "desync"' "$REPO_BL/apps/frontend/package-lock.json"

# ---------------------------------------------------------------
# Case (bn): a desynced lockfile is a symlink in the checkout -> exit 1, the
# file it names not rewritten
# ---------------------------------------------------------------
REPO_BN="$TMP/case-bn"
git_init_repo "$REPO_BN"
make_manifest "$REPO_BN" "apps/frontend" "desync"
mv "$REPO_BN/apps/frontend/package-lock.json" "$REPO_BN/apps/frontend/linked-lock.json"
ln -s linked-lock.json "$REPO_BN/apps/frontend/package-lock.json"
git -C "$REPO_BN" add -A
git -C "$REPO_BN" commit -q -m "make the lockfile a symlink"
run_case "bn: the lockfile is a symlink" 1 "$REPO_BN"
check "bn: the symlink's target not rewritten" \
  grep -q '"sentinel": "desync"' "$REPO_BN/apps/frontend/linked-lock.json"

# ---------------------------------------------------------------
# Summary
# ---------------------------------------------------------------
echo ""
echo "Results: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then
  exit 1
fi
exit 0
