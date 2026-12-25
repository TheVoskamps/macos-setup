#!/usr/bin/env bash
#
# test-install-dasel.sh
#
# Self-test for .github/scripts/install-dasel.sh. Runs the installer with
# a PATH holding only stubs and the few real tools it needs (mktemp, rm),
# so it makes no network request and installs nothing outside a temp
# dir. The stubs are uname, id, curl, sha256sum, shasum, sudo, install,
# mkdir and dasel; curl, sha256sum, shasum, sudo, install and mkdir
# record their arguments to a per-case log.
#
# An unwritable directory is one with mode 0555, which a real root
# writes regardless, so the cases marked (*) below need a non-root
# caller and are skipped when the test runs as root.
#
# Cases:
#   (a) linux/amd64, writable dir, no     -- downloads the v3.12.1 asset
#       dasel on PATH                        with retries, verifies with
#                                            sha256sum, installs mode 0755,
#                                            no sudo, exit 0
#   (b) each supported platform           -- downloads dasel_<os>_<arch>
#   (c) unsupported OS                    -- fail naming the OS, no download
#   (d) unsupported architecture          -- fail naming the arch, no download
#   (e) install dir holds 3.12.1, PATH    -- exit 0, no download, no install
#       resolves it
#   (f) install dir holds another         -- downloads and installs, exit 0
#       version, PATH resolves it
#   (p) install dir holds 3.12.1, PATH    -- exit 0, no download, no install
#       resolves no dasel
#   (q) install dir empty, a 3.12.1       -- downloads and installs, then
#       elsewhere on PATH                    fails naming both paths
#   (r) install dir holds 3.12.1, PATH    -- no download, fails naming both
#       resolves another dasel first         paths
#   (s) PATH resolves a symlink to the    -- downloads and installs, exit 0
#       installed dasel
#   (g) download fails                    -- fail, nothing installed
#   (h) checksum mismatch                 -- fail, nothing installed
#   (i) no sha256sum                      -- verifies with shasum -a 256
#   (j) neither sha256sum nor shasum      -- fail, nothing installed
#   (k) DASEL_INSTALL_DIR unset           -- targets /usr/local/bin
#   (l) root, unwritable dir              -- installs without sudo
#   (m) not root, unwritable dir (*)      -- installs through sudo
#   (n) not root, unwritable dir, no      -- fail, nothing installed
#       sudo (*)
#   (o) DASEL_VERSION in the environment  -- still downloads v3.12.1
#   (t) missing dir, writable parent      -- creates it with parents, no
#                                            sudo, installs, exit 0
#   (x) missing relative dir, run from a  -- creates it, no sudo, installs,
#       writable dir                         exit 0
#   (u) not root, missing dir, unwritable -- creates it and installs, each
#       ancestor (*)                         through sudo
#   (v) root, missing dir, unwritable     -- creates it and installs, no
#       ancestor                             sudo
#   (w) not root, missing dir, unwritable -- fail, nothing created or
#       ancestor, no sudo (*)                installed
#
# Exit codes:
#   0 -- all cases pass
#   1 -- any case fails

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALLER="$SCRIPT_DIR/install-dasel.sh"

if [ ! -x "$INSTALLER" ]; then
  echo "FAIL: install-dasel.sh not executable at $INSTALLER" >&2
  exit 1
fi

TMP=$(mktemp -d 2> /dev/null || mktemp -d -t install-dasel)
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0

RELEASE_URL="https://github.com/TomWright/dasel/releases/download/v3.12.1"
SHA_LINUX_AMD64="faa0c23edcd91c400a9ce401a0b2ab0840a969b0c287fef6a79db498e0724001"
SHA_LINUX_ARM64="8cbbb6f6c97f616c7ad5032aa12e355daa82a1e9de2ee505f76fa48e10c26549"
SHA_DARWIN_AMD64="8cded839db5cf83ec4a1e54f63e23e92e088acc20a2f93933117eaf269298722"
SHA_DARWIN_ARM64="ff8bd90d7020fc265a36fa1db196b9fe2605fe3409c1bcc6e6c7b739f7769970"

REAL_MKTEMP="$(command -v mktemp)"
REAL_RM="$(command -v rm)"
REAL_INSTALL="$(command -v install)"
REAL_MKDIR="$(command -v mkdir)"

# Every stub, one file each. A case's bin dir links the ones it wants.
STUBS="$TMP/stubs"
mkdir -p "$STUBS"

cat > "$STUBS/uname" <<EOF
#!$BASH
case "\$1" in
  -s) echo "\$STUB_OS" ;;
  -m) echo "\$STUB_ARCH" ;;
esac
EOF

cat > "$STUBS/id" <<EOF
#!$BASH
echo "\$STUB_UID"
EOF

# Writes a placeholder binary to the -o path, or fails as curl -f does on
# an HTTP error when STUB_CURL_FAIL is set.
cat > "$STUBS/curl" <<EOF
#!$BASH
echo "curl \$*" >> "\$STUB_CALLS"
[ -z "\${STUB_CURL_FAIL:-}" ] || exit 22
while [ "\$#" -gt 0 ]; do
  if [ "\$1" = "-o" ]; then
    printf 'placeholder dasel binary\n' > "\$2"
  fi
  shift
done
EOF

cat > "$STUBS/sha256sum" <<EOF
#!$BASH
echo "sha256sum \$*" >> "\$STUB_CALLS"
echo "\$STUB_SHA  \$1"
EOF

cat > "$STUBS/shasum" <<EOF
#!$BASH
echo "shasum \$*" >> "\$STUB_CALLS"
echo "\$STUB_SHA  \$3"
EOF

cat > "$STUBS/sudo" <<EOF
#!$BASH
echo "sudo \$*" >> "\$STUB_CALLS"
EOF

# install and mkdir run the real tool only when STUB_INSTALL_REAL is
# set, so a case whose destination lies outside the temp dir, or inside
# an unwritable one, records the call and writes nothing.
cat > "$STUBS/install" <<EOF
#!$BASH
echo "install \$*" >> "\$STUB_CALLS"
[ -z "\${STUB_INSTALL_REAL:-}" ] || exec "$REAL_INSTALL" "\$@"
EOF

cat > "$STUBS/mkdir" <<EOF
#!$BASH
echo "mkdir \$*" >> "\$STUB_CALLS"
[ -z "\${STUB_INSTALL_REAL:-}" ] || exec "$REAL_MKDIR" "\$@"
EOF

cat > "$STUBS/dasel" <<EOF
#!$BASH
[ "\$1" = version ] && echo "\$STUB_DASEL_VERSION"
EOF

chmod +x "$STUBS"/*

ok() {
  pass=$((pass + 1))
  echo "PASS [$1]"
}

bad() {
  fail=$((fail + 1))
  echo "FAIL [$1] $2"
}

if [ "$(id -u)" = "0" ]; then
  AS_ROOT=1
else
  AS_ROOT=
fi

skip_as_root() {
  echo "SKIP [$1] needs a non-root caller; the test runs as root"
}

# A bin dir holding mktemp, rm and the named stubs, and nothing else.
new_bin() {
  local dir="$1" stub
  shift
  mkdir -p "$dir"
  ln -s "$REAL_MKTEMP" "$dir/mktemp"
  ln -s "$REAL_RM" "$dir/rm"
  for stub in "$@"; do
    ln -s "$STUBS/$stub" "$dir/$stub"
  done
}

DEFAULT_STUBS=(uname id curl sha256sum shasum sudo install mkdir)

# Run the installer for case `$1` with the bin dir `$2`. Every further
# argument is a NAME=value added to the installer's environment, which
# otherwise holds only PATH, TMPDIR and the STUB_ defaults below; a
# NAME=value for one of those overrides it. Sets RUN_STATUS, RUN_LOG and
# RUN_CALLS.
run_install() {
  local case_dir="$1" bin="$2"
  shift 2
  : > "$case_dir/calls.log"
  env -i \
    PATH="$bin" \
    TMPDIR="$TMP" \
    STUB_CALLS="$case_dir/calls.log" \
    STUB_OS=Linux \
    STUB_ARCH=x86_64 \
    STUB_UID=1000 \
    STUB_SHA="$SHA_LINUX_AMD64" \
    STUB_INSTALL_REAL=1 \
    "$@" \
    "$BASH" "$INSTALLER" > "$case_dir/out.log" 2>&1
  RUN_STATUS=$?
  RUN_LOG="$(cat "$case_dir/out.log")"
  RUN_CALLS="$(cat "$case_dir/calls.log")"
}

# Creates a fresh case dir holding the writable install dir `dest` and
# the empty unwritable dir `locked`, and prints its path. `new_bin` adds
# the case's `bin`.
new_case() {
  local dir="$TMP/case-$1"
  mkdir -p "$dir/dest" "$dir/locked"
  chmod 0555 "$dir/locked"
  printf '%s' "$dir"
}

expect_status() {
  local case_name="$1" want="$2" got="$3"
  if [ "$got" = "$want" ]; then
    ok "$case_name: exit $got"
  else
    bad "$case_name" "expected exit $want, got $got; output: $RUN_LOG"
  fi
}

expect_match() {
  local case_name="$1" haystack="$2" needle="$3"
  case "$haystack" in
    *"$needle"*) ok "$case_name: mentions '$needle'" ;;
    *) bad "$case_name" "expected to mention '$needle'; got: $haystack" ;;
  esac
}

expect_no_match() {
  local case_name="$1" haystack="$2" needle="$3"
  case "$haystack" in
    *"$needle"*) bad "$case_name" "expected no '$needle'; got: $haystack" ;;
    *) ok "$case_name: no '$needle'" ;;
  esac
}

expect_installed() {
  local case_name="$1" path="$2"
  if [ -f "$path" ]; then
    if [ -n "$(find "$path" -perm 0755)" ]; then
      ok "$case_name: installed with mode 0755"
    else
      bad "$case_name" "$path was installed with a mode other than 0755"
    fi
  else
    bad "$case_name" "$path was not installed"
  fi
}

expect_nothing_installed() {
  local case_name="$1" dest="$2"
  expect_no_match "$case_name" "$RUN_CALLS" "install "
  if [ -e "$dest/dasel" ]; then
    bad "$case_name" "$dest/dasel exists"
  else
    ok "$case_name: nothing installed"
  fi
}

# ---------------------------------------------------------------
# (a) linux/amd64 into a writable dir
# ---------------------------------------------------------------
C="$(new_case a)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/dest"
expect_status "a: happy path" 0 "$RUN_STATUS"
expect_match "a: happy path" "$RUN_CALLS" "$RELEASE_URL/dasel_linux_amd64"
expect_match "a: happy path retries" "$RUN_CALLS" "--retry 5"
expect_match "a: happy path verifies" "$RUN_CALLS" "sha256sum "
expect_no_match "a: happy path" "$RUN_CALLS" "shasum "
expect_no_match "a: happy path" "$RUN_CALLS" "sudo "
expect_match "a: happy path" "$RUN_CALLS" "install -m 0755 "
expect_installed "a: happy path" "$C/dest/dasel"

# ---------------------------------------------------------------
# (b) every supported platform downloads its own asset
# ---------------------------------------------------------------
for platform in \
  "Linux x86_64 dasel_linux_amd64 $SHA_LINUX_AMD64" \
  "Linux aarch64 dasel_linux_arm64 $SHA_LINUX_ARM64" \
  "Darwin x86_64 dasel_darwin_amd64 $SHA_DARWIN_AMD64" \
  "Darwin arm64 dasel_darwin_arm64 $SHA_DARWIN_ARM64"; do
  read -r os arch asset sha <<< "$platform"
  C="$(new_case "b-$asset")"
  new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
  run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/dest" \
    STUB_OS="$os" STUB_ARCH="$arch" STUB_SHA="$sha"
  expect_status "b: $os $arch" 0 "$RUN_STATUS"
  expect_match "b: $os $arch" "$RUN_CALLS" "$RELEASE_URL/$asset"
  expect_installed "b: $os $arch" "$C/dest/dasel"
done

# ---------------------------------------------------------------
# (c) unsupported OS
# ---------------------------------------------------------------
C="$(new_case c)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/dest" STUB_OS=FreeBSD
expect_status "c: unsupported OS" 1 "$RUN_STATUS"
expect_match "c: unsupported OS" "$RUN_LOG" "unsupported OS 'FreeBSD'"
expect_no_match "c: unsupported OS" "$RUN_CALLS" "curl "
expect_nothing_installed "c: unsupported OS" "$C/dest"

# ---------------------------------------------------------------
# (d) unsupported architecture
# ---------------------------------------------------------------
C="$(new_case d)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/dest" STUB_ARCH=i686
expect_status "d: unsupported arch" 1 "$RUN_STATUS"
expect_match "d: unsupported arch" "$RUN_LOG" "unsupported architecture 'i686'"
expect_no_match "d: unsupported arch" "$RUN_CALLS" "curl "
expect_nothing_installed "d: unsupported arch" "$C/dest"

# ---------------------------------------------------------------
# (e) install dir holds 3.12.1 and is on PATH
# ---------------------------------------------------------------
C="$(new_case e)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
/bin/cp "$STUBS/dasel" "$C/dest/dasel"
run_install "$C" "$C/bin" PATH="$C/bin:$C/dest" DASEL_INSTALL_DIR="$C/dest" \
  STUB_DASEL_VERSION=3.12.1
expect_status "e: already installed" 0 "$RUN_STATUS"
expect_match "e: already installed" "$RUN_LOG" "already installed at $C/dest/dasel"
expect_no_match "e: already installed" "$RUN_CALLS" "curl "
expect_no_match "e: already installed" "$RUN_CALLS" "install "

# ---------------------------------------------------------------
# (f) install dir holds another version and is on PATH
# ---------------------------------------------------------------
C="$(new_case f)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
/bin/cp "$STUBS/dasel" "$C/dest/dasel"
run_install "$C" "$C/bin" PATH="$C/bin:$C/dest" DASEL_INSTALL_DIR="$C/dest" \
  STUB_DASEL_VERSION=3.11.0
expect_status "f: other version" 0 "$RUN_STATUS"
expect_match "f: other version" "$RUN_CALLS" "$RELEASE_URL/dasel_linux_amd64"
expect_match "f: other version" "$RUN_CALLS" "install -m 0755 "
expect_match "f: other version" "$RUN_CALLS" "/dasel $C/dest/dasel"
expect_installed "f: other version" "$C/dest/dasel"
# The seeded stub is replaced by the content the curl stub downloads.
expect_match "f: other version" "$(cat "$C/dest/dasel")" "placeholder dasel binary"

# ---------------------------------------------------------------
# (p) install dir holds 3.12.1 and PATH resolves no dasel
# ---------------------------------------------------------------
C="$(new_case p)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
/bin/cp "$STUBS/dasel" "$C/dest/dasel"
run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/dest" STUB_DASEL_VERSION=3.12.1
expect_status "p: kept, off PATH" 0 "$RUN_STATUS"
expect_match "p: kept, off PATH" "$RUN_LOG" "already installed at $C/dest/dasel"
expect_no_match "p: kept, off PATH" "$RUN_CALLS" "curl "
expect_no_match "p: kept, off PATH" "$RUN_CALLS" "install "

# ---------------------------------------------------------------
# (q) install dir empty, a dasel printing 3.12.1 elsewhere on PATH
# ---------------------------------------------------------------
C="$(new_case q)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}" dasel
run_install "$C" "$C/bin" PATH="$C/bin:$C/dest" DASEL_INSTALL_DIR="$C/dest" \
  STUB_DASEL_VERSION=3.12.1
expect_status "q: 3.12.1 elsewhere on PATH" 1 "$RUN_STATUS"
expect_match "q: 3.12.1 elsewhere on PATH" "$RUN_CALLS" "$RELEASE_URL/dasel_linux_amd64"
expect_installed "q: 3.12.1 elsewhere on PATH" "$C/dest/dasel"
expect_match "q: 3.12.1 elsewhere on PATH" "$RUN_LOG" "PATH resolves dasel to $C/bin/dasel"
expect_match "q: 3.12.1 elsewhere on PATH" "$RUN_LOG" "at $C/dest/dasel"

# ---------------------------------------------------------------
# (r) install dir holds 3.12.1, PATH resolves another dasel first
# ---------------------------------------------------------------
C="$(new_case r)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}" dasel
/bin/cp "$STUBS/dasel" "$C/dest/dasel"
run_install "$C" "$C/bin" PATH="$C/bin:$C/dest" DASEL_INSTALL_DIR="$C/dest" \
  STUB_DASEL_VERSION=3.12.1
expect_status "r: kept, shadowed on PATH" 1 "$RUN_STATUS"
expect_no_match "r: kept, shadowed on PATH" "$RUN_CALLS" "curl "
expect_no_match "r: kept, shadowed on PATH" "$RUN_CALLS" "install "
expect_match "r: kept, shadowed on PATH" "$RUN_LOG" "PATH resolves dasel to $C/bin/dasel"
expect_match "r: kept, shadowed on PATH" "$RUN_LOG" "at $C/dest/dasel"

# ---------------------------------------------------------------
# (s) PATH resolves a symlink to the installed dasel
# ---------------------------------------------------------------
C="$(new_case s)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
mkdir -p "$C/link"
ln -s "$C/dest/dasel" "$C/link/dasel"
run_install "$C" "$C/bin" PATH="$C/bin:$C/link" DASEL_INSTALL_DIR="$C/dest"
expect_status "s: symlink on PATH" 0 "$RUN_STATUS"
expect_installed "s: symlink on PATH" "$C/dest/dasel"

# ---------------------------------------------------------------
# (g) download fails
# ---------------------------------------------------------------
C="$(new_case g)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/dest" STUB_CURL_FAIL=1
expect_status "g: download fails" 1 "$RUN_STATUS"
expect_match "g: download fails" "$RUN_LOG" "downloading $RELEASE_URL/dasel_linux_amd64 failed"
expect_nothing_installed "g: download fails" "$C/dest"

# ---------------------------------------------------------------
# (h) checksum mismatch
# ---------------------------------------------------------------
C="$(new_case h)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/dest" STUB_SHA="$SHA_LINUX_ARM64"
expect_status "h: checksum mismatch" 1 "$RUN_STATUS"
expect_match "h: checksum mismatch" "$RUN_LOG" "checksum mismatch for dasel_linux_amd64"
expect_nothing_installed "h: checksum mismatch" "$C/dest"
expect_no_match "h: checksum mismatch" "$RUN_CALLS" "sudo "

# ---------------------------------------------------------------
# (i) no sha256sum: shasum -a 256
# ---------------------------------------------------------------
C="$(new_case i)"
new_bin "$C/bin" uname id curl shasum sudo install mkdir
run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/dest"
expect_status "i: shasum fallback" 0 "$RUN_STATUS"
expect_match "i: shasum fallback" "$RUN_CALLS" "shasum -a 256 "
expect_no_match "i: shasum fallback" "$RUN_CALLS" "sha256sum "
expect_installed "i: shasum fallback" "$C/dest/dasel"

# ---------------------------------------------------------------
# (j) neither sha256sum nor shasum
# ---------------------------------------------------------------
C="$(new_case j)"
new_bin "$C/bin" uname id curl sudo install mkdir
run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/dest"
expect_status "j: no hasher" 1 "$RUN_STATUS"
expect_match "j: no hasher" "$RUN_LOG" "neither sha256sum nor shasum"
expect_nothing_installed "j: no hasher" "$C/dest"

# ---------------------------------------------------------------
# (k) DASEL_INSTALL_DIR unset: /usr/local/bin, recorded but not written
# ---------------------------------------------------------------
C="$(new_case k)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
run_install "$C" "$C/bin" STUB_INSTALL_REAL=
expect_status "k: default dir" 0 "$RUN_STATUS"
# The skip check runs the real /usr/local/bin/dasel, so on a machine where
# it already prints 3.12.1 the installer keeps it rather than installing.
case "$RUN_LOG" in
  *"already installed at /usr/local/bin/dasel"*)
    ok "k: default dir: keeps /usr/local/bin/dasel"
    ;;
  *)
    expect_match "k: default dir" "$RUN_CALLS" "/dasel /usr/local/bin/dasel"
    expect_match "k: default dir" "$RUN_LOG" "Installed dasel 3.12.1 at /usr/local/bin/dasel"
    ;;
esac

# ---------------------------------------------------------------
# (l) root, unwritable dir: no sudo
# ---------------------------------------------------------------
C="$(new_case l)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/locked" STUB_UID=0 STUB_INSTALL_REAL=
expect_status "l: root" 0 "$RUN_STATUS"
expect_match "l: root" "$RUN_CALLS" "install -m 0755 "
expect_no_match "l: root" "$RUN_CALLS" "sudo "
expect_no_match "l: root" "$RUN_CALLS" "mkdir "

# ---------------------------------------------------------------
# (m) not root, unwritable dir: sudo
# ---------------------------------------------------------------
if [ -n "$AS_ROOT" ]; then
  skip_as_root "m: sudo"
else
  C="$(new_case m)"
  new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
  run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/locked" STUB_INSTALL_REAL=
  expect_status "m: sudo" 0 "$RUN_STATUS"
  expect_match "m: sudo" "$RUN_CALLS" "sudo install -m 0755 "
  expect_match "m: sudo" "$RUN_CALLS" "/dasel $C/locked/dasel"
  expect_no_match "m: sudo" "$RUN_CALLS" "mkdir "
fi

# ---------------------------------------------------------------
# (n) not root, unwritable dir, no sudo
# ---------------------------------------------------------------
if [ -n "$AS_ROOT" ]; then
  skip_as_root "n: no sudo"
else
  C="$(new_case n)"
  new_bin "$C/bin" uname id curl sha256sum shasum install mkdir
  run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/locked" STUB_INSTALL_REAL=
  expect_status "n: no sudo" 1 "$RUN_STATUS"
  expect_match "n: no sudo" "$RUN_LOG" "$C/locked is not writable and sudo is not on PATH"
  expect_nothing_installed "n: no sudo" "$C/locked"
fi

# ---------------------------------------------------------------
# (o) DASEL_VERSION in the environment changes nothing
# ---------------------------------------------------------------
C="$(new_case o)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/dest" DASEL_VERSION=9.9.9
expect_status "o: DASEL_VERSION ignored" 0 "$RUN_STATUS"
expect_match "o: DASEL_VERSION ignored" "$RUN_CALLS" "$RELEASE_URL/dasel_linux_amd64"
expect_no_match "o: DASEL_VERSION ignored" "$RUN_CALLS" "9.9.9"

# ---------------------------------------------------------------
# (t) missing dir under a writable parent: created without sudo
# ---------------------------------------------------------------
C="$(new_case t)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/dest/fresh/bin"
expect_status "t: missing dir" 0 "$RUN_STATUS"
expect_match "t: missing dir" "$RUN_CALLS" "mkdir -p $C/dest/fresh/bin"
expect_no_match "t: missing dir" "$RUN_CALLS" "sudo "
expect_installed "t: missing dir" "$C/dest/fresh/bin/dasel"

# ---------------------------------------------------------------
# (x) missing relative dir with no existing component, run from a
#     writable dir: created without sudo
# ---------------------------------------------------------------
C="$(new_case x)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
cd "$C/dest" || exit 1
run_install "$C" "$C/bin" DASEL_INSTALL_DIR=fresh/bin
cd - > /dev/null || exit 1
expect_status "x: missing relative dir" 0 "$RUN_STATUS"
expect_match "x: missing relative dir" "$RUN_CALLS" "mkdir -p fresh/bin"
expect_no_match "x: missing relative dir" "$RUN_CALLS" "sudo "
expect_installed "x: missing relative dir" "$C/dest/fresh/bin/dasel"

# ---------------------------------------------------------------
# (u) not root, missing dir under an unwritable ancestor: sudo
# ---------------------------------------------------------------
if [ -n "$AS_ROOT" ]; then
  skip_as_root "u: missing dir, sudo"
else
  C="$(new_case u)"
  new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
  run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/locked/fresh/bin" STUB_INSTALL_REAL=
  expect_status "u: missing dir, sudo" 0 "$RUN_STATUS"
  expect_match "u: missing dir, sudo" "$RUN_CALLS" "sudo mkdir -p $C/locked/fresh/bin"
  expect_match "u: missing dir, sudo" "$RUN_CALLS" "sudo install -m 0755 "
  expect_match "u: missing dir, sudo" "$RUN_CALLS" "/dasel $C/locked/fresh/bin/dasel"
fi

# ---------------------------------------------------------------
# (v) root, missing dir under an unwritable ancestor: no sudo
# ---------------------------------------------------------------
C="$(new_case v)"
new_bin "$C/bin" "${DEFAULT_STUBS[@]}"
run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/locked/fresh/bin" STUB_UID=0 \
  STUB_INSTALL_REAL=
expect_status "v: root, missing dir" 0 "$RUN_STATUS"
expect_match "v: root, missing dir" "$RUN_CALLS" "mkdir -p $C/locked/fresh/bin"
expect_match "v: root, missing dir" "$RUN_CALLS" "install -m 0755 "
expect_no_match "v: root, missing dir" "$RUN_CALLS" "sudo "

# ---------------------------------------------------------------
# (w) not root, missing dir under an unwritable ancestor, no sudo
# ---------------------------------------------------------------
if [ -n "$AS_ROOT" ]; then
  skip_as_root "w: missing dir, no sudo"
else
  C="$(new_case w)"
  new_bin "$C/bin" uname id curl sha256sum shasum install mkdir
  run_install "$C" "$C/bin" DASEL_INSTALL_DIR="$C/locked/fresh/bin"
  expect_status "w: missing dir, no sudo" 1 "$RUN_STATUS"
  expect_match "w: missing dir, no sudo" "$RUN_LOG" "$C/locked is not writable and sudo is not on PATH"
  expect_no_match "w: missing dir, no sudo" "$RUN_CALLS" "mkdir "
  expect_nothing_installed "w: missing dir, no sudo" "$C/locked/fresh/bin"
fi

# ---------------------------------------------------------------
# Summary
# ---------------------------------------------------------------
echo ""
echo "Results: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then
  exit 1
fi
exit 0
