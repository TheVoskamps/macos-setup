#!/usr/bin/env bash
#
# dependency-install-gate.sh
#
# Installed verbatim (no placeholders) at
# <repo-root>/.github/scripts/dependency-install-gate.sh by the
# converger (SCRIPTS in src/converge/files.ts), alongside its
# workflow at
# <repo-root>/.github/workflows/dependency-install-gate.yml.
#
# Strict, lockfile-honoring install gate over the repo's dependency
# manifests, discovered at RUNTIME from the tracked git tree (not a
# hardcoded path list -- a list rots when a new CDK app / lambda /
# package is added). Catches a drifted package.json/<lockfile>
# (or an unresolvable requirements pin) BEFORE merge to the default
# branch, blocking a desynced lockfile (a common Dependabot / hand-edit
# failure mode) from auto-merging and breaking local dev and downstream
# pipelines.
#
# This is install-integrity ONLY -- NO build (`npm run build`,
# `cdk synth`, etc.).
#
# Inputs:
#   $1 -- mode: "npm", "pip", "pnpm", "yarn", or "--present"
#
#   --present emits a JSON array of the package managers whose manifest
#   is actually present in the tracked tree (e.g. ["npm","pip"]), read by
#   the workflow's detect STEP. Its output decides which PMs the single
#   `install-gate-required` job's install LOOP runs this script for, and
#   arms that job's conditional toolchain steps (`Install dasel`, `Read
#   the toolchain versions`, `Set up Node`, `Set up pnpm`, `Set up
#   Corepack`, `Set up Python`, CodeArtifact auth), and decides whose
#   rejected version pin fails it.
#   It reuses the SAME discovery predicate the run loop uses, so what
#   the detect step reports cannot drift from what the gate checks.
#   Emits `[]` (valid JSON, not an empty string) when none are present.
#
#   `npm`, `pnpm`, and `node` run by name from PATH, but for a pinned
#   pnpm this script installs, which runs by its own path.
#
#   ROOT_PNPM_VERSION -- the root's pnpm: the version
#   toolchain-versions.sh reports, from the root package.json's
#   `devEngines.packageManager` or `packageManager`. The pnpm the
#   workflow's `Set up pnpm` installs is not always it: for an array
#   `devEngines.packageManager` that step installs the `packageManager`
#   pin, or fails where there is none, and for a root package.json opening
#   with a byte order mark it fails. Empty or unset where the root pins
#   none.
#
#   ROOT_PNPM_SHA512 -- the hex of the root pin's `+sha512.<hex>`, as
#   toolchain-versions.sh reports it in `pnpm_sha512`; empty or unset
#   where that pin carries none.
#
#   The pnpm mode never reads the root package.json's `packageManager`
#   itself.
#
# Behavior:
#   - Discovers every relevant manifest via `git ls-files` (tracked
#     files only), excluding generated/vendored trees. Each Node package
#     manager is keyed off its OWN lockfile (npm -> package-lock.json,
#     pnpm -> pnpm-lock.yaml, yarn -> yarn.lock) so a repo on pnpm/yarn
#     is gated by the right tool instead of silently passing an
#     npm-only check.
#   - npm: runs `npm ci --ignore-scripts` (replays the lockfile and
#     fails on any package.json/package-lock.json drift; --ignore-scripts
#     blocks install lifecycle scripts, which the integrity check never
#     needs and which are an arbitrary-code-execution vector in CI).
#   - pnpm: runs
#     `pnpm install --frozen-lockfile --ignore-scripts`
#     (--frozen-lockfile fails on any package.json/pnpm-lock.yaml drift;
#     a PR head's `.pnpmfile.cjs` still runs, and can read the
#     CodeArtifact token)
#     with the pnpm the workflow installed, or none where the root pins
#     none. A manifest whose nearest `packageManager`
#     below the root, or failing that ROOT_PNPM_VERSION, pins a different
#     pnpm version than the installed one, or pins one where no pnpm can
#     be run, is installed with the pinned version, which this script
#     installs for it with npm; where that install fails, the manifest
#     fails its check, naming the pinned version, and runs no install. A
#     pin carrying a sha512 hash -- a nested `+sha512.<hex>`, or for the
#     root ROOT_PNPM_SHA512 -- is installed only from a tarball `npm pack`
#     fetched whose SHA-512 is that hex; on a mismatch nothing is
#     installed and the manifest fails its check, naming the pinned
#     version and the mismatch. A nested pin whose suffix holds `sha512.`
#     but is not `+sha512.<hex>` fails its manifest's check, and nothing
#     is installed or run for it. A
#     manifest that pins no pnpm where no pnpm can be run fails its check,
#     saying to pin pnpm in the root package.json's `packageManager`, and
#     runs no install.
#   - yarn: replays yarn.lock and fails on any package.json/yarn.lock
#     drift, blocking install/build lifecycle scripts to the same ACE
#     standard as npm/pnpm. The flag surface is version-aware: yarn v1
#     -> `--frozen-lockfile --ignore-scripts`; yarn Berry (v2+) ->
#     `--immutable --mode=skip-build`. It runs `corepack enable` first
#     and fails the manifest's check, running no install, when that
#     fails.
#   - pip: runs a resolver-only pre-flight over each requirements*.txt,
#     and over each pyproject.toml that DECLARES dependencies
#     (validate-when-present -- a deps-less, config-only pyproject is
#     skipped, not installed).
#   - Runs the strict install for EVERY discovered manifest, even if
#     an earlier one fails (run-all-then-fail, not fail-fast).
#   - Prints a clear summary of which manifests broke.
#   - No manifests found => SUCCESS (exit 0).
#
# Exit codes:
#   0 -- all discovered manifests installed cleanly (or none found)
#   1 -- at least one manifest failed its strict install
#   2 -- usage error
#
# bash 3.2 compatible (no `mapfile`) so the script and its self-test
# run on macOS too.
#
# Used by .github/workflows/dependency-install-gate.yml.

set -uo pipefail

MODE="${1:-}"

# The full armed set of package managers this gate supports, in a stable
# order. Used by --present to report which of them the tree carries.
ALL_MODES="npm pnpm yarn pip"

case "$MODE" in
  npm|pip|pnpm|yarn|--present) ;;
  *)
    echo "usage: $0 <npm|pip|pnpm|yarn|--present>" >&2
    exit 2
    ;;
esac

# Discover tracked manifests, excluding generated/vendored trees.
# `git ls-files` lists only tracked files, so gitignored generated
# manifests (cdk.out/, .build/, node_modules/) never appear; the
# greps below are belt-and-suspenders in case any such path is ever
# force-added. A lockfile matches by its exact name at any depth, so a
# file whose name only ends in one, such as old-package-lock.json, is
# not a lockfile. Paths are NUL-terminated (`-z`), so git never quotes
# one and the greps' `^` anchors at the path's first character.
discover() {
  case "$MODE" in
    npm)
      git ls-files -z ':(glob)**/package-lock.json' \
        | grep -zvE '(^|/)(node_modules|cdk\.out|\.build)/' || true
      ;;
    pnpm)
      git ls-files -z ':(glob)**/pnpm-lock.yaml' \
        | grep -zvE '(^|/)(node_modules|cdk\.out|\.build)/' || true
      ;;
    yarn)
      git ls-files -z ':(glob)**/yarn.lock' \
        | grep -zvE '(^|/)(node_modules|cdk\.out|\.build)/' || true
      ;;
    *)
      # pip: requirements*.txt plus pyproject.toml (the latter is
      # validate-when-present: a deps-less, config-only pyproject is
      # filtered out by declares_deps() below, not installed here).
      git ls-files -z '*requirements*.txt' '*pyproject.toml' \
        | grep -zvE '(^|/)(node_modules|cdk\.out|\.build)/' || true
      ;;
  esac
}

# A pyproject.toml is install-relevant only if it actually DECLARES
# dependencies: a non-empty [project].dependencies, any
# [project.optional-dependencies], or a [tool.poetry.dependencies]
# table. A config/pytest-only pyproject (a [project] table with no
# deps and no [build-system]) must be SKIPPED -- it would error a
# naive `pip install .` and is not a dependency manifest. Parsed with
# tomllib (stdlib since Python 3.11, the oldest Python
# toolchain-versions.sh accepts) rather than fragile grep.
declares_deps() {
  local pyproject="$1"
  python3 - "$pyproject" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as f:
    data = tomllib.load(f)
project = data.get("project", {})
poetry = data.get("tool", {}).get("poetry", {})
has_deps = (
    bool(project.get("dependencies"))
    or bool(project.get("optional-dependencies"))
    or bool(poetry.get("dependencies"))
)
sys.exit(0 if has_deps else 1)
PY
}

# present_mode <mode> -> exit 0 when the mode has at least one
# install-relevant manifest in the tracked tree. Reuses the SAME
# discover() predicate the run loop uses, so the detected set (which PMs
# the workflow's loop iterates over) cannot drift from what the gate
# actually checks. For pip, a config-only pyproject that declares no
# dependencies does NOT count as present (matching the run loop's
# declares_deps filter).
present_mode() {
  local m="$1" line
  MODE="$m"
  while IFS= read -r -d '' line; do
    [ -z "$line" ] && continue
    if [ "${line##*/}" = "pyproject.toml" ] && ! declares_deps "$line"; then
      continue
    fi
    return 0
  done < <(discover)
  return 1
}

# --present: emit a JSON array of the package managers actually present
# in the tracked tree, for the runtime arming decision in
# dependency-install-gate.yml. Emits `[]` (valid JSON, NOT an empty
# string) when none are present, so the workflow's detect step yields an
# empty list and the gate job takes its fail-open branch BEFORE the
# install loop, passing green. A PM whose manifest lands after setup is
# picked up on the next PR with nothing re-installed.
if [ "$MODE" = "--present" ]; then
  entries=""
  for m in $ALL_MODES; do
    if present_mode "$m"; then
      if [ -z "$entries" ]; then
        entries="\"$m\""
      else
        entries="$entries,\"$m\""
      fi
    fi
  done
  json="[$entries]"
  # STDOUT IS THE WHOLE INTERFACE. The workflow's detect step captures
  # it and derives its own outputs (`pm_csv`, `node`, `yarn`, `pip`)
  # from it. Nothing reads a `pms` output, so this mode writes nothing
  # to `$GITHUB_OUTPUT`.
  echo "$json"
  exit 0
fi

# enable_corepack <manifest> <dir>: run `corepack enable` in <dir> so the
# install runs the yarn version `packageManager` pins. Fails closed: on
# failure it prints corepack's output and an error naming <manifest> and
# returns non-zero, so the caller runs no install rather than whatever
# yarn is on PATH.
enable_corepack() {
  local manifest="$1" dir="$2" out
  if ! out="$( cd "$dir" && corepack enable 2>&1 )"; then
    echo "$out"
    echo "::error file=$manifest::corepack enable failed for $manifest; running no $MODE install for it."
    return 1
  fi
}

# nested_package_manager <dir>: print the `packageManager` field of the
# package.json nearest <dir>, walking up to but not including the working
# directory (the repo root), or nothing when no package.json on the way
# declares one. The root package.json is never read: the root's pnpm is
# ROOT_PNPM_VERSION. Returns non-zero when a package.json on the way does
# not parse.
nested_package_manager() {
  local dir="$1" pm
  while [ "$dir" != "." ]; do
    if [ -f "$dir/package.json" ]; then
      pm="$(node -e '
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

# The pnpm select_pnpm picked for the manifest being checked.
PNPM_CMD=pnpm

# The directory each pinned pnpm is installed under, made on first use
# and removed on exit.
PINNED_PNPM_ROOT=""
trap 'if [ -n "$PINNED_PNPM_ROOT" ]; then rm -rf "$PINNED_PNPM_ROOT"; fi' EXIT

# sha512_hex <file>: print the lowercase hex SHA-512 of <file>.
sha512_hex() {
  node -e '
    const hash = require("crypto").createHash("sha512");
    process.stdout.write(hash.update(require("fs").readFileSync(process.argv[1])).digest("hex"));
  ' "$1"
}

# install_pinned_pnpm <manifest> <version> <source> <sha512>: set PNPM_CMD
# to a pnpm at <version>, which <source> pins, installed with npm under
# PINNED_PNPM_ROOT, which mktemp makes under RUNNER_TEMP, a directory no
# user but the runner's can write at any level, or under TMPDIR outside a
# workflow. Every npm call runs from / or from a fresh directory mktemp
# made under PINNED_PNPM_ROOT, with its config files pinned: the project's
# to that directory or ignored, the global one to a file that does not
# exist, and the user one to NPM_CONFIG_USERCONFIG's, or a file that does
# not exist. So no file another user wrote chooses the registry. Only a
# release version (MAJOR.MINOR.PATCH, no component with a leading zero,
# with an optional prerelease) is installed, so a pin naming a URL, a path
# or a dist-tag never fetches anything but a pnpm release, and the tarball
# `npm pack` writes is named by <version> as given. With no <sha512>,
# `pnpm@<version>` is installed the first time a manifest pins it. With
# one, `npm pack`, run in a fresh directory, fetches the tarball into that
# directory on every npm version and runs nothing, and that tarball is
# installed only when its SHA-512 is <sha512>; on a mismatch, print an
# error naming <manifest>, <version> and the mismatch, install nothing and
# fail. On any other failure, or when the installed pnpm reports another
# version, print an error naming <manifest>, <version> and <source> and
# fail.
install_pinned_pnpm() {
  local manifest="$1" version="$2" source="$3" sha512="$4" prefix reported pack actual
  local release='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z.]+)?$'
  local failed="::error file=$manifest::Could not install pnpm $version, which $source pins for $manifest; running no pnpm install for it."
  local -a config
  if ! [[ "$version" =~ $release ]]; then
    echo "$failed"
    return 1
  fi
  if [ -z "$PINNED_PNPM_ROOT" ] &&
    ! PINNED_PNPM_ROOT="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/pinned-pnpm.XXXXXX")"; then
    PINNED_PNPM_ROOT=""
    echo "$failed"
    return 1
  fi
  config=(--userconfig "${NPM_CONFIG_USERCONFIG:-$PINNED_PNPM_ROOT/no-user-npmrc}"
    --globalconfig "$PINNED_PNPM_ROOT/no-global-npmrc")
  if [ -n "$sha512" ]; then
    echo "Fetching pnpm $version, which $source pins for $manifest, to check it against its sha512 hash."
    if ! pack="$(mktemp -d "$PINNED_PNPM_ROOT/pack.XXXXXX")" ||
      ! ( cd "$pack" && npm pack "pnpm@$version" --prefix "$pack" "${config[@]}" ) ||
      ! actual="$(sha512_hex "$pack/pnpm-$version.tgz")"; then
      echo "$failed"
      return 1
    fi
    if [ "$actual" != "$(tr '[:upper:]' '[:lower:]' <<< "$sha512")" ]; then
      echo "::error file=$manifest::The pnpm $version tarball does not match the sha512 hash $source pins for $manifest; installing no pnpm and running no pnpm install for it."
      return 1
    fi
    prefix="$pack/prefix"
    if ! ( cd "$pack" && npm install --global --prefix "$prefix" "./pnpm-$version.tgz" --ignore-scripts "${config[@]}" ); then
      echo "$failed"
      return 1
    fi
  else
    prefix="$PINNED_PNPM_ROOT/$version"
    if [ ! -x "$prefix/bin/pnpm" ]; then
      echo "Installing pnpm $version, which $source pins for $manifest."
      if ! ( cd / && npm install --global --prefix "$prefix" "pnpm@$version" --ignore-scripts "${config[@]}" ); then
        echo "$failed"
        return 1
      fi
    fi
  fi
  if ! reported="$( cd / && "$prefix/bin/pnpm" --version )" || [ "$reported" != "$version" ]; then
    echo "$failed"
    return 1
  fi
  PNPM_CMD="$prefix/bin/pnpm"
}

# select_pnpm <manifest> <dir>: set PNPM_CMD to the pnpm that installs
# <manifest>. The pin is the nearest `packageManager` below the repo root
# for <dir> when a package.json there declares one, and otherwise the
# root's pnpm, ROOT_PNPM_VERSION, which the workflow takes from
# toolchain-versions.sh, and which is empty where the root pins none. The
# installed pnpm is used when the pin names it or names no
# pnpm, and otherwise the pinned version, which install_pinned_pnpm
# installs, so a nested package that pins another version is never
# checked by a pnpm the project does not use. When a nested field cannot
# be read, a nested pnpm pin's suffix holds `sha512.` but is not
# `+sha512.<hex>`, no pnpm can be run and nothing pins one, or the pinned
# pnpm cannot be installed, print an error naming <manifest> and fail, so
# the caller runs no install. The installed version is read outside the
# repo, so no project's `packageManager` can change which pnpm answers,
# and from stdout alone, so a warning pnpm or Node writes to stderr is
# never part of it.
select_pnpm() {
  local manifest="$1" dir="$2" pm pinned="" sha512="" source="" installed
  PNPM_CMD=pnpm
  if ! pm="$(nested_package_manager "$dir")"; then
    echo "::error file=$manifest::Could not read the packageManager field for $manifest; running no pnpm install for it."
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
              echo "::error file=$manifest::The packageManager pin $pm for $manifest carries a sha512 hash that is not +sha512.<hex>; running no pnpm install for it."
              return 1
            fi
            ;;
        esac
        pinned="${pinned%%+*}"
        source=packageManager
        ;;
    esac
  elif [ -n "${ROOT_PNPM_VERSION:-}" ]; then
    pinned="$ROOT_PNPM_VERSION"
    sha512="${ROOT_PNPM_SHA512:-}"
    source="the root package.json"
  fi
  installed="$( cd / && pnpm --version )" || installed=""
  if [ -z "$source" ]; then
    if [ -z "$installed" ]; then
      echo "::error file=$manifest::No pnpm could be run for $manifest, and no packageManager pins one for it; pin pnpm in the root package.json's packageManager. Running no pnpm install for it."
      return 1
    fi
    return 0
  fi
  if [ -z "$installed" ]; then
    echo "No pnpm could be run for $manifest; using pnpm $pinned, which $source pins for it."
    install_pinned_pnpm "$manifest" "$pinned" "$source" "$sha512" || return 1
  elif [ "$installed" != "$pinned" ]; then
    echo "$manifest is pinned to pnpm $pinned by $source, but the installed pnpm is $installed; using pnpm $pinned for it."
    install_pinned_pnpm "$manifest" "$pinned" "$source" "$sha512" || return 1
  fi
}

# Strict, lockfile-honoring install for one manifest. No build steps.
install_one() {
  local manifest="$1"
  if [ "$MODE" = "npm" ]; then
    # npm ci replays package-lock.json exactly and fails on any drift
    # between package.json and package-lock.json. --ignore-scripts blocks
    # install lifecycle scripts (preinstall/install/postinstall): the
    # integrity check never needs them, and they are an arbitrary-code-
    # execution vector in CI from a malicious/compromised lockfile entry.
    # The "out of sync" / "Missing X from lock file" check runs before
    # any script would, so drift detection is fully preserved.
    local dir
    dir="$(dirname "$manifest")"
    ( cd "$dir" && npm ci --ignore-scripts )
  elif [ "$MODE" = "pnpm" ]; then
    # pnpm install --frozen-lockfile replays pnpm-lock.yaml exactly and
    # fails on any drift between package.json and pnpm-lock.yaml.
    # --ignore-scripts blocks lifecycle scripts (same ACE rationale as
    # npm above), but not a PR head's `.pnpmfile.cjs`, whose hooks run
    # here and can read the CodeArtifact token. Skipping the pnpmfile
    # would leave the lockfile's `pnpmfileChecksum` uncomputed on pnpm 9
    # and 10, failing every in-sync lockfile in a repo with a pnpmfile
    # with ERR_PNPM_LOCKFILE_CONFIG_MISMATCH. select_pnpm makes the gate
    # run the same pnpm the project pins, or fail the manifest saying it
    # cannot.
    local dir
    dir="$(dirname "$manifest")"
    select_pnpm "$manifest" "$dir" || return 1
    ( cd "$dir" && "$PNPM_CMD" install --frozen-lockfile --ignore-scripts )
  elif [ "$MODE" = "yarn" ]; then
    # Replay yarn.lock exactly (drift check) AND block install/build
    # lifecycle scripts -- the same ACE rationale as npm/pnpm above: the
    # integrity check never needs scripts to run, and a malicious/
    # compromised lockfile entry can otherwise execute arbitrary code in
    # CI. Yarn's flag surface differs by major version, so detect it and
    # pick the right invocation (Corepack provisions the yarn version
    # pinned by `packageManager`, so the detected version is the version
    # the project actually uses):
    #   - v1 (classic): `--frozen-lockfile --ignore-scripts`. v1 DOES
    #     support `--ignore-scripts`, which suppresses every lifecycle
    #     script (preinstall/install/postinstall/prepare) on the project
    #     and its dependencies.
    #   - Berry (v2+): dropped `--frozen-lockfile` (use `--immutable`,
    #     which fails on any yarn.lock drift) and dropped
    #     `--ignore-scripts`; `--mode=skip-build` skips the build step so
    #     no dependency build/postinstall script runs.
    # Either way the lockfile-drift check runs to completion, so drift
    # detection is fully preserved.
    local dir
    dir="$(dirname "$manifest")"
    # FAILS CLOSED: if Corepack is absent or its shim dir is not writable,
    # `corepack enable` fails and no install runs. If yarn otherwise cannot
    # be provisioned (no registry egress to download the pinned
    # `packageManager` yarn, an unresolvable `packageManager` pin, or a
    # yarn.lock present with no pin and no yarn on the runner),
    # `yarn --version` fails, $yarn_major is empty, the && chain
    # short-circuits, and this gate job goes RED. That is the correct
    # direction for an integrity gate: a red check the operator
    # investigates beats a silent green that gives false assurance the
    # lockfile was actually verified.
    enable_corepack "$manifest" "$dir" || return 1
    ( cd "$dir" \
      && yarn_major="$(yarn --version 2>/dev/null | cut -d. -f1)" \
      && if [ "$yarn_major" = "1" ]; then
           yarn install --frozen-lockfile --ignore-scripts
         else
           yarn install --immutable --mode=skip-build
         fi )
  elif [ "${manifest##*/}" = "pyproject.toml" ]; then
    # Validate-when-present: only deps-declaring pyprojects reach here
    # (filtered in the discovery loop). Resolver-only pre-flight on the
    # project's own declared deps, on the Python on PATH, no wheel
    # build -- consistent with the requirements*.txt path below.
    local dir
    dir="$(dirname "$manifest")"
    ( cd "$dir" && pip install --dry-run --ignore-installed . )
  else
    # Resolver-only pre-flight: does NOT build wheels, catches
    # mutually-incompatible pins, and refuses a pin whose Requires-Python
    # excludes the Python on PATH, which the workflow sets up from the repo's
    # pin, or at 3.11 where no file specifies one. --ignore-installed so
    # already-present host packages don't mask a manifest that under-
    # specifies its deps.
    pip install --dry-run --ignore-installed -r "$manifest"
  fi
}

# Read discovered manifests into an array. Avoid `mapfile` (bash 4+)
# so the script and its self-test also run under macOS bash 3.2.
# A pyproject.toml that declares no dependencies is dropped here so it
# never enters the run loop and never affects no-manifests-green.
MANIFESTS=()
while IFS= read -r -d '' line; do
  [ -z "$line" ] && continue
  if [ "${line##*/}" = "pyproject.toml" ] && ! declares_deps "$line"; then
    echo "Skipping $line (declares no dependencies)."
    continue
  fi
  MANIFESTS+=("$line")
done < <(discover)

if [ "${#MANIFESTS[@]}" -eq 0 ]; then
  echo "No $MODE manifests discovered. Nothing to gate -- success."
  exit 0
fi

echo "Discovered ${#MANIFESTS[@]} $MODE manifest(s):"
printf '  %s\n' "${MANIFESTS[@]}"
echo

failures=()
for manifest in "${MANIFESTS[@]}"; do
  echo "::group::$MODE strict install: $manifest"
  if install_one "$manifest"; then
    echo "OK: $manifest"
  else
    echo "::error file=$manifest::Strict $MODE install failed for $manifest"
    failures+=("$manifest")
  fi
  echo "::endgroup::"
done

echo
if [ "${#failures[@]}" -eq 0 ]; then
  echo "All ${#MANIFESTS[@]} $MODE manifest(s) installed cleanly."
  exit 0
fi

echo "FAILED: ${#failures[@]} of ${#MANIFESTS[@]} $MODE manifest(s) broke:"
printf '  %s\n' "${failures[@]}"
exit 1
