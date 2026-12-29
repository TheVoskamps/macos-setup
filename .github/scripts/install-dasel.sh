#!/usr/bin/env bash
#
# install-dasel.sh
#
# Installed verbatim (no placeholders) at
# <repo-root>/.github/scripts/install-dasel.sh by the converger
# (SCRIPTS in src/converge/files.ts), alongside its self-test,
# test-install-dasel.sh. A CI script that needs dasel runs it first. Of
# the rendered workflows and actions, only dependency-install-gate.yml,
# dependency-pinned-gate.yml, auto-rebase-prs.yml and version-pr.yml call
# it, each in an `Install dasel` step immediately before the step that runs
# toolchain-versions.sh; the pinned gate's runs on every run. The
# lockfile regen in auto-rebase-prs.yml, auto-rebase-lockfile-regen.sh,
# also runs a copy of it, taken before any PR head is checked out, the
# first time a PR head tracks a pnpm lockfile and no dasel is on PATH.
#
# Installs dasel 3.12.1 from the TomWright/dasel GitHub release, verified
# against a SHA-256 pinned below for each release asset. The version and
# the checksums are constants: no environment variable overrides them,
# so moving to another dasel release is a change to this file.
#
# Usage, from the repo root:
#
#   GitHub Actions step:
#
#     - name: Install dasel
#       run: bash .github/scripts/install-dasel.sh
#
#   AWS CodeBuild buildspec.yml:
#
#     phases:
#       install:
#         commands:
#           - bash .github/scripts/install-dasel.sh
#
#   AWS CodeDeploy appspec.yml hook. CodeDeploy runs the file at
#   `location`, relative to the revision root, directly rather than
#   through a shell command, so the script's executable mode and shebang
#   carry the invocation:
#
#     hooks:
#       BeforeInstall:
#         - location: .github/scripts/install-dasel.sh
#           timeout: 300
#           runas: root
#
# Environment:
#   DASEL_INSTALL_DIR  Directory dasel is installed into, as `dasel` with
#                      mode 0755, created with its parents when missing.
#                      Defaults to /usr/local/bin.
#
# Supported platforms: linux and darwin, each on amd64 and arm64.
#
# Behavior:
#   - A DASEL_INSTALL_DIR/dasel whose `dasel version` prints 3.12.1 is
#     kept, and nothing is downloaded. A dasel elsewhere on PATH never
#     counts, whatever version it prints.
#   - Otherwise the release asset for this platform is downloaded with
#     curl, retrying transient failures, and checked with `sha256sum`, or
#     with `shasum -a 256` where `sha256sum` is absent.
#   - A missing DASEL_INSTALL_DIR is created, parents included, through
#     `sudo` only when the caller is not root and cannot write its nearest
#     existing ancestor.
#   - The install runs through `sudo` only when the caller is not root and
#     cannot write DASEL_INSTALL_DIR, decided once the directory exists.
#   - After keeping or installing, PATH must resolve `dasel` to
#     DASEL_INSTALL_DIR/dasel, or to no file at all, so that a caller
#     installing into a directory outside PATH still succeeds.
#
# Exit codes:
#   0 -- DASEL_INSTALL_DIR holds dasel 3.12.1, and PATH resolves `dasel`
#        to it or to nothing
#   1 -- unsupported platform, failed download, checksum mismatch, no
#        SHA-256 tool, no sudo where one is needed, a failure creating
#        DASEL_INSTALL_DIR, a failed install, or
#        PATH resolving `dasel` to another file, named beside
#        DASEL_INSTALL_DIR/dasel

set -euo pipefail

readonly DASEL_VERSION="3.12.1"

fatal() {
  echo "install-dasel: $*" >&2
  exit 1
}

# The pinned SHA-256 of a release asset, or nothing for an unknown one.
pinned_sha256() {
  case "$1" in
    dasel_linux_amd64) echo "faa0c23edcd91c400a9ce401a0b2ab0840a969b0c287fef6a79db498e0724001" ;;
    dasel_linux_arm64) echo "8cbbb6f6c97f616c7ad5032aa12e355daa82a1e9de2ee505f76fa48e10c26549" ;;
    dasel_darwin_amd64) echo "8cded839db5cf83ec4a1e54f63e23e92e088acc20a2f93933117eaf269298722" ;;
    dasel_darwin_arm64) echo "ff8bd90d7020fc265a36fa1db196b9fe2605fe3409c1bcc6e6c7b739f7769970" ;;
  esac
}

# The SHA-256 of a file, as lowercase hex. With neither sha256sum nor
# shasum on PATH it calls `fatal`, which inside the caller's command
# substitution exits only the subshell: the caller must assign the
# result apart from any `local`, so that `set -e` sees the failure.
sha256_of() {
  local out hash
  if command -v sha256sum > /dev/null 2>&1; then
    out="$(sha256sum "$1")"
  elif command -v shasum > /dev/null 2>&1; then
    out="$(shasum -a 256 "$1")"
  else
    fatal "neither sha256sum nor shasum is on PATH; cannot verify the download."
  fi
  read -r hash _ <<< "$out"
  printf '%s\n' "$hash"
}

# Fails when PATH resolves `dasel` to a file other than $1, which a
# caller running a bare `dasel` would then run instead. PATH resolving no
# `dasel` passes, since the caller then runs $1 by its path.
assert_path_resolves() {
  local installed="$1" resolved
  hash -r
  resolved="$(command -v dasel || true)"
  if [ -n "$resolved" ] && ! [ "$resolved" -ef "$installed" ]; then
    fatal "PATH resolves dasel to $resolved, not to the dasel $DASEL_VERSION at $installed; remove $resolved or put ${installed%/*} ahead of it on PATH."
  fi
}

# The nearest path at or above $1 that exists. A relative path with no
# existing component resolves to `.`.
nearest_existing() {
  local path="$1"
  while [ ! -e "$path" ]; do
    case "$path" in
      */*)
        path="${path%/*}"
        path="${path:-/}"
        ;;
      *) path=. ;;
    esac
  done
  printf '%s\n' "$path"
}

# Runs the command after $1 directly when the caller is root or can write
# the directory $1, and through sudo otherwise, returning the command's
# status. It calls `fatal` when sudo is needed and not on PATH, so a
# caller runs it outside any command substitution for that exit to end
# the script.
as_writer_of() {
  local dir="$1"
  shift
  if [ "$(id -u)" = "0" ] || [ -w "$dir" ]; then
    "$@"
  else
    command -v sudo > /dev/null 2>&1 \
      || fatal "$dir is not writable and sudo is not on PATH."
    sudo "$@"
  fi
}

main() {
  local install_dir="${DASEL_INSTALL_DIR:-/usr/local/bin}"
  local target="$install_dir/dasel"

  if [ -x "$target" ] \
    && [ "$("$target" version 2> /dev/null || true)" = "$DASEL_VERSION" ]; then
    echo "dasel $DASEL_VERSION is already installed at $target; nothing to download."
    assert_path_resolves "$target"
    return 0
  fi

  local os arch
  case "$(uname -s)" in
    Linux) os=linux ;;
    Darwin) os=darwin ;;
    *) fatal "unsupported OS '$(uname -s)': dasel $DASEL_VERSION is installed on Linux and Darwin only." ;;
  esac
  case "$(uname -m)" in
    x86_64 | amd64) arch=amd64 ;;
    aarch64 | arm64) arch=arm64 ;;
    *) fatal "unsupported architecture '$(uname -m)': dasel $DASEL_VERSION is installed on amd64 and arm64 only." ;;
  esac

  local asset="dasel_${os}_${arch}"
  local url="https://github.com/TomWright/dasel/releases/download/v${DASEL_VERSION}/${asset}"
  local want
  want="$(pinned_sha256 "$asset")"

  # Global rather than local: the EXIT trap runs after main returns.
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT

  echo "Downloading $url"
  curl -fsSL --retry 5 --retry-delay 2 --retry-connrefused -o "$tmp/dasel" "$url" \
    || fatal "downloading $url failed."

  local got
  got="$(sha256_of "$tmp/dasel")"
  if [ "$got" != "$want" ]; then
    fatal "checksum mismatch for $asset: expected $want, got $got. Nothing was installed."
  fi

  if [ ! -d "$install_dir" ]; then
    local ancestor
    ancestor="$(nearest_existing "$install_dir")"
    as_writer_of "$ancestor" mkdir -p "$install_dir" \
      || fatal "creating $install_dir failed."
  fi
  as_writer_of "$install_dir" install -m 0755 "$tmp/dasel" "$target" \
    || fatal "installing dasel into $install_dir failed."
  echo "Installed dasel $DASEL_VERSION at $target."
  assert_path_resolves "$target"
}

main "$@"
