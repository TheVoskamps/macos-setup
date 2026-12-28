#!/usr/bin/env bash
#
# auto-rebase-lockfile-regen.sh
#
# Shipped byte-for-byte by this repo's converger (src/converge/files.ts's
# SCRIPTS) into the target repo at
# .github/scripts/auto-rebase-lockfile-regen.sh. It has NO placeholders.
#
# Regenerate npm and pnpm lockfiles that are desynced from their
# manifest, the single most common Dependabot failure: package.json
# bumped, but package-lock.json / pnpm-lock.yaml not regenerated to
# match, so the dependency-install gate (`npm ci --ignore-scripts` /
# `pnpm install --frozen-lockfile --ignore-scripts`) fails. This is the
# shape of the recurring DIRTY Dependabot PRs.
#
# The caller (.github/workflows/auto-rebase-prs.yml) runs this with the
# PR head branch already checked out. This script does NOT commit, push,
# or move a ref. Its git commands are `git ls-files`, to find and copy the
# tracked tree, and `git rev-parse`, to find the checkout's git config,
# which it writes back on exit. In the checkout's working tree it writes
# only the regenerated lockfiles, and it reports, via its exit code,
# whether a commit-and-force-push is warranted.
#
# Every npm and pnpm command against the PR head runs as REGEN_USER, an
# unprivileged user the caller creates, through `sudo -u`, with
# REGEN_TOOLCHAIN then /usr/bin and /bin as its PATH, in a copy of the
# checkout's tracked files with no .git, under a directory the user owns,
# made in REGEN_WORK_DIR, that also holds the HOME and TMPDIR they run with
# and a copy of the NPM_CONFIG_USERCONFIG file the user can read. As the
# caller creates and checks it, that user has no sudo rights and cannot
# write the checkout, REGEN_TOOLCHAIN, REGEN_WORK_DIR or any directory above
# it, /usr/bin, /bin, a directory on PATH, what an entry in one resolves to,
# or $RUNNER_TEMP, so code a PR head's pnpmfile runs here cannot change what
# a later command runs. The node, npm and pnpm this script runs as its own
# user are REGEN_TOOLCHAIN's too. Each regenerated lockfile is read as that
# user and written into the checkout by this script's own user, and none is
# written through a symlink in the checkout. On exit, before
# anything else, every process the user owns is killed, so none outlives
# this script. Every git command this script runs passes
# `-c core.hooksPath=/dev/null` and runs with GIT_CONFIG_GLOBAL=/dev/null
# and GIT_CONFIG_NOSYSTEM=1, and it points GITHUB_ENV, GITHUB_PATH and
# GITHUB_OUTPUT at /dev/null before any npm or pnpm runs. It reads the
# checkout's git config into memory before any npm or pnpm runs and
# writes it back byte for byte on exit, so a `core.fsmonitor`, a filter
# driver or a `url.*.insteadOf` written there never applies to a later git
# command.
#
# Acts ONLY when the desync is LOCKFILE-ONLY (the guardrail):
#   - A manifest whose replay fails with its package manager's
#     lockfile-out-of-sync signature is regenerated:
#       npm:  replay `npm ci --ignore-scripts`, regen
#             `npm install --package-lock-only --ignore-scripts`.
#       pnpm: replay `pnpm install --frozen-lockfile --ignore-scripts`,
#             regen `pnpm install --lockfile-only --ignore-scripts`.
#     --ignore-scripts is the bundled-dep / lifecycle-script caveat: a
#     fresh worktree has no node_modules, so a postinstall like
#     `quasar prepare` would fail, and it matches the gate's own replay.
#     It does not stop pnpm loading a PR head's `.pnpmfile.cjs`, whose
#     hooks run in pnpm's process, as REGEN_USER, and can read the
#     CodeArtifact token.
#     Skipping the pnpmfile is no option: pnpm 9 and 10 then leave the
#     lockfile's `pnpmfileChecksum` uncomputed, so the frozen replay of an
#     in-sync lockfile in a repo with a pnpmfile fails with
#     ERR_PNPM_LOCKFILE_CONFIG_MISMATCH.
#   - If the regenerated lockfile then replays cleanly, the desync was
#     lockfile-only and the regen fixed it: record CHANGED.
#   - If it replays cleanly but cannot be written into the checkout, the
#     lockfile is UNCHECKED: the runner failed, not the lockfile. One that
#     is a symlink in the checkout is UNFIXABLE, since none is written
#     through a symlink.
#   - If the replay or the regen gets no answer from the registry or the
#     network (a connection that fails, a refused credential, a server
#     error), the lockfile is UNCHECKED: that says nothing about it. An
#     answer that a package or version does not exist does say something
#     about it, so that failure is one of the next kind. So is git
#     failing to fetch a dependency, whatever the reason.
#   - If the replay otherwise fails with something OTHER than the desync
#     signature (e.g. a genuinely unresolvable manifest), OR the regen
#     fails or does not make the replay pass, this is NOT a fixable
#     lockfile-only desync: record UNFIXABLE and exit non-zero so the
#     caller commits nothing.
#     Regenerating a lockfile cannot fix an unsatisfiable manifest, and
#     guessing a manifest resolution is not safe.
#   - The root's pnpm is the one the checked-out tree's root package.json
#     pins, as the TOOLCHAIN_VERSIONS script reports it, run against this
#     working tree. A lockfile whose nearest `packageManager` below the
#     root, or failing that the root's pnpm, pins a different pnpm version
#     than REGEN_TOOLCHAIN's is replayed and regenerated with the pinned
#     version, which this script installs for it with npm, since a
#     lockfile regenerated by another pnpm is not the one the project
#     would write. So is a lockfile whose pin names a pnpm version where no
#     pnpm can be run. Where that install fails, the lockfile is
#     UNCHECKED, with an error naming it and the pinned version, and no
#     pnpm install runs for it: a tool that cannot be installed says
#     nothing about the lockfile. A pin that is not a release version is
#     not installed, and its lockfile is UNFIXABLE, with the same error.
#     A pin carrying a sha512 hash -- a nested
#     `+sha512.<hex>`, or the root's, as the TOOLCHAIN_VERSIONS script
#     reports it -- is installed only from a tarball `npm pack` fetched
#     whose SHA-512 is that hex; on a mismatch nothing is installed and
#     the lockfile is UNFIXABLE, with an error naming it, the pinned
#     version and the mismatch. Where no pnpm can be run and nothing pins
#     one for a lockfile, the lockfile is UNFIXABLE, with an error naming
#     it and saying to pin pnpm in the root package.json's
#     `packageManager`, and no pnpm is installed for it. Where the
#     TOOLCHAIN_VERSIONS script rejects the root's pnpm pin, or fails,
#     every pnpm lockfile is UNFIXABLE, with an error naming the root
#     package.json, and no pnpm install runs. Where no dasel is on PATH
#     for the TOOLCHAIN_VERSIONS script and the INSTALL_DASEL script fails
#     to install one, every pnpm lockfile is UNCHECKED, whatever its
#     `packageManager` pins, with an error saying dasel could not be
#     installed, and no pnpm install runs. One whose directory also tracks
#     a package-lock.json is UNFIXABLE even then.
#   - A directory tracking both package-lock.json and pnpm-lock.yaml is
#     UNFIXABLE and neither lockfile is regenerated: which one the
#     project means is not this script's call.
#
# pip is intentionally out of scope: pip does not use a lockfile the way
# npm does, and a pip gate failure is an unresolvable pin set (NOT
# lockfile-only), which no regeneration fixes. yarn lockfile regeneration
# is out of scope too.
#
# Why force-push-and-re-run is sufficient verification: a bad regen
# cannot slip through. The caller's force-push re-triggers the
# dependency-install gate (and any build gate); a still-broken lockfile
# fails the gate again and the PR stays red rather than merging. So this
# script does not need to pre-prove its own output beyond the local
# replay.
#
# Inputs: the current working tree / checkout; TOOLCHAIN_VERSIONS, the
# path of a toolchain-versions.sh; INSTALL_DASEL, the path of an
# install-dasel.sh; REGEN_USER, the user npm and pnpm run as;
# REGEN_TOOLCHAIN, a directory holding the node and npm, and the pnpm
# where one is set up, that npm and pnpm run with, which REGEN_USER cannot
# write; and REGEN_WORK_DIR, a directory this script's user owns and no
# other user can write, at any level, under which the copy of the tree
# npm and pnpm run in is made and a pinned pnpm is fetched and installed.
# The workflow takes the two scripts from the default branch. `sudo` runs
# by name from PATH, and this script's own user must be able to run any
# command through it without a password.
# Where the tree tracks a pnpm lockfile, this script runs
# TOOLCHAIN_VERSIONS once against the working tree, before any pnpm runs,
# and takes the root's pnpm from its `pnpm`, `pnpm_sha512` and
# `pnpm_rejected` keys, which it reads from the root package.json's
# `devEngines.packageManager` or `packageManager`. That script needs
# dasel: where none is on PATH, this script runs INSTALL_DASEL first, and
# does not run TOOLCHAIN_VERSIONS where that fails or leaves none on PATH.
# Where the tree tracks no pnpm lockfile, neither runs. The script never
# reads the root package.json itself.
# `npm`, `pnpm`, and `node` run by name with REGEN_TOOLCHAIN first on
# PATH, but for a pnpm this script installs, which runs by its own path;
# no environment variable substitutes another binary for any of them.
#
# Output: human-readable progress on stdout. The machine-readable result
# is the exit code.
#
# Exit codes:
#   0 -- at least one lockfile was regenerated and now replays cleanly,
#        and none is unfixable or unchecked. The caller should commit the
#        changed lockfile(s) and force-push.
#   1 -- at least one lockfile is UNFIXABLE: its replay failed without
#        the desync signature, its regen command failed or its regen did
#        not make the replay pass, each for a reason other than the
#        registry or network failure of 5, no pnpm can be run and nothing
#        pins one for it, a nested `packageManager` field cannot be read or
#        carries a sha512 hash that is not `+sha512.<hex>`, the
#        TOOLCHAIN_VERSIONS script rejects the root's pnpm pin or fails,
#        its pin is not a pnpm release version or names one whose tarball
#        does not match the pin's hash, it is a symlink in the checkout
#        and its regenerated copy replays cleanly, or its directory tracks
#        both package-lock.json and pnpm-lock.yaml. It wins over 5 where
#        both apply.
#        The caller MUST NOT push.
#   3 -- nothing to do: every npm and pnpm manifest already replays
#        cleanly (no desync). The caller should not commit or push.
#   2 -- usage / environment error: TOOLCHAIN_VERSIONS, INSTALL_DASEL,
#        REGEN_USER, REGEN_TOOLCHAIN or REGEN_WORK_DIR is unset or
#        empty, the checkout's git config could not be read, or the
#        tracked tree could not be copied or handed to REGEN_USER. No npm
#        or pnpm ran against the PR head.
#   4 -- the regen could not be contained: a process REGEN_USER owns
#        survived being killed, or the checkout's git config could not be
#        written back. The caller MUST run no further git command.
#   5 -- at least one lockfile is UNCHECKED, and none is unfixable: dasel
#        could not be installed for the TOOLCHAIN_VERSIONS script, the
#        pnpm the lockfile's pin names could not be installed, npm or
#        pnpm got no answer from the registry or the network, a refused
#        credential included, while replaying or regenerating the lockfile,
#        or the regenerated lockfile replayed cleanly but could not be
#        written into the checkout, where it is no symlink. None of these
#        shows a lockfile a regen cannot fix. The caller MUST NOT push,
#        even where another lockfile was regenerated.
#
# Used by .github/workflows/auto-rebase-prs.yml. Self-tested by
# .github/scripts/test-auto-rebase-lockfile-regen.sh.

set -uo pipefail

if [ -z "${TOOLCHAIN_VERSIONS:-}" ]; then
  echo "::error::TOOLCHAIN_VERSIONS is unset; it names the toolchain-versions.sh that reports the root's pnpm." >&2
  exit 2
fi
if [ -z "${INSTALL_DASEL:-}" ]; then
  echo "::error::INSTALL_DASEL is unset; it names the install-dasel.sh that installs the dasel toolchain-versions.sh needs." >&2
  exit 2
fi
if [ -z "${REGEN_USER:-}" ]; then
  echo "::error::REGEN_USER is unset; it names the unprivileged user npm and pnpm run as." >&2
  exit 2
fi
if [ -z "${REGEN_TOOLCHAIN:-}" ]; then
  echo "::error::REGEN_TOOLCHAIN is unset; it names the directory holding the node, npm and pnpm the regen runs." >&2
  exit 2
fi
if [ -z "${REGEN_WORK_DIR:-}" ]; then
  echo "::error::REGEN_WORK_DIR is unset; it names the directory npm and pnpm run and a pinned pnpm is installed under." >&2
  exit 2
fi

# The cat REGEN_USER reads each regenerated lockfile back with, by the
# path this script's own PATH finds it at.
CAT="$(command -v cat)"

export GITHUB_ENV=/dev/null GITHUB_PATH=/dev/null GITHUB_OUTPUT=/dev/null

# Every git command here ignores hooks and the user, XDG and system git
# config, so none that a previous PR's code wrote would apply to it, were
# REGEN_USER able to write them.
git() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 command git -c core.hooksPath=/dev/null "$@"
}

# The matchers below feed `grep -q` through a process substitution, never
# a pipe: `grep -q` exits on its first match, a `printf` still writing
# into the pipe then dies of SIGPIPE, and pipefail turns a match into a
# failure (exit 141).

# Discover tracked lockfiles named exactly $1 at any depth: a file whose
# name only ends in it, such as old-package-lock.json, is not one. The
# match and the exclusions of generated/vendored trees are those of
# dependency-install-gate.sh, so the regen touches no lockfile the gate
# does not replay. `git ls-files` lists only tracked files, so gitignored
# generated manifests under node_modules/ / cdk.out/ / .build/ never
# appear; the grep is belt-and-suspenders in case any such path is ever
# force-added. Paths are NUL-terminated (`-z`), so git never quotes one
# and the grep's `^` anchors at the path's first character.
discover() {
  git ls-files -z ":(glob)**/$1" \
    | grep -zvE '(^|/)(node_modules|cdk\.out|\.build)/' || true
}

# Does `npm ci` output carry the lockfile-out-of-sync signature?
# npm reports a desynced package.json/package-lock.json with an EUSAGE
# error whose text is one of:
#   - "`npm ci` can only install packages when your package.json and
#      package-lock.json ... are in sync ..."
#   - "Missing: <pkg>@<ver> from lock file"
#   - "Invalid: lock file's <pkg>@... does not satisfy <pkg>@..."
# Any of these means the lockfile does not match the manifest -- exactly
# the lockfile-only desync this script is allowed to fix. Other npm
# failures (a registry 404, an unresolvable manifest, a network error)
# do NOT match, and no lockfile is regenerated for them;
# is_registry_failure tells which of them say nothing about the lockfile.
is_npm_desync() {
  local out="$1"
  grep -qE \
    'can only install packages when your package\.json and package-lock\.json|Missing: .* from lock file|Invalid: lock file' \
    < <(printf '%s' "$out")
}

# Does a pnpm frozen-lockfile replay carry the out-of-sync signature?
# Matched on the error code alone, never the message text after it.
is_pnpm_desync() {
  local out="$1"
  grep -q 'ERR_PNPM_OUTDATED_LOCKFILE' < <(printf '%s' "$out")
}

# The codes npm and pnpm fail with where the registry or the network gave
# no answer, as EREs. HTTP_NO_ANSWER holds the HTTP statuses that refuse or
# fail a request without saying whether the package exists, so never 404 or
# 410. NETWORK_CODES holds Node's and npm's own codes for a failed
# connection, a timeout, a TLS failure or a missing credential, which pnpm
# before 12 prints too. PNPM_NO_ANSWER holds pnpm's codes for an
# HTTP_NO_ANSWER status, a failed fetch, and an answer cut short or
# unreadable. PNPM_FETCH_FAILED holds the pnpm codes that cover any HTTP
# status, 404 included.
HTTP_NO_ANSWER='(400|401|402|403|407|408|425|429|5[0-9][0-9])'
NETWORK_CODES='EAI_AGAIN|EAI_FAIL|ECONNABORTED|ECONNREFUSED|ECONNRESET|EHOSTDOWN|EHOSTUNREACH|ENETDOWN|ENETRESET|ENETUNREACH|ENOTFOUND|EPIPE|EPROTO|ETIMEDOUT'
NETWORK_CODES="$NETWORK_CODES|E(CONNECTION|IDLE|RESPONSE|TRANSFER)TIMEOUT|ERR_SOCKET_TIMEOUT|ERR_STREAM_PREMATURE_CLOSE|FETCH_ERROR|UND_ERR_[A-Z_]+"
NETWORK_CODES="$NETWORK_CODES|ERR_(SSL|TLS)_[A-Z0-9_]+|CERT_[A-Z_]+|DEPTH_ZERO_SELF_SIGNED_CERT|SELF_SIGNED_CERT_IN_CHAIN|UNABLE_TO_[A-Z_]+|ENEEDAUTH|EAUTHUNKNOWN"
PNPM_NO_ANSWER="ERR_PNPM_(FETCH_$HTTP_NO_ANSWER|BROKEN_METADATA_JSON|BAD_TARBALL_SIZE|TARBALL_FETCH_TARBALL|RESOLVING_NPM_RESOLVER_(DECODE|BODY_READ)_ERROR)"
PNPM_FETCH_FAILED='ERR_PNPM_(META_FETCH_FAIL|TARBALL_HTTP_STATUS|RESOLVING_NPM_RESOLVER_NETWORK_ERROR)'

# is_registry_failure <output>: succeed when the npm or pnpm that printed
# <output> failed because the registry or the network gave it no answer, a
# refused credential included; fail when it was told that a package or
# version does not exist, or failed for any other reason.
# npm names its code on a line `npm error code <code>`, `npm ERR! code
# <code>` before npm 10. pnpm starts a line with its code, padded by spaces
# or in brackets, after `Error: ` from pnpm 12, and prints `ERROR` for an
# error with no code, such as undici's `fetch failed`. A code anywhere else
# is ignored: a retry that went on to succeed is logged with one. pnpm 12
# wraps its messages and draws a tree beside them, so an HTTP status is
# matched in the output with each run of bytes that are not printable ASCII
# made a space.
is_registry_failure() {
  local out="$1" text
  local pnpm_line='^(Error: |[^[:alnum:]]*)'
  if grep -qE "^npm (error|ERR!) code (E$HTTP_NO_ANSWER|$NETWORK_CODES)\$" < <(printf '%s\n' "$out") ||
    grep -qE "$pnpm_line($PNPM_NO_ANSWER|$NETWORK_CODES)([^[:alnum:]_]|\$)" < <(printf '%s\n' "$out") ||
    grep -qE '^[^[:alnum:]]*ERROR[^[:alnum:]]+fetch failed' < <(printf '%s\n' "$out"); then
    return 0
  fi
  text="$(printf '%s' "$out" | LC_ALL=C tr -cs '!-~' ' ')"
  grep -qE "$pnpm_line$PNPM_FETCH_FAILED([^[:alnum:]_]|\$)" < <(printf '%s\n' "$out") &&
    ! grep -qE '(HTTP |\()(404|410) ' < <(printf '%s\n' "$text")
}

MODE_NPM_CI=(npm ci --ignore-scripts)
MODE_NPM_REGEN=(npm install --package-lock-only --ignore-scripts)
# The pnpm arguments; select_pnpm picks the pnpm that runs them.
MODE_PNPM_CI=(install --frozen-lockfile --ignore-scripts)
MODE_PNPM_REGEN=(install --lockfile-only --ignore-scripts)

# The pnpm select_pnpm picked for the lockfile being checked.
PNPM_CMD=pnpm

# The directory each pinned pnpm is installed under, made under
# REGEN_WORK_DIR on first use and readable by REGEN_USER, which cannot
# write it; and WORK, the directory REGEN_USER owns, holding TREE, the
# copy of the tracked tree npm and pnpm run in, the HOME and TMPDIR they
# run with, and REGEN_NPMRC, the copy of the NPM_CONFIG_USERCONFIG file
# they read, where one is set.
# Both directories are removed on exit.
PINNED_PNPM_ROOT=""
WORK=""
TREE=""
REGEN_NPMRC=""

# The checkout's git config file, and its bytes, read before any npm or
# pnpm runs. The bytes are held in this process, never in a file.
GIT_CONFIG_FILE=""
SAVED_GIT_CONFIG=""

# The system directories that follow REGEN_TOOLCHAIN on the PATH npm and
# pnpm run with as REGEN_USER, so the git and sh a git dependency needs are
# found. Root owns them, and the caller checks that REGEN_USER cannot write
# either.
REGEN_SYSTEM_PATH=/usr/bin:/bin

# as_regen_user <command…>: run <command> as REGEN_USER, in the current
# directory, with this script's environment but for PATH, which is
# REGEN_TOOLCHAIN then REGEN_SYSTEM_PATH, the XDG base directories, which
# name this user's, and HOME, TMPDIR and NPM_CONFIG_USERCONFIG, which name
# WORK's. sudo keeps the environment through `--preserve-env=<names>`,
# naming every exported variable, since sudo-rs, the sudo of newer Ubuntu
# images, ignores `-E`.
as_regen_user() {
  local names
  names="$(compgen -e)"
  sudo -n --preserve-env="${names//$'\n'/,}" -u "$REGEN_USER" -- env \
    -u XDG_CONFIG_HOME -u XDG_CACHE_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME \
    "PATH=$REGEN_TOOLCHAIN:$REGEN_SYSTEM_PATH" "HOME=$WORK/home" "TMPDIR=$WORK/tmp" \
    ${REGEN_NPMRC:+"NPM_CONFIG_USERCONFIG=$REGEN_NPMRC"} \
    "$@"
}

# Set by the EXIT trap: KILLED once no process REGEN_USER owns is left,
# and UNCONTAINED when one is, or the git config is not written back.
KILLED=false
UNCONTAINED=false

# On exit, once npm or pnpm may have run as REGEN_USER, first kill every
# process it owns, in up to ten rounds, so one forking as fast as it is
# killed still counts as left, with the shell's kill, since the procps kill
# on ubuntu-latest rejects a pid of -1; none counts as left only once
# `pgrep -c` prints 0, so a failed sudo or pgrep, which prints no count,
# does not; then remove WORK and PINNED_PNPM_ROOT, and write the git
# config back. The config file is removed first, so a
# symlink planted in its place is replaced, not written through. A process
# left, or a config not written back, exits 4, once every other step has
# run.
trap '
  if [ -n "$WORK" ]; then
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      sudo -n -u "$REGEN_USER" -- /bin/sh -c "kill -9 -1" >/dev/null 2>&1
      if [ "$(sudo -n -- pgrep -c -u "$REGEN_USER" 2>/dev/null)" = 0 ]; then
        KILLED=true
        break
      fi
      sleep 0.5
    done
    if [ "$KILLED" != true ]; then
      echo "::error::A process $REGEN_USER owns is still running after the regen."
      UNCONTAINED=true
    fi
    if ! sudo -n -- rm -rf -- "$WORK"; then
      echo "::warning::Could not remove $WORK after the regen."
    fi
  fi
  if [ -n "$PINNED_PNPM_ROOT" ]; then
    rm -rf -- "$PINNED_PNPM_ROOT"
  fi
  if [ -n "$GIT_CONFIG_FILE" ]; then
    if ! rm -f -- "$GIT_CONFIG_FILE" || ! printf "%s" "$SAVED_GIT_CONFIG" > "$GIT_CONFIG_FILE"; then
      echo "::error::Could not write the git config of the checkout back to $GIT_CONFIG_FILE after the regen."
      UNCONTAINED=true
    fi
  fi
  if [ "$UNCONTAINED" = true ]; then
    exit 4
  fi
' EXIT

# Read discovered lockfiles into arrays. Avoid `mapfile` (bash 4+) so
# this script and its self-test also run under macOS bash 3.2.
NPM_LOCKFILES=()
while IFS= read -r -d '' line; do
  [ -z "$line" ] && continue
  NPM_LOCKFILES+=("$line")
done < <(discover package-lock.json)

PNPM_LOCKFILES=()
while IFS= read -r -d '' line; do
  [ -z "$line" ] && continue
  PNPM_LOCKFILES+=("$line")
done < <(discover pnpm-lock.yaml)

if [ "${#NPM_LOCKFILES[@]}" -eq 0 ] && [ "${#PNPM_LOCKFILES[@]}" -eq 0 ]; then
  echo "No npm or pnpm lockfiles discovered. Nothing to regenerate."
  exit 3
fi

if [ "${#NPM_LOCKFILES[@]}" -gt 0 ]; then
  echo "Discovered ${#NPM_LOCKFILES[@]} npm lockfile(s):"
  printf '  %s\n' "${NPM_LOCKFILES[@]}"
  echo
fi
if [ "${#PNPM_LOCKFILES[@]}" -gt 0 ]; then
  echo "Discovered ${#PNPM_LOCKFILES[@]} pnpm lockfile(s):"
  printf '  %s\n' "${PNPM_LOCKFILES[@]}"
  echo
fi

# Read with a trailing sentinel, since command substitution strips
# trailing newlines, and compared with the file, since it drops NUL bytes.
if ! config_file="$(git rev-parse --path-format=absolute --git-path config)" ||
  ! config_bytes="$(cat -- "$config_file" && printf x)" ||
  ! cmp -s "$config_file" <(printf '%s' "${config_bytes%x}"); then
  echo "::error::Could not read the checkout's git config to restore after the regen; regenerating nothing."
  exit 2
fi
SAVED_GIT_CONFIG="${config_bytes%x}"
GIT_CONFIG_FILE="$config_file"

# WORK, with the copy of the tracked tree every npm and pnpm command runs
# in, handed to REGEN_USER only once it is complete, and left traversable
# so this script can start each command in it. It is made in
# REGEN_WORK_DIR, so no directory above the tree is one REGEN_USER can
# plant a package.json, .npmrc or pnpm-workspace.yaml in for a later PR's
# npm or pnpm to find. Paths are NUL-terminated, so git quotes none. WORK
# is set only once the mktemp succeeds, so the EXIT trap acts on no
# directory but this one.
if ! work="$(mktemp -d "$REGEN_WORK_DIR/lockfile-regen.XXXXXX")"; then
  echo "::error::Could not make a directory to run npm and pnpm in; regenerating nothing."
  exit 2
fi
WORK="$work"
TREE="$WORK/tree"
if [ -n "${NPM_CONFIG_USERCONFIG:-}" ]; then
  REGEN_NPMRC="$WORK/npmrc"
fi
if ! chmod 755 "$WORK" || ! mkdir -- "$TREE" "$WORK/home" "$WORK/tmp" ||
  ! git ls-files -z | tar --null -T - -cf - | tar -xf - -C "$TREE" ||
  { [ -n "$REGEN_NPMRC" ] && ! cp -- "$NPM_CONFIG_USERCONFIG" "$REGEN_NPMRC"; } ||
  ! sudo -n -- chown -R -- "$REGEN_USER" "$WORK"; then
  echo "::error::Could not copy the tracked tree to run npm and pnpm in, or hand it to $REGEN_USER; regenerating nothing."
  exit 2
fi

# The root's pnpm, from the TOOLCHAIN_VERSIONS script run against this
# working tree: ROOT_PNPM is its `pnpm`, empty where the root pins none,
# ROOT_PNPM_SHA512 its `pnpm_sha512`, empty where that pin carries no
# hash, and ROOT_PNPM_FAILURE, when set, the error that leaves every pnpm
# lockfile unregenerated, with DASEL_MISSING true where that error is dasel
# not installing. Read once, before any pnpm runs, so no pnpmfile
# hook of this tree's has run when the script reads it. The script needs
# dasel, so where none is on PATH, INSTALL_DASEL installs it first.
ROOT_PNPM=""
ROOT_PNPM_SHA512=""
ROOT_PNPM_FAILURE=""
DASEL_MISSING=false
if [ "${#PNPM_LOCKFILES[@]}" -gt 0 ]; then
  if ! command -v dasel >/dev/null 2>&1; then
    echo "No dasel is on PATH for toolchain-versions.sh; installing it."
    if ! bash "$INSTALL_DASEL" || ! command -v dasel >/dev/null 2>&1; then
      ROOT_PNPM_FAILURE="dasel could not be installed, so toolchain-versions.sh cannot read the root package.json's pnpm pin"
      DASEL_MISSING=true
    fi
  fi
  if [ -z "$ROOT_PNPM_FAILURE" ]; then
    if toolchain_out="$(bash "$TOOLCHAIN_VERSIONS" .)"; then
      while IFS= read -r line; do
        case "$line" in
          pnpm=*) ROOT_PNPM="${line#pnpm=}" ;;
          pnpm_sha512=*) ROOT_PNPM_SHA512="${line#pnpm_sha512=}" ;;
          pnpm_rejected=true)
            ROOT_PNPM_FAILURE="toolchain-versions.sh rejected the pnpm pin in the root package.json; its warning names the field"
            ;;
        esac
      done < <(printf '%s\n' "$toolchain_out")
    else
      ROOT_PNPM_FAILURE="toolchain-versions.sh failed with exit $? reading the root package.json's pnpm pin"
    fi
  fi
  if [ -n "$ROOT_PNPM_FAILURE" ]; then
    ROOT_PNPM=""
  elif [ -n "$ROOT_PNPM" ]; then
    echo "The root package.json pins pnpm $ROOT_PNPM."
  else
    echo "The root package.json pins no pnpm."
  fi
  echo
fi

changed=()      # lockfiles regenerated and now replaying cleanly
unfixable=()    # lockfiles in a state the header lists under exit 1
unchecked=()    # lockfiles left for a later run: a tool did not install, the registry or network failed, or the write back failed

# Directories tracking both an npm and a pnpm lockfile, newline-joined.
MIXED_DIRS=""
if [ "${#NPM_LOCKFILES[@]}" -gt 0 ] && [ "${#PNPM_LOCKFILES[@]}" -gt 0 ]; then
  for npm_lock in "${NPM_LOCKFILES[@]}"; do
    for pnpm_lock in "${PNPM_LOCKFILES[@]}"; do
      if [ "$(dirname "$npm_lock")" = "$(dirname "$pnpm_lock")" ]; then
        dir="$(dirname "$npm_lock")"
        echo "::error file=$pnpm_lock::$dir tracks both package-lock.json and pnpm-lock.yaml; regenerating neither."
        unfixable+=("$npm_lock" "$pnpm_lock")
        MIXED_DIRS="$MIXED_DIRS$dir"$'\n'
      fi
    done
  done
fi

# is_mixed_dir <dir>: succeed when <dir> tracks both lockfiles. The loop
# above has already recorded both as unfixable, so check_lockfile skips it.
is_mixed_dir() {
  grep -qxF -- "$1" < <(printf '%s' "$MIXED_DIRS")
}

# nested_package_manager <dir>: print the `packageManager` field of the
# package.json nearest <dir>, walking up to but not including the working
# directory (the repo root), or nothing when no package.json on the way
# declares one. The root package.json is never read: the root's pnpm is
# ROOT_PNPM. Returns non-zero when a package.json on the way does not
# parse.
nested_package_manager() {
  local dir="$1" pm
  while [ "$dir" != "." ]; do
    if [ -f "$dir/package.json" ]; then
      pm="$(PATH="$REGEN_TOOLCHAIN" node -e '
        const manifest = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
        if (typeof manifest.packageManager === "string") process.stdout.write(manifest.packageManager);
      ' "$dir/package.json")" || return 1
      if [ -n "$pm" ]; then
        printf '%s' "$pm"
        return 0
      fi
    fi
    dir="$(dirname "$dir")"
  done
}

# sha512_hex <file>: print the lowercase hex SHA-512 of <file>.
sha512_hex() {
  PATH="$REGEN_TOOLCHAIN" node -e '
    const hash = require("crypto").createHash("sha512");
    process.stdout.write(hash.update(require("fs").readFileSync(process.argv[1])).digest("hex"));
  ' "$1"
}

# install_pinned_pnpm <lockfile> <version> <source> <sha512>: set PNPM_CMD
# to a pnpm at <version>, which <source> pins, installed with npm under
# PINNED_PNPM_ROOT, by this script's own user, so REGEN_USER can run it
# but not write it. Every npm call runs from / or from a fresh directory
# mktemp made under PINNED_PNPM_ROOT, which no other user can write at any
# level, with its config files pinned: the project's to that directory or
# ignored, the global one to a file that does not exist, and the user one
# to NPM_CONFIG_USERCONFIG's, or a file that does not exist. So no file
# another user wrote chooses the registry. Only a release
# version (MAJOR.MINOR.PATCH, no component with a leading zero, with an
# optional prerelease) is installed, so a pin naming a URL, a path or a
# dist-tag never fetches anything but a pnpm release, and the tarball
# `npm pack` writes is named by <version> as given. With no <sha512>,
# `pnpm@<version>` is installed the first time a lockfile pins it. With
# one, `npm pack`, run in a fresh directory, fetches the tarball into that
# directory on every npm version and runs nothing, and that tarball is
# installed only when its SHA-512 is <sha512>; on a mismatch, print an
# error naming <lockfile>, <version> and the mismatch, install nothing and
# return 1. On any other failure, or when the installed pnpm reports another
# version, print an error naming <lockfile>, <version> and <source>, and
# return 1 where <version> is not a release version and 2 otherwise.
install_pinned_pnpm() {
  local lockfile="$1" version="$2" source="$3" sha512="$4" prefix reported pack actual
  local release='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z.]+)?$'
  local failed="::error file=$lockfile::Could not install pnpm $version, which $source pins for $lockfile; running no pnpm install for it."
  local -a config
  if ! [[ "$version" =~ $release ]]; then
    echo "$failed"
    return 1
  fi
  if [ -z "$PINNED_PNPM_ROOT" ]; then
    if ! PINNED_PNPM_ROOT="$(mktemp -d "$REGEN_WORK_DIR/pnpm.XXXXXX")" || ! chmod 755 "$PINNED_PNPM_ROOT"; then
      PINNED_PNPM_ROOT=""
      echo "$failed"
      return 2
    fi
  fi
  config=(--userconfig "${NPM_CONFIG_USERCONFIG:-$PINNED_PNPM_ROOT/no-user-npmrc}"
    --globalconfig "$PINNED_PNPM_ROOT/no-global-npmrc")
  if [ -n "$sha512" ]; then
    echo "Fetching pnpm $version, which $source pins for $lockfile, to check it against its sha512 hash."
    if ! pack="$(mktemp -d "$PINNED_PNPM_ROOT/pack.XXXXXX")" || ! chmod 755 "$pack" ||
      ! ( cd "$pack" && PATH="$REGEN_TOOLCHAIN" npm pack "pnpm@$version" --prefix "$pack" "${config[@]}" ) ||
      ! actual="$(sha512_hex "$pack/pnpm-$version.tgz")"; then
      echo "$failed"
      return 2
    fi
    if [ "$actual" != "$(tr '[:upper:]' '[:lower:]' <<< "$sha512")" ]; then
      echo "::error file=$lockfile::The pnpm $version tarball does not match the sha512 hash $source pins for $lockfile; installing no pnpm and running no pnpm install for it."
      return 1
    fi
    prefix="$pack/prefix"
    if ! ( cd "$pack" && PATH="$REGEN_TOOLCHAIN" npm install --global --prefix "$prefix" "./pnpm-$version.tgz" --ignore-scripts "${config[@]}" ); then
      echo "$failed"
      return 2
    fi
  else
    prefix="$PINNED_PNPM_ROOT/$version"
    if [ ! -x "$prefix/bin/pnpm" ]; then
      echo "Installing pnpm $version, which $source pins for $lockfile."
      if ! ( cd / && PATH="$REGEN_TOOLCHAIN" npm install --global --prefix "$prefix" "pnpm@$version" --ignore-scripts "${config[@]}" ); then
        echo "$failed"
        return 2
      fi
    fi
  fi
  if ! reported="$( cd / && PATH="$REGEN_TOOLCHAIN" "$prefix/bin/pnpm" --version )" || [ "$reported" != "$version" ]; then
    echo "$failed"
    return 2
  fi
  PNPM_CMD="$prefix/bin/pnpm"
}

# select_pnpm <lockfile> <dir>: set PNPM_CMD to the pnpm that replays and
# regenerates <lockfile>. The pin is the nearest `packageManager` below
# the repo root for <dir> when a package.json there declares one, and
# otherwise the root's pnpm, ROOT_PNPM, which is empty where the root
# pins none. REGEN_TOOLCHAIN's pnpm is used when the pin names its
# version or names no pnpm, and the pinned version, which
# install_pinned_pnpm installs, when it names another or no pnpm can be
# run. When the root's pnpm could not be read, a nested field cannot be
# read or carries a sha512 hash that is not `+sha512.<hex>`, no pnpm can
# be run and nothing pins one, or the pinned pnpm cannot be installed,
# print an error naming <lockfile>, or the root package.json for the
# first, and fail: with install_pinned_pnpm's status where that failed, 2
# where dasel did not install, and 1 otherwise. REGEN_TOOLCHAIN's version
# is read outside the repo, so
# no project's `packageManager` can change which pnpm answers, and from
# stdout alone, so a warning pnpm or Node writes to stderr is never part
# of it.
select_pnpm() {
  local lockfile="$1" dir="$2" pm pinned="" sha512="" source="" installed
  PNPM_CMD=pnpm
  if [ -n "$ROOT_PNPM_FAILURE" ]; then
    echo "::error file=package.json::$ROOT_PNPM_FAILURE. Running no pnpm install for $lockfile."
    [ "$DASEL_MISSING" = true ] && return 2
    return 1
  fi
  if ! pm="$(nested_package_manager "$dir")"; then
    echo "::error file=$lockfile::Could not read the packageManager field for $lockfile; running no pnpm install for it."
    return 1
  fi
  if [ -n "$pm" ]; then
    case "$pm" in
      pnpm@*)
        # `packageManager` is `pnpm@<version>[+<integrity>]`, where the
        # integrity `sha512.<hex>` is checked on install. A suffix that
        # holds `sha512.` but is not `sha512.<hex>` is refused, as
        # toolchain-versions.sh refuses it on the root's pin.
        pinned="${pm#pnpm@}"
        case "$pinned" in
          *+*)
            if [[ ${pinned#*+} =~ ^sha512[.]([0-9A-Fa-f]+)$ ]]; then
              sha512="${BASH_REMATCH[1]}"
            elif [[ ${pinned#*+} == *sha512.* ]]; then
              echo "::error file=$lockfile::The packageManager pin $pm for $lockfile carries a sha512 hash that is not +sha512.<hex>; running no pnpm install for it."
              return 1
            fi
            ;;
        esac
        pinned="${pinned%%+*}"
        source=packageManager
        ;;
    esac
  elif [ -n "$ROOT_PNPM" ]; then
    pinned="$ROOT_PNPM"
    sha512="$ROOT_PNPM_SHA512"
    source="the root package.json"
  fi
  installed="$( cd / && PATH="$REGEN_TOOLCHAIN" pnpm --version )" || installed=""
  if [ -z "$source" ]; then
    if [ -z "$installed" ]; then
      echo "::error file=$lockfile::No pnpm could be run for $lockfile, and no packageManager pins one for it; pin pnpm in the root package.json's packageManager. Running no pnpm install for it."
      return 1
    fi
    return 0
  fi
  if [ -z "$installed" ]; then
    echo "No pnpm could be run for $lockfile; using pnpm $pinned, which $source pins for it."
    install_pinned_pnpm "$lockfile" "$pinned" "$source" "$sha512" || return $?
  elif [ "$installed" != "$pinned" ]; then
    echo "$lockfile is pinned to pnpm $pinned by $source, but the installed pnpm is $installed; using pnpm $pinned for it."
    install_pinned_pnpm "$lockfile" "$pinned" "$source" "$sha512" || return $?
  fi
}

# record_registry_failure <lockfile> <output>: where <output> is that of an
# npm or pnpm is_registry_failure holds for, print an error saying so and
# record <lockfile> in `unchecked`; otherwise do nothing and fail.
record_registry_failure() {
  is_registry_failure "$2" || return 1
  echo "::error file=$1::The registry or the network gave no answer, which says nothing about $1; leaving it as it is."
  unchecked+=("$1")
}

# check_lockfile <pm> <lockfile>: replay in TREE as REGEN_USER, and on a
# desync regenerate and replay again. Record nothing where the first replay
# passes, or where is_mixed_dir holds for the lockfile's directory.
# Otherwise record the lockfile in `changed` once it is copied back into
# the checkout; in `unchecked` where select_pnpm returned 2, a replay or the
# regen got no answer from the registry or the network, or the copy back
# failed; and in `unfixable` in every other case. The copy is read as
# REGEN_USER, so it holds nothing that user could not write there, and is
# never written through a symlink in the checkout.
check_lockfile() {
  local pm="$1" lockfile="$2"
  local dir ci_out ci_rc regen_desc regen_out select_rc
  local -a replay regen
  dir="$(dirname "$lockfile")"

  if is_mixed_dir "$dir"; then
    return
  fi

  if [ "$pm" = "npm" ]; then
    replay=("${MODE_NPM_CI[@]}")
    regen=("${MODE_NPM_REGEN[@]}")
    regen_desc="npm install --package-lock-only --ignore-scripts"
  fi

  echo "::group::$pm lockfile check: $lockfile"

  if [ "$pm" = "pnpm" ]; then
    select_pnpm "$lockfile" "$dir"
    select_rc=$?
    if [ "$select_rc" -ne 0 ]; then
      if [ "$select_rc" -eq 2 ]; then
        unchecked+=("$lockfile")
      else
        unfixable+=("$lockfile")
      fi
      echo "::endgroup::"
      return
    fi
    replay=("$PNPM_CMD" "${MODE_PNPM_CI[@]}")
    regen=("$PNPM_CMD" "${MODE_PNPM_REGEN[@]}")
    regen_desc="pnpm install --lockfile-only --ignore-scripts"
  fi

  ci_out="$( cd "$TREE/$dir" && as_regen_user "${replay[@]}" 2>&1 )"
  ci_rc=$?

  if [ "$ci_rc" -eq 0 ]; then
    if [ "$pm" = "npm" ]; then
      echo "IN SYNC: $lockfile (npm ci replays cleanly; nothing to do)"
    else
      echo "IN SYNC: $lockfile (pnpm install --frozen-lockfile replays cleanly; nothing to do)"
    fi
    echo "::endgroup::"
    return
  fi

  local desync=1
  if [ "$pm" = "npm" ]; then
    is_npm_desync "$ci_out" || desync=0
  else
    is_pnpm_desync "$ci_out" || desync=0
  fi
  if [ "$desync" -eq 0 ]; then
    # Gate-red, but not the lockfile-out-of-sync signature. Either the
    # registry or the network failed, or this is not a fixable
    # lockfile-only desync, such as an unresolvable manifest.
    echo "$ci_out"
    if ! record_registry_failure "$lockfile" "$ci_out"; then
      if [ "$pm" = "npm" ]; then
        echo "::error file=$lockfile::npm ci failed for a reason that is not a lockfile-only desync."
      else
        echo "::error file=$lockfile::pnpm install --frozen-lockfile failed for a reason that is not a lockfile-only desync."
      fi
      unfixable+=("$lockfile")
    fi
    echo "::endgroup::"
    return
  fi

  echo "DESYNC DETECTED: $lockfile -- regenerating with '$regen_desc'"
  if ! regen_out="$( cd "$TREE/$dir" && as_regen_user "${regen[@]}" 2>&1 )"; then
    echo "$regen_out"
    if ! record_registry_failure "$lockfile" "$regen_out"; then
      echo "::error file=$lockfile::Lockfile regeneration command failed."
      unfixable+=("$lockfile")
    fi
    echo "::endgroup::"
    return
  fi
  echo "$regen_out"

  # Re-verify: the regenerated lockfile must now replay cleanly. If it
  # does not, and the registry and the network answered, the desync was
  # not lockfile-only (the manifest itself is unsatisfiable) -- do NOT
  # push a still-broken lockfile.
  if ci_out="$( cd "$TREE/$dir" && as_regen_user "${replay[@]}" 2>&1 )"; then
    if [ -L "$lockfile" ]; then
      echo "::error file=$lockfile::$lockfile is a symlink in the checkout; writing no regenerated lockfile through it."
      unfixable+=("$lockfile")
    elif ( cd / && as_regen_user "$CAT" -- "$TREE/$lockfile" ) > "$lockfile"; then
      echo "REGENERATED: $lockfile now replays cleanly."
      changed+=("$lockfile")
    else
      echo "::error file=$lockfile::Could not copy the regenerated lockfile back into the checkout."
      unchecked+=("$lockfile")
    fi
  else
    echo "$ci_out"
    if ! record_registry_failure "$lockfile" "$ci_out"; then
      if [ "$pm" = "npm" ]; then
        echo "::error file=$lockfile::Regenerated lockfile still fails npm ci; the manifest is not satisfiable."
      else
        echo "::error file=$lockfile::Regenerated lockfile still fails pnpm install --frozen-lockfile; the manifest is not satisfiable."
      fi
      unfixable+=("$lockfile")
    fi
  fi
  echo "::endgroup::"
}

for lockfile in ${NPM_LOCKFILES[@]+"${NPM_LOCKFILES[@]}"}; do
  check_lockfile npm "$lockfile"
done
for lockfile in ${PNPM_LOCKFILES[@]+"${PNPM_LOCKFILES[@]}"}; do
  check_lockfile pnpm "$lockfile"
done

echo
echo "Summary: ${#changed[@]} regenerated, ${#unfixable[@]} unfixable, ${#unchecked[@]} unchecked."

# Guardrail: if ANY manifest is unfixable, whatever its package manager,
# have the caller commit nothing even if another lockfile regenerated
# cleanly. A partial push would re-run the gate red on the unfixable
# manifest anyway, and mixing a regen commit with a still-broken
# manifest only muddies the PR.
if [ "${#unfixable[@]}" -gt 0 ]; then
  echo "FAILED: nothing to commit (unfixable manifest present):"
  printf '  %s\n' "${unfixable[@]}"
  exit 1
fi

# An unchecked lockfile also has the caller commit nothing: a later run,
# with the tool installed, the registry answering and the checkout
# writable, regenerates them all.
if [ "${#unchecked[@]}" -gt 0 ]; then
  echo "FAILED: nothing to commit (for these, dasel or a pinned pnpm could not be installed, the registry or the network gave no answer, or the regenerated lockfile could not be copied back):"
  printf '  %s\n' "${unchecked[@]}"
  exit 5
fi

if [ "${#changed[@]}" -gt 0 ]; then
  echo "Regenerated lockfile(s) ready to commit:"
  printf '  %s\n' "${changed[@]}"
  exit 0
fi

echo "No desynced lockfiles found; nothing to commit."
exit 3
