#!/usr/bin/env bash
#
# test-dependency-pinned-gate.sh
#
# Self-test for .github/scripts/dependency-pinned-gate.sh. Builds
# throwaway per-ecosystem fixtures under a temp git repo and asserts the
# classifier's verdicts:
#
#   - A clean (strict-pinned) fixture per mode  -> exit 0 (green).
#   - A poisoned fixture per mode               -> exit 1 (red):
#       npm caret, pip `>=`, action `@v4`, docker `:latest`, go floating
#       `replace`.
#   - The categorical-exempt cases stay GREEN: npm peerDependencies
#     caret, pip `requires-python` range, docker `tag@sha256:` digest,
#     npm override-VALUE-exact-with-caret-KEY, docker `FROM scratch`,
#     docker `--platform`-flagged stage reference, npm
#     `owner/repo#<40-hex>` commit pin.
#   - The git-shorthand FLOATS go RED: a bare npm `owner/repo` and a
#     `owner/repo#<branch>` ref (neither is an immutable commit pin).
#   - The lockfile-present check goes RED: a deps-declaring package.json
#     with no lockfile beside it.
#   - An unresolved pnpm `catalog:` reference goes RED: an undefined
#     default `catalog:`, an undefined named `catalog:<name>`, and a
#     reference with no covering pnpm-workspace.yaml at all.
#   - A workspace-ROOT package.json referencing its own catalog: (a
#     sibling pnpm-workspace.yaml, not an ancestor) resolves and stays
#     GREEN when exact, RED when the definition is non-exact.
#   - A `catalog:` reference inside `overrides` / `resolutions` is
#     treated as a reference (resolve-then-check-exactness), not a
#     non-exact literal -- GREEN when resolved, RED when unresolved.
#   - Nested tracked pnpm-workspace.yaml roots go RED, independently of
#     catalogs and of declared dependencies.
#   - A failing manifest's `::error` names the kinds of violation it
#     carries, and the FAILED: summary counts repo-shape failures apart
#     from manifest failures.
#
# The gate discovers manifests via `git ls-files`, so each fixture lives
# in its own throwaway git repo with the relevant files committed. Where
# the repo sets `allowed-nested-pnpm-roots`, the cases run against a copy
# of the script without it, so they hold whatever roots the repo allows.
#
# Exit codes:
#   0 -- all cases pass
#   1 -- any case fails
#
# bash 3.2 compatible (runs on macOS).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE="$SCRIPT_DIR/dependency-pinned-gate.sh"

if [ ! -f "$GATE" ]; then
  echo "FAIL: gate script not found at $GATE" >&2
  exit 1
fi

TMP=$(mktemp -d 2>/dev/null || mktemp -d -t dependency-pinned-gate)
trap 'rm -rf "$TMP"' EXIT
# allowed-nested-pnpm-roots renders here: test a copy of the script without it.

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

commit_all() {
  local dir="$1"
  git -C "$dir" add -A
  git -C "$dir" commit -q -m "fixture"
}

# run_case <name> <expected_exit> <repo-dir> <mode>
run_case() {
  local name="$1" expected="$2" repo="$3" mode="$4"
  local out actual
  out=$(cd "$repo" && bash "$GATE" "$mode" 2>&1)
  actual=$?
  if [ "$actual" = "$expected" ]; then
    pass=$((pass + 1))
    echo "PASS [$name] (exit $actual)"
  else
    fail=$((fail + 1))
    echo "FAIL [$name] expected exit $expected, got $actual"
    echo "----- gate output -----"
    echo "$out"
    echo "-----------------------"
  fi
}

# expect_line <name> <repo-dir> <mode> <line> -- the gate's output
# carries <line> as a whole line, verbatim.
expect_line() {
  local name="$1" repo="$2" mode="$3" line="$4"
  local out
  out=$(cd "$repo" && bash "$GATE" "$mode" 2>&1)
  if grep -Fxq -- "$line" <<< "$out"; then
    pass=$((pass + 1))
    echo "PASS [$name]"
  else
    fail=$((fail + 1))
    echo "FAIL [$name] expected the line: $line"
    echo "----- gate output -----"
    echo "$out"
    echo "-----------------------"
  fi
}

writef() {
  # writef <path> -- read content from stdin.
  local path="$1"
  mkdir -p "$(dirname "$path")"
  cat > "$path"
}

# =====================================================================
# npm
# =====================================================================

# Clean: exact deps + a lockfile beside the manifest.
R="$TMP/npm-clean"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "clean",
  "dependencies": { "left-pad": "1.3.0" },
  "devDependencies": { "jest": "29.7.0" }
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "clean", "lockfileVersion": 3 }
JSON
commit_all "$R"
run_case "npm: clean exact + lockfile" 0 "$R" npm

# Poisoned: a caret spec.
R="$TMP/npm-caret"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "caret",
  "dependencies": { "aws-cdk-lib": "^2.172.0" }
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "caret", "lockfileVersion": 3 }
JSON
commit_all "$R"
run_case "npm: caret dep (poisoned)" 1 "$R" npm

# Exempt: peerDependencies caret is legitimate (ranges by design).
R="$TMP/npm-peer"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "peer",
  "peerDependencies": { "aws-cdk-lib": "^2.172.0" }
}
JSON
commit_all "$R"
run_case "npm: peerDependencies caret (exempt)" 0 "$R" npm

# Exempt: overrides classify on the VALUE (exact) not the KEY (caret).
R="$TMP/npm-override"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "override",
  "dependencies": { "vite": "6.4.2" },
  "overrides": { "vite@^6.0.0": "6.4.2" }
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "override", "lockfileVersion": 3 }
JSON
commit_all "$R"
run_case "npm: override key caret / value exact (exempt)" 0 "$R" npm

# Exempt: file:/workspace:/git+ protocol specs have no registry version.
R="$TMP/npm-protocol"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "protocol",
  "dependencies": { "local-lib": "file:../local-lib", "shared": "workspace:*" }
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "protocol", "lockfileVersion": 3 }
JSON
commit_all "$R"
run_case "npm: file:/workspace: protocol specs (exempt)" 0 "$R" npm

# Red: a bare `owner/repo` git-shorthand floats to the default-branch
# HEAD -- it has no immutable pin, so it must be flagged.
R="$TMP/npm-shorthand-bare"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "shorthand-bare",
  "dependencies": { "left-pad": "user/repo" }
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "shorthand-bare", "lockfileVersion": 3 }
JSON
commit_all "$R"
run_case "npm: bare owner/repo shorthand floats (red)" 1 "$R" npm

# Exempt: a `owner/repo#<40-hex-sha>` git-shorthand is commit-pinned and
# therefore immutable -- it stays green.
R="$TMP/npm-shorthand-sha"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "shorthand-sha",
  "dependencies": { "left-pad": "user/repo#0123456789abcdef0123456789abcdef01234567" }
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "shorthand-sha", "lockfileVersion": 3 }
JSON
commit_all "$R"
run_case "npm: owner/repo#<40-hex> commit pin (exempt)" 0 "$R" npm

# Red: a `owner/repo#<branch>` ref still floats (a branch/tag is not an
# immutable commit SHA).
R="$TMP/npm-shorthand-branch"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "shorthand-branch",
  "dependencies": { "left-pad": "user/repo#main" }
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "shorthand-branch", "lockfileVersion": 3 }
JSON
commit_all "$R"
run_case "npm: owner/repo#main branch ref floats (red)" 1 "$R" npm

# Red: deps declared but NO lockfile beside the manifest.
R="$TMP/npm-nolock"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "nolock",
  "dependencies": { "left-pad": "1.3.0" }
}
JSON
commit_all "$R"
run_case "npm: exact deps but no lockfile (red)" 1 "$R" npm

# Green: pnpm workspace member with only a root pnpm-lock.yaml (no
# sibling lockfile) -- a pnpm workspace keeps one lockfile at its root,
# so requiring one beside each member would be a false positive.
R="$TMP/npm-pnpm-workspace"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'src'
  - 'packages/*'
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/contracts/package.json" <<'JSON'
{
  "name": "contracts",
  "dependencies": { "left-pad": "1.3.0" }
}
JSON
writef "$R/src/package.json" <<'JSON'
{
  "name": "src-pkg",
  "dependencies": { "left-pad": "1.3.0" }
}
JSON
commit_all "$R"
run_case "npm: pnpm workspace member, root lockfile only (green)" 0 "$R" npm

# Green: npm/yarn `workspaces` field member with only a root lockfile.
R="$TMP/npm-workspaces-field"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true,
  "workspaces": ["packages/*"]
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "root", "lockfileVersion": 3 }
JSON
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "left-pad": "1.3.0" }
}
JSON
commit_all "$R"
run_case "npm: workspaces-field member, root lockfile only (green)" 0 "$R" npm

# Red (regression guard): a nested manifest with deps and NO lockfile
# anywhere in its ancestry, and NOT covered by any workspace glob --
# the true positive the check exists for must still fail.
R="$TMP/npm-stray-nested"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true,
  "workspaces": ["packages/*"]
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "root", "lockfileVersion": 3 }
JSON
writef "$R/apps/standalone/package.json" <<'JSON'
{
  "name": "standalone",
  "dependencies": { "left-pad": "1.3.0" }
}
JSON
commit_all "$R"
run_case "npm: stray nested manifest outside workspace globs (red)" 1 "$R" npm

# Red (regression guard): `packages/*` is a single-star glob and must
# match only a DIRECT child -- a manifest nested one level deeper than
# the glob allows is NOT covered and must still fail.
R="$TMP/npm-single-star-too-deep"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true,
  "workspaces": ["packages/*"]
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "root", "lockfileVersion": 3 }
JSON
writef "$R/packages/deep/nested/package.json" <<'JSON'
{
  "name": "deep-nested",
  "dependencies": { "left-pad": "1.3.0" }
}
JSON
commit_all "$R"
run_case "npm: packages/* single-star doesn't cross depth (red)" 1 "$R" npm

# Green: `packages/**` double-star DOES cover arbitrary depth.
R="$TMP/npm-double-star-deep"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/**'
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/deep/nested/package.json" <<'JSON'
{
  "name": "deep-nested",
  "dependencies": { "left-pad": "1.3.0" }
}
JSON
commit_all "$R"
run_case "npm: packages/** double-star covers any depth (green)" 0 "$R" npm

# Red (regression guard): a negated glob excludes regardless of where it
# appears in the list (pnpm/fast-glob ignore semantics are
# order-independent). With the negation listed BEFORE the positive glob,
# the excluded manifest must NOT count as workspace-covered -- it floats
# with no lockfile anywhere it can claim, so the gate must fail. A
# last-match-wins matcher would wrongly pass this green.
R="$TMP/npm-negation-first"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - '!packages/excluded'
  - 'packages/*'
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/excluded/package.json" <<'JSON'
{
  "name": "excluded",
  "dependencies": { "left-pad": "1.3.0" }
}
JSON
commit_all "$R"
run_case "npm: negation before positive glob still excludes (red)" 1 "$R" npm

# Green: pnpm `catalog:` reference in a member manifest is exempt, and
# an exact catalog definition in pnpm-workspace.yaml stays green.
R="$TMP/npm-catalog-clean"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
catalog:
  '@bufbuild/protobuf': 2.2.3
  aws-cdk-lib: 2.172.0
catalogs:
  react18:
    react: 18.3.1
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "@bufbuild/protobuf": "catalog:", "react": "catalog:react18" },
  "devDependencies": { "aws-cdk-lib": "catalog:" }
}
JSON
commit_all "$R"
run_case "npm: catalog: refs exempt + exact catalog defs (green)" 0 "$R" npm

# Red: a non-exact entry in pnpm-workspace.yaml's default `catalog:`
# section must be flagged ONCE, at the source (the workspace-root
# manifest), not at every consumer.
R="$TMP/npm-catalog-caret"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
catalog:
  aws-cdk-lib: ^2.172.0
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "aws-cdk-lib": "catalog:" }
}
JSON
commit_all "$R"
run_case "npm: non-exact default catalog entry (red)" 1 "$R" npm

# Red: a non-exact entry in a NAMED catalog (`catalogs:`) is flagged.
R="$TMP/npm-catalogs-named-caret"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
catalogs:
  react18:
    react: ^18.3.1
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "react": "catalog:react18" }
}
JSON
commit_all "$R"
run_case "npm: non-exact named catalog entry (red)" 1 "$R" npm

# Green: an exact catalog entry followed by a trailing YAML inline
# comment (default `catalog:` and a named `catalogs:` entry) must not
# be misread as part of the version -- the comment is stripped before
# classification.
R="$TMP/npm-catalog-trailing-comment"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
catalog:
  aws-cdk-lib: 2.172.0    # exact with trailing comment
catalogs:
  react18:
    react: 18.3.1  # pinned
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "aws-cdk-lib": "catalog:", "react": "catalog:react18" }
}
JSON
commit_all "$R"
run_case "npm: catalog entry with trailing inline comment (green)" 0 "$R" npm

# Red: a bare `catalog:` reference to the DEFAULT catalog,
# in a workspace whose pnpm-workspace.yaml defines no default
# `catalog:`, must be a violation, not a silent exemption.
R="$TMP/npm-catalog-undefined-default"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "react": "catalog:" }
}
JSON
commit_all "$R"
run_case "npm: catalog: ref to undefined default catalog (red)" 1 "$R" npm

# Red (issue #49): a `catalog:<name>` reference to a named catalog the
# covering pnpm-workspace.yaml's `catalogs:` section never defines.
R="$TMP/npm-catalog-undefined-named"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
catalogs:
  react18:
    react: 18.3.1
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "react": "catalog:react19" }
}
JSON
commit_all "$R"
run_case "npm: catalog:<name> ref to undefined named catalog (red)" 1 "$R" npm

# Red (issue #49): a `catalog:` reference with NO ancestor
# pnpm-workspace.yaml at all -- absent workspace root is a violation,
# not an implicit exemption (removing the file must never be an easier
# gate bypass than a typo).
R="$TMP/npm-catalog-no-root"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "react": "catalog:" }
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "foo", "lockfileVersion": 3 }
JSON
commit_all "$R"
run_case "npm: catalog: ref with no covering workspace root (red)" 1 "$R" npm

# Green (issue #49 finding 1): a WORKSPACE-ROOT package.json referencing
# its own catalog: (defined in the SIBLING pnpm-workspace.yaml beside
# it) must resolve -- the root is an implicit member of its own
# workspace, independent of `packages:` coverage (no glob ever covers
# "." itself). The original resolution walk started at the manifest's
# PARENT and required packages: coverage, so it never inspected the
# manifest's own directory and false-positived "no covering root" here.
R="$TMP/npm-catalog-root-self-resolve-green"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true,
  "dependencies": { "react": "catalog:" }
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
catalog:
  react: 18.3.1
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "left-pad": "1.3.0" }
}
JSON
commit_all "$R"
run_case "npm: workspace-root manifest resolves against sibling pnpm-workspace.yaml (green)" 0 "$R" npm

# Red (issue #49 finding 1, non-exact companion): the same
# self-resolving root shape, but the catalog DEFINITION itself is
# non-exact -- resolution succeeding must not mask a non-exact entry.
R="$TMP/npm-catalog-root-self-resolve-red"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true,
  "dependencies": { "react": "catalog:" }
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
catalog:
  react: ^18.3.1
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "left-pad": "1.3.0" }
}
JSON
commit_all "$R"
run_case "npm: workspace-root manifest, resolved but non-exact catalog def (red)" 1 "$R" npm

# Green (issue #49 finding 2): a `catalog:` reference inside `overrides`
# / `resolutions` is a REFERENCE, not a version literal -- it must
# resolve-and-check-exactness on the identical rule as a
# dependencies-block reference, not get flagged as a non-exact literal.
R="$TMP/npm-catalog-overrides-resolutions-green"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
catalog:
  aws-cdk-lib: 2.172.0
catalogs:
  react18:
    react: 18.3.1
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "left-pad": "1.3.0" },
  "overrides": { "aws-cdk-lib": "catalog:" },
  "resolutions": { "react": "catalog:react18" }
}
JSON
commit_all "$R"
run_case "npm: catalog: ref inside overrides/resolutions resolves (green)" 0 "$R" npm

# Red (issue #49 finding 2): the same overrides/resolutions shape, but
# the reference is UNRESOLVED -- must still be flagged as an unresolved
# catalog reference, not silently exempted the way the old code
# exempted every catalog: spec unconditionally.
R="$TMP/npm-catalog-overrides-resolutions-red"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "left-pad": "1.3.0" },
  "overrides": { "aws-cdk-lib": "catalog:nonexistent" }
}
JSON
commit_all "$R"
run_case "npm: unresolved catalog: ref inside overrides (red)" 1 "$R" npm

# Red (issue #49 finding 2): a named catalog: reference inside
# resolutions that does not resolve.
R="$TMP/npm-catalog-resolutions-red"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "left-pad": "1.3.0" },
  "resolutions": { "react": "catalog:react19" }
}
JSON
commit_all "$R"
run_case "npm: unresolved catalog: ref inside resolutions (red)" 1 "$R" npm

# Red (issue #49): nested pnpm-workspace.yaml roots are a standalone
# repo-shape violation, independent of catalogs -- this fixture has no
# `catalog:` reference anywhere.
R="$TMP/npm-nested-roots-no-catalogs"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/nested/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'apps/*'
YAML
writef "$R/packages/nested/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/nested/package.json" <<'JSON'
{
  "name": "nested-root",
  "private": true
}
JSON
commit_all "$R"
run_case "npm: nested pnpm workspace roots, no catalogs (red)" 1 "$R" npm

# Red (issue #49): nested pnpm-workspace.yaml roots alongside a
# reference that DOES resolve against the inner (nearer) root -- the
# nested-roots violation fires regardless of the catalog reference
# resolving cleanly.
R="$TMP/npm-nested-roots-with-resolving-ref"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/nested/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'apps/*'
catalog:
  react: 18.3.1
YAML
writef "$R/packages/nested/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/nested/package.json" <<'JSON'
{
  "name": "nested-root",
  "private": true
}
JSON
writef "$R/packages/nested/apps/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "react": "catalog:" }
}
JSON
commit_all "$R"
run_case "npm: nested roots alongside a resolving catalog ref (red)" 1 "$R" npm

# Green (issue #49): a single pnpm-workspace.yaml root (no nesting)
# stays green -- confirms the nested-roots check does not false-positive
# on the ordinary single-root shape.
R="$TMP/npm-single-root-not-nested"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
catalog:
  react: 18.3.1
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/foo/package.json" <<'JSON'
{
  "name": "foo",
  "dependencies": { "react": "catalog:" }
}
JSON
commit_all "$R"
run_case "npm: single pnpm workspace root, not nested (green)" 0 "$R" npm

# Red: a root pnpm-workspace.yaml and a nested one under
# packages/nested/, with no manifest declaring dependencies -- the
# standalone nested-roots check still fires.
R="$TMP/npm-nested-roots-no-deps"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/nested/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'apps/*'
YAML
writef "$R/packages/nested/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/nested/package.json" <<'JSON'
{
  "name": "nested-root",
  "private": true
}
JSON
commit_all "$R"
run_case "npm: nested pnpm workspace roots, no manifest declares deps (red)" 1 "$R" npm

# =====================================================================
# pip
# =====================================================================

# Clean: requirements with == and a pyproject with == deps + a
# requires-python floor (exempt).
R="$TMP/pip-clean"; git_init_repo "$R"
writef "$R/requirements.txt" <<'TXT'
# a comment
boto3==1.40.0
requests==2.32.3
-r other.txt
TXT
writef "$R/other.txt" <<'TXT'
urllib3==2.2.2
TXT
writef "$R/pyproject.toml" <<'TOML'
[project]
name = "clean"
requires-python = ">=3.11"
dependencies = ["click==8.1.7"]
TOML
commit_all "$R"
run_case "pip: clean == + requires-python floor (exempt)" 0 "$R" pip

# Poisoned: a >= comparator in requirements.
R="$TMP/pip-ge"; git_init_repo "$R"
writef "$R/requirements.txt" <<'TXT'
boto3>=1.40
TXT
commit_all "$R"
run_case "pip: >= comparator (poisoned)" 1 "$R" pip

# Poisoned: a non-exact dep in pyproject.
R="$TMP/pip-pyproject"; git_init_repo "$R"
writef "$R/pyproject.toml" <<'TOML'
[project]
name = "loose"
requires-python = ">=3.11"
dependencies = ["click>=8.0"]
TOML
commit_all "$R"
run_case "pip: pyproject >= dep (poisoned)" 1 "$R" pip

# =====================================================================
# actions
# =====================================================================

# Clean: SHA-pinned with a trailing # vX.Y.Z comment + a local ref.
R="$TMP/actions-clean"; git_init_repo "$R"
writef "$R/.github/workflows/ci.yml" <<'YML'
name: ci
on: [push]
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa # v6.0.3
      - uses: ./.github/actions/local-thing
YML
commit_all "$R"
run_case "actions: SHA-pinned + local ref (clean)" 0 "$R" actions

# Poisoned: a floating @v4 tag.
R="$TMP/actions-float"; git_init_repo "$R"
writef "$R/.github/workflows/ci.yml" <<'YML'
name: ci
on: [push]
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
YML
commit_all "$R"
run_case "actions: floating @v4 (poisoned)" 1 "$R" actions

# =====================================================================
# docker
# =====================================================================

# Clean: tag@sha256: digest (the tag floats but the digest is exact).
R="$TMP/docker-clean"; git_init_repo "$R"
writef "$R/Dockerfile" <<'DOCKER'
FROM node:22@sha256:0000000000000000000000000000000000000000000000000000000000000000 AS build
RUN echo hi
FROM build
RUN echo bye
DOCKER
commit_all "$R"
run_case "docker: tag@sha256 digest + stage ref (clean)" 0 "$R" docker

# Exempt: `FROM scratch` -- the reserved empty base image cannot be
# digest-pinned and is special-cased green.
R="$TMP/docker-scratch"; git_init_repo "$R"
writef "$R/Dockerfile" <<'DOCKER'
FROM scratch
COPY hello /hello
DOCKER
commit_all "$R"
run_case "docker: FROM scratch reserved base (exempt)" 0 "$R" docker

# Exempt: a `--platform`-flagged FROM names a stage, so a later
# `FROM <stage>` is a stage reference, not a floating image. Regression
# guard: the first (stage-collection) pass must skip the leading --flag
# to record the `AS builder` stage name.
R="$TMP/docker-platform-stage"; git_init_repo "$R"
writef "$R/Dockerfile" <<'DOCKER'
FROM --platform=$BUILDPLATFORM node:22@sha256:0000000000000000000000000000000000000000000000000000000000000000 AS builder
RUN echo build
FROM builder
RUN echo final
DOCKER
commit_all "$R"
run_case "docker: --platform stage + later FROM stage (clean)" 0 "$R" docker

# Poisoned: a :latest tag with no digest.
R="$TMP/docker-latest"; git_init_repo "$R"
writef "$R/Dockerfile" <<'DOCKER'
FROM node:latest
DOCKER
commit_all "$R"
run_case "docker: :latest tag (poisoned)" 1 "$R" docker

# Poisoned: tag-only, no digest.
R="$TMP/docker-tagonly"; git_init_repo "$R"
writef "$R/Dockerfile" <<'DOCKER'
FROM python:3.11
DOCKER
commit_all "$R"
run_case "docker: tag-only no digest (poisoned)" 1 "$R" docker

# =====================================================================
# go
# =====================================================================

# Clean: exact require versions, no floating replace.
R="$TMP/go-clean"; git_init_repo "$R"
writef "$R/go.mod" <<'GOMOD'
module example.com/clean

go 1.26.3

require mvdan.cc/sh/v3 v3.13.1

replace example.com/old => example.com/new v1.2.3
GOMOD
commit_all "$R"
run_case "go: exact require + exact replace (clean)" 0 "$R" go

# Clean: a local-path replace has no version (exempt).
R="$TMP/go-localreplace"; git_init_repo "$R"
writef "$R/go.mod" <<'GOMOD'
module example.com/local

go 1.26.3

require mvdan.cc/sh/v3 v3.13.1

replace example.com/old => ../local-fork
GOMOD
commit_all "$R"
run_case "go: local-path replace (exempt)" 0 "$R" go

# Poisoned: a floating `replace ... => ... latest`.
R="$TMP/go-float"; git_init_repo "$R"
writef "$R/go.mod" <<'GOMOD'
module example.com/float

go 1.26.3

require mvdan.cc/sh/v3 v3.13.1

replace example.com/old => example.com/new latest
GOMOD
commit_all "$R"
run_case "go: floating replace => latest (poisoned)" 1 "$R" go

# =====================================================================
# no-manifests-green per mode
# =====================================================================
R="$TMP/empty"; git_init_repo "$R"
writef "$R/README.md" <<'MD'
# empty
MD
commit_all "$R"
run_case "npm: no manifests (green)" 0 "$R" npm
run_case "pip: no manifests (green)" 0 "$R" pip
run_case "actions: no manifests (green)" 0 "$R" actions
run_case "docker: no manifests (green)" 0 "$R" docker
run_case "go: no manifests (green)" 0 "$R" go

# =====================================================================
# error messages: per-manifest violation kinds and the FAILED: summary
# =====================================================================

expect_line "message: npm caret is non-exact" "$TMP/npm-caret" npm \
  "::error file=package.json::Pin check failed for package.json: non-exact"
expect_line "message: unresolved catalog ref alone" "$TMP/npm-catalog-undefined-default" npm \
  "::error file=packages/foo/package.json::Pin check failed for packages/foo/package.json: unresolved catalog reference"
expect_line "message: missing lockfile alone" "$TMP/npm-nolock" npm \
  "::error file=package.json::Pin check failed for package.json: missing lockfile"
expect_line "message: actions floating tag is non-exact" "$TMP/actions-float" actions \
  "::error file=.github/workflows/ci.yml::Pin check failed for .github/workflows/ci.yml: non-exact"
expect_line "message: docker tag without digest is non-exact" "$TMP/docker-latest" docker \
  "::error file=Dockerfile::Pin check failed for Dockerfile: non-exact"
expect_line "message: go floating replace is non-exact" "$TMP/go-float" go \
  "::error file=go.mod::Pin check failed for go.mod: non-exact"

# pip: an unparseable requirement alone.
R="$TMP/pip-unparseable"; git_init_repo "$R"
writef "$R/requirements.txt" <<'TXT'
===1.0
TXT
commit_all "$R"
run_case "pip: unparseable requirement (red)" 1 "$R" pip
expect_line "message: unparseable alone" "$R" pip \
  "::error file=requirements.txt::Pin check failed for requirements.txt: unparseable"

# pip: a URL reference, a bare name and an unparseable requirement in
# one manifest -- the first two are non-exact.
R="$TMP/pip-mixed"; git_init_repo "$R"
writef "$R/requirements.txt" <<'TXT'
===1.0
boto3 @ https://example.com/boto3.tar.gz
requests
TXT
commit_all "$R"
expect_line "message: pip URL + bare name + unparseable" "$R" pip \
  "::error file=requirements.txt::Pin check failed for requirements.txt: non-exact, unparseable"

# docker: a build-arg image is non-exact.
R="$TMP/docker-build-arg"; git_init_repo "$R"
writef "$R/Dockerfile" <<'DOCKER'
ARG BASE
FROM ${BASE}
DOCKER
commit_all "$R"
expect_line "message: docker build-arg image is non-exact" "$R" docker \
  "::error file=Dockerfile::Pin check failed for Dockerfile: non-exact"

# npm: a caret, an unresolved catalog reference and no lockfile in one
# manifest -- each kind listed once, in the fixed order.
R="$TMP/npm-mixed-kinds"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "mixed",
  "dependencies": { "left-pad": "^1.3.0", "lodash": "~4.17.21", "react": "catalog:" }
}
JSON
commit_all "$R"
expect_line "message: several kinds, each once, in order" "$R" npm \
  "::error file=package.json::Pin check failed for package.json: non-exact, unresolved catalog reference, missing lockfile"

# npm: a spec quoting another kind's detail text, or breaking the line
# to start a forged VIOLATION line, is non-exact alone.
R="$TMP/npm-spec-mimics-kind"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "mimic",
  "dependencies": { "left-pad": "1\" (unresolved catalog reference -- x" }
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "mimic", "lockfileVersion": 3 }
JSON
commit_all "$R"
expect_line "message: spec quoting the catalog detail is non-exact alone" "$R" npm \
  "::error file=package.json::Pin check failed for package.json: non-exact"
R="$TMP/npm-spec-forges-line"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "forge",
  "dependencies": { "left-pad": "1\nVIOLATION[lockfile]: x" }
}
JSON
writef "$R/package-lock.json" <<'JSON'
{ "name": "forge", "lockfileVersion": 3 }
JSON
commit_all "$R"
expect_line "message: spec with a line break is non-exact alone" "$R" npm \
  "::error file=package.json::Pin check failed for package.json: non-exact"

# npm: a malformed package.json fails the check with no VIOLATION line;
# the classifier's own error stays inside that manifest's log group.
R="$TMP/npm-malformed"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{ "name": "malformed",
JSON
commit_all "$R"
expect_line "message: malformed manifest" "$R" npm \
  "::error file=package.json::Pin check failed for package.json: pin check failed"
group_out=$(cd "$R" && bash "$GATE" npm 2>&1 \
  | awk '/^::group::npm pin check: package\.json$/ { g = 1; next } /^::endgroup::$/ { g = 0 } g')
if grep -q 'JSONDecodeError' <<< "$group_out"; then
  pass=$((pass + 1))
  echo "PASS [message: malformed manifest's error stays in its log group]"
else
  fail=$((fail + 1))
  echo "FAIL [message: malformed manifest's error stays in its log group]"
  echo "----- package.json log group -----"
  echo "$group_out"
  echo "----------------------------------"
fi

# Summary: a manifest failure alone.
expect_line "summary: manifest failures only" "$TMP/npm-caret" npm \
  "FAILED: 1 of 1 npm manifest(s) failing the pin check:"

# Summary: a repo-shape failure alone, with manifests present.
expect_line "summary: repo-shape failure only" "$TMP/npm-nested-roots-no-deps" npm \
  "FAILED: 1 repo-shape violation(s):"

# Summary: nested roots and one failing manifest are counted apart.
R="$TMP/npm-nested-roots-one-bad"; git_init_repo "$R"
writef "$R/package.json" <<'JSON'
{
  "name": "root",
  "private": true
}
JSON
writef "$R/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'packages/*'
YAML
writef "$R/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/nested/pnpm-workspace.yaml" <<'YAML'
packages:
  - 'apps/*'
YAML
writef "$R/packages/nested/pnpm-lock.yaml" <<'YAML'
lockfileVersion: '9.0'
YAML
writef "$R/packages/nested/package.json" <<'JSON'
{
  "name": "nested-root",
  "dependencies": { "left-pad": "^1.3.0" }
}
JSON
commit_all "$R"
run_case "npm: nested roots + one failing manifest (red)" 1 "$R" npm
expect_line "summary: repo-shape and manifest failures counted apart" "$R" npm \
  "FAILED: 1 repo-shape violation(s) and 1 of 2 npm manifest(s) failing the pin check:"

# =====================================================================
# Summary
# =====================================================================
echo ""
echo "Results: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then
  exit 1
fi
exit 0
