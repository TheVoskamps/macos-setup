#!/usr/bin/env bash
#
# test-toolchain-versions.sh
#
# Self-test for .github/scripts/toolchain-versions.sh. Runs each case
# against a throwaway fixture directory and asserts, for each:
#
#   - the exit status;
#   - the exact stdout;
#   - that reading that stdout with `.` in a POSIX shell sets exactly the
#     variables it names, to the values it names;
#   - the number of warning lines on stderr, that each carries the warning
#     prefix for the GITHUB_ACTIONS value the case runs under, and, where
#     the case gives one, that stderr names the expected text, or does not
#     name the text a case marks with a leading `!`.
#
# The usage-error cases assert instead exit 2, no stdout, that reading that
# stdout with `.` sets none of the output variables, and stderr exactly the
# one error line the check the case exists for prints.
#
# Exit codes:
#   0 -- all cases pass
#   1 -- any case fails, or toolchain-versions.sh is not executable
#
# bash 3.2 compatible (runs on macOS).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TV="$SCRIPT_DIR/toolchain-versions.sh"
BASH_BIN="$(command -v bash)"

if [ ! -x "$TV" ]; then
  echo "FAIL: toolchain-versions.sh not executable at $TV" >&2
  exit 1
fi

TMP=$(mktemp -d 2>/dev/null || mktemp -d -t toolchain-versions)
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT

pass=0
fail=0

# The GITHUB_ACTIONS value each case runs under.
GH=false

# Reads the file named by $1 with `.` and prints back, in output order, a
# key=value line for each output variable it set.
SOURCE_CHECK="$TMP/source-check.sh"
cat > "$SOURCE_CHECK" <<'SH'
. "$1"
for k in node node_source node_rejected pnpm pnpm_sha512 pnpm_rejected python python_source python_rejected; do
  eval "set_=\${$k+x} val_=\${$k-}"
  if [ -n "$set_" ]; then printf "%s=%s\n" "$k" "$val_"; fi
done
SH

# fixture <name> -- creates an empty fixture directory and points F at it.
fixture() {
  F="$TMP/$1"
  mkdir -p "$F"
}

# put <path> <line>... -- writes the lines to <path> under the fixture.
put() {
  local rel="$1"
  shift
  mkdir -p "$(dirname "$F/$rel")"
  printf '%s\n' "$@" > "$F/$rel"
}

# mise_node <path> <value> -- a mise config whose [tools] node is <value>.
mise_node() {
  put "$1" '[tools]' "node = \"$2\""
}

# mise_python <path> <value> -- a mise config whose [tools] python is <value>.
mise_python() {
  put "$1" '[tools]' "python = \"$2\""
}

# report_fail <name> <reason> -- counts a failure and prints the reason,
# then the stdout and stderr of the run that failed.
report_fail() {
  fail=$((fail + 1))
  echo "FAIL [$1] $2"
  echo "----- stdout -----"
  cat "$TMP/out"
  echo "----- stderr -----"
  cat "$TMP/err"
  echo "------------------"
}

# sourced_as_expected <name> -- asserts that reading $TMP/out with `.` sets
# exactly the variables $TMP/expected names, to the values it names.
sourced_as_expected() {
  env -i /bin/sh "$SOURCE_CHECK" "$TMP/out" > "$TMP/sourced" 2>&1
  if ! cmp -s "$TMP/expected" "$TMP/sourced"; then
    report_fail "$1" "sourcing stdout with . set: $(tr '\n' ' ' < "$TMP/sourced")"
    return 1
  fi
}

# The case `expect` runs reads the fixture as `.`, with no argument, when
# NO_ARG is not empty, and runs the script under TV_PATH as its PATH when
# that is not empty.
NO_ARG=
TV_PATH=

# expect <name> <warnings> <stderr-needle> [<key=value>...] -- runs the
# script on the fixture and asserts exit 0, stdout exactly the given lines,
# that `.` of that stdout sets exactly those variables, and <warnings>
# warning lines on stderr, each with the warning prefix GH selects, naming
# <stderr-needle> when it is not empty, or not naming the rest of it when
# it starts with `!`.
expect() {
  local name="$1" warnings="$2" needle="$3"
  shift 3
  if [ "$#" -gt 0 ]; then
    printf '%s\n' "$@" > "$TMP/expected"
  else
    : > "$TMP/expected"
  fi
  local run_path="${TV_PATH:-$PATH}"
  if [ -n "$NO_ARG" ]; then
    (cd "$F" && PATH="$run_path" GITHUB_ACTIONS="$GH" "$BASH_BIN" "$TV") > "$TMP/out" 2> "$TMP/err"
  else
    PATH="$run_path" GITHUB_ACTIONS="$GH" "$BASH_BIN" "$TV" "$F" > "$TMP/out" 2> "$TMP/err"
  fi
  local status=$?
  if [ "$status" -ne 0 ]; then
    report_fail "$name" "expected exit 0, got $status"
    return
  fi
  if ! cmp -s "$TMP/expected" "$TMP/out"; then
    report_fail "$name" "stdout differs; expected: $(tr '\n' ' ' < "$TMP/expected")"
    return
  fi
  sourced_as_expected "$name" || return
  local lines prefix
  lines=$(wc -l < "$TMP/err" | tr -d ' ')
  if [ "$lines" != "$warnings" ]; then
    report_fail "$name" "expected $warnings warning line(s), got $lines"
    return
  fi
  if [ "$GH" = true ]; then
    prefix='::warning::'
  else
    prefix='toolchain-versions: warning: '
  fi
  local line
  while IFS= read -r line; do
    case "$line" in
      "$prefix"*) ;;
      *)
        report_fail "$name" "a warning line does not start with '$prefix'"
        return
        ;;
    esac
  done < "$TMP/err"
  case "$needle" in
    '') ;;
    '!'*)
      if grep -q -F -- "${needle#!}" "$TMP/err"; then
        report_fail "$name" "stderr names '${needle#!}'"
        return
      fi
      ;;
    *)
      if ! grep -q -F -- "$needle" "$TMP/err"; then
        report_fail "$name" "stderr does not name '$needle'"
        return
      fi
      ;;
  esac
  pass=$((pass + 1))
  echo "PASS [$name]"
}

# expect_usage <name> <PATH> <message> <arg>... -- runs the script with
# <arg>... under <PATH>, or the caller's PATH when it is empty, and asserts
# exit 2, no stdout, that `.` of that stdout sets none of the output
# variables, and stderr exactly the line `toolchain-versions: error:
# <message>`.
expect_usage() {
  local name="$1" path="$2" message="$3"
  shift 3
  : > "$TMP/expected"
  printf 'toolchain-versions: error: %s\n' "$message" > "$TMP/expected-err"
  if [ -n "$path" ]; then
    PATH="$path" "$BASH_BIN" "$TV" "$@" > "$TMP/out" 2> "$TMP/err"
  else
    "$BASH_BIN" "$TV" "$@" > "$TMP/out" 2> "$TMP/err"
  fi
  local status=$?
  if [ "$status" -ne 2 ]; then
    report_fail "$name" "expected exit 2, got $status"
  elif [ -s "$TMP/out" ]; then
    report_fail "$name" "expected no stdout"
  elif ! sourced_as_expected "$name"; then
    :
  elif ! cmp -s "$TMP/expected-err" "$TMP/err"; then
    report_fail "$name" "stderr differs; expected: $(cat "$TMP/expected-err")"
  else
    pass=$((pass + 1))
    echo "PASS [$name] (exit 2)"
  fi
}

# =====================================================================
# each Node candidate kind accepted
# =====================================================================
fixture devengines-object
put package.json '{"devEngines": {"runtime": {"name": "node", "version": "22.11.0"}}}'
expect "devEngines.runtime object" 0 "" node=22.11.0 node_source=package.json

fixture devengines-array
put package.json '{"devEngines": {"runtime": [{"name": "bun", "version": "1"}, {"name": "node", "version": "v20"}]}}'
expect "devEngines.runtime array" 0 "" node=20 node_source=package.json

fixture mise-toml
mise_node mise.toml 22.1
expect "mise.toml" 0 "" node=22.1 node_source=mise.toml

fixture dot-mise-toml
mise_node .mise.toml v22.2.0
expect ".mise.toml" 0 "" node=22.2.0 node_source=.mise.toml

fixture mise-keys
put mise.toml '[tools]' 'ruby = "3.3"' "'nodejs' = '22' # pinned"
expect "mise [tools] quoted nodejs key, single-quoted value and a comment" 0 "" node=22 node_source=mise.toml

fixture mise-core-node
put mise.toml '[tools]' '"core:node" = "24.1.0"'
expect "mise [tools] core:node key" 0 "" node=24.1.0 node_source=mise.toml

fixture mise-double-quoted-node
put mise.toml '[tools]' '"node" = "22.4"'
expect "mise [tools] double-quoted node key" 0 "" node=22.4 node_source=mise.toml

fixture mise-quoted-header
put mise.toml '["tools"]' 'node = "22"'
expect 'mise ["tools"] header' 0 "" node=22 node_source=mise.toml

fixture mise-single-quoted-header
put mise.toml "['tools']" "'nodejs' = 'v22.1'"
expect "mise ['tools'] header" 0 "" node=22.1 node_source=mise.toml

fixture mise-dotted-top-level
put mise.toml 'tools.node = "22"'
expect "mise top-level tools.node key" 0 "" node=22 node_source=mise.toml

fixture mise-inline-tools
put mise.toml "tools = { ruby = '3.3', 'nodejs' = '22' }"
expect "mise top-level tools inline table" 0 "" node=22 node_source=mise.toml

fixture mise-node-outside-tools
put mise.toml '[settings]' 'node.compile = true' '[tasks."build:node"]' 'run = """' 'node = "20"' '[tools]' '"""' \
  '[tools]' 'node = "22"' '"npm:@types/node" = "latest"'
expect "mise Node mentions outside the tools Node keys are ignored" 0 "" node=22 node_source=mise.toml

fixture mise-comments-with-quotes
put mise.toml "[tools] # it's \"pinned\"" 'node = "22" # node = "20", it'"'"'s' '# [tools.node]' 'ruby = "3#3"'
expect "mise comments holding quotes and Node, and a # inside a value" 0 "" node=22 node_source=mise.toml

fixture tool-versions-nodejs
put .tool-versions 'ruby 3.3.0' 'nodejs 22.3.0 # pinned'
expect ".tool-versions nodejs line with comment" 0 "" node=22.3.0 node_source=.tool-versions

fixture tool-versions-node
put .tool-versions '# node 18' 'node 22'
expect ".tool-versions node line" 0 "" node=22 node_source=.tool-versions

fixture symlinked-candidate
put real.toml '[tools]' 'node = "22"'
ln -s real.toml "$F/mise.toml"
expect "a candidate reached through a symlink is read" 0 "" node=22 node_source=mise.toml

fixture devengines-no-version-alone
put package.json '{"devEngines": {"runtime": [{"name": "node"}]}}'
expect "devEngines.runtime node entry with no version, no other candidate" 0 ""

# =====================================================================
# precedence between every adjacent pair of candidates
# =====================================================================
fixture precedence-dot-mise-mise
mise_node .mise.toml 22
mise_node mise.toml 20
expect ".mise.toml before mise.toml" 0 "" node=22 node_source=.mise.toml

fixture precedence-mise-tool-versions
mise_node mise.toml 22
put .tool-versions 'node 20'
expect "mise.toml before .tool-versions" 0 "" node=22 node_source=mise.toml

fixture precedence-tool-versions-devengines
put .tool-versions 'node 22'
put package.json '{"devEngines": {"runtime": {"name": "node", "version": "20.1.0"}}}'
expect ".tool-versions before devEngines.runtime" 0 "" node=22 node_source=.tool-versions

fixture precedence-mise-without-node
put mise.toml '[tools]' 'ruby = "3.3"'
put .tool-versions 'node 20'
expect "a mise file naming no Node does not stop the search" 0 "" node=20 node_source=.tool-versions

fixture mise-value-with-equals
put mise.toml '[tools]' 'node = "22"' '[tasks.build]' 'run = "node build.js --mode=prod"'
expect "a mise string value holding = and node is not a key" 0 "" node=22 node_source=mise.toml

fixture mise-value-with-equals-no-node-key
put mise.toml '[tasks.build]' "run = 'node build.js --mode=prod'" 'env = { A = "node=1" }'
put .tool-versions 'node 20'
expect "a mise file whose only Node mentions are string values does not stop the search" 0 "" node=20 node_source=.tool-versions

fixture mise-array-value-with-equals
put mise.toml '[tools]' 'node = "22"' '[tasks.build]' 'run = ["node", "--x=y"]'
expect "a mise array value holding node and = is not a key" 0 "" node=22 node_source=mise.toml

fixture mise-array-value-with-equals-no-node-key
put mise.toml '[tasks.build]' 'run = ["node", "--x=y"]'
put .tool-versions 'node 20'
expect "a mise array value holding node and = does not stop the search" 0 "" node=20 node_source=.tool-versions

fixture mise-array-string-with-equals
put mise.toml '[tools]' 'node = "22"' '[tasks.build]' 'run = ["node build.js --mode=prod"]'
expect "a mise string inside an array holding node and = is not a key" 0 "" node=22 node_source=mise.toml

# fall_through_mise <name> <line>... -- writes the lines to mise.toml beside
# a valid .tool-versions and asserts that the mise file does not specify
# Node, so the .tool-versions pin is read. Each names Node only outside the
# tools table's node, nodejs and core:node keys.
i=0
fall_through_mise() {
  local name="$1"
  shift
  i=$((i + 1))
  fixture "fall-through-mise-$i"
  put mise.toml "$@"
  put .tool-versions 'node 20'
  expect "$name" 0 "" node=20 node_source=.tool-versions
}
fall_through_mise 'mise node key under [settings]' '[settings]' 'node = "22"'
fall_through_mise 'mise node key under [env]' '[env]' 'node = "22"' '[tools]' 'ruby = "3.3"'
fall_through_mise 'mise [tasks."build:node"] header' '[tasks."build:node"]' 'run = "node build.js"'
fall_through_mise 'mise node lines inside a multi-line run string' \
  '[tasks.build]' 'run = """' '[tools]' 'node = "22"' '"""'
fall_through_mise 'mise "npm:@types/node" tools key' '[tools]' '"npm:@types/node" = "22"'
fall_through_mise 'mise [[tools]] array of tables, not a tools table' '[[tools]]' 'node = "22"'
fall_through_mise 'mise tools that is not a table' 'tools = "node"'

# =====================================================================
# rejected forms; no later candidate is read
# =====================================================================
fixture reject-range-mise
mise_node mise.toml '>=22'
put .tool-versions 'node 22'
expect "range >=22 in mise.toml, later candidate not read" 1 "mise.toml" node_rejected=true

fixture reject-caret-devengines
put package.json '{"devEngines": {"runtime": {"name": "node", "version": "^22"}}}'
expect "range ^22 in devEngines.runtime" 1 "package.json" node_rejected=true

fixture reject-lts-star
put .tool-versions 'node lts/*'
put package.json '{"devEngines": {"runtime": {"name": "node", "version": "22"}}}'
expect "lts/* in .tool-versions, devEngines.runtime not read" 1 ".tool-versions" node_rejected=true

fixture reject-lts-codename
put package.json '{"devEngines": {"runtime": {"name": "node", "version": "lts/iron"}}}'
expect "lts/iron in devEngines.runtime" 1 "package.json" node_rejected=true

fixture reject-lts-mise
mise_node .mise.toml lts
mise_node mise.toml 22
expect "lts in .mise.toml, mise.toml not read" 1 ".mise.toml" node_rejected=true

i=0
for version in 022 22.01 22.1.00 v022; do
  i=$((i + 1))
  fixture "reject-leading-zero-$i"
  put package.json "{\"devEngines\": {\"runtime\": {\"name\": \"node\", \"version\": \"$version\"}}}"
  expect "leading zero in devEngines.runtime: $version" 1 "package.json" node_rejected=true
done

fixture reject-leading-zero-mise
mise_node mise.toml 022
expect "leading zero in mise.toml" 1 "mise.toml" node_rejected=true

fixture reject-leading-zero-tool-versions
put .tool-versions 'node 22.01'
expect "leading zero in .tool-versions" 1 ".tool-versions" node_rejected=true

fixture zero-components
put .tool-versions 'node 0.10.0'
expect "a component that is 0 is accepted" 0 "" node=0.10.0 node_source=.tool-versions

fixture reject-latest
mise_node mise.toml latest
expect "latest in mise.toml" 1 "mise.toml" node_rejected=true

fixture reject-node-alias
put .tool-versions 'nodejs node'
expect "node alias in .tool-versions" 1 ".tool-versions" node_rejected=true

fixture reject-two-node-entries
put package.json '{"devEngines": {"runtime": [{"name": "node", "version": "22"}, {"name": "node", "version": "20"}]}}'
expect "devEngines.runtime array with two node entries" 1 "package.json" node_rejected=true

fixture reject-two-node-entries-no-version
put package.json '{"devEngines": {"runtime": [{"name": "node"}, {"name": "node"}]}}'
expect "devEngines.runtime array with two node entries, neither with a version" 1 "package.json" node_rejected=true

fixture reject-mise-array
put mise.toml '[tools]' 'node = ["22", "20"]'
expect "mise [tools] node array" 1 "mise.toml" node_rejected=true

fixture reject-mise-inline-table
put mise.toml '[tools]' 'node = { version = "22" }'
expect "mise [tools] node inline table" 1 "mise.toml" node_rejected=true

fixture reject-mise-tools-node-table
put mise.toml '[tools.node]' 'version = "22"'
put .tool-versions 'node 22'
expect "mise [tools.node] table" 1 "mise.toml" node_rejected=true

fixture reject-mise-unquoted
put mise.toml '[tools]' 'node = 22'
expect "mise [tools] node unquoted" 1 "mise.toml" node_rejected=true

# reject_mise <name> <line>... -- writes the lines to mise.toml beside a
# valid .tool-versions and asserts that the mise.toml pin is rejected with
# one warning naming mise.toml, and that the .tool-versions is not read.
i=0
reject_mise() {
  local name="$1"
  shift
  i=$((i + 1))
  fixture "reject-mise-form-$i"
  put mise.toml "$@"
  put .tool-versions 'node 22'
  expect "$name" 1 "mise.toml" node_rejected=true
}
reject_mise 'mise [tools."node"] table' '[tools."node"]' 'version = "22"'
reject_mise "mise [tools.'node'] table" "[tools.'node']" 'version = "22"'
reject_mise 'mise [tools.nodejs] table' '[tools.nodejs]' 'version = "22"'
reject_mise 'mise [tools."core:node"] table' '[tools."core:node"]' 'version = "22"'
reject_mise 'mise [ tools . node ] table, spaced, with a comment' '[ tools . node ] # pin' 'version = "22"'
reject_mise 'mise [[tools.nodejs]] array of tables' '[[tools.nodejs]]' 'version = "22"'
reject_mise 'mise [tools] dotted node.version key' '[tools]' 'node.version = "22"'
reject_mise 'mise [tools] dotted "nodejs".version key' '[tools]' '"nodejs" . version = "22"'
reject_mise 'mise [tools] node and nodejs keys' '[tools]' 'node = "22"' 'nodejs = "22"'
reject_mise 'mise [tools] node and core:node keys' '[tools]' 'node = "22"' '"core:node" = "22"'
reject_mise 'mise [tools] node date value' '[tools]' 'node = 2024-01-01'

# unreadable_mise <name> <line>... -- writes the lines, which dasel cannot
# parse as TOML, to mise.toml beside a valid .tool-versions and asserts that
# Node and Python are rejected with one warning saying mise.toml could not
# be read as TOML, and that the .tool-versions is not read.
i=0
unreadable_mise() {
  local name="$1"
  shift
  i=$((i + 1))
  fixture "unreadable-mise-$i"
  put mise.toml "$@"
  put .tool-versions 'node 22' 'python 3.13'
  expect "$name" 1 "mise.toml: the file could not be read as TOML" node_rejected=true python_rejected=true
}
unreadable_mise 'mise file that does not parse as TOML' '[tools' 'node = "22"'
unreadable_mise 'mise [tools] node key and a [tools.node] table' '[tools]' 'node = "22"' '[tools.node]' 'version = "22"'

fixture unreadable-mise-quotes-nothing
put mise.toml '[tools]' 'node = "22" secret-content'
expect "a mise parse failure quotes nothing the file holds" 1 "!secret-content" node_rejected=true python_rejected=true

fixture mise-bracket-line-in-array
put mise.toml '[tools]' '"aqua:x" = [' '  ["a"],' ']' 'node = "22"'
expect "a [-led line inside a multi-line mise array is no header" 0 "" node=22 node_source=mise.toml

fixture mise-header-after-closed-string
put mise.toml '[env]' 'X = """' 'a = "[b]"' '"""' '[tools]' 'node = "22"'
expect "a header after a closed multi-line mise string is read" 0 "" node=22 node_source=mise.toml

fixture reject-devengines-number
put package.json '{"devEngines": {"runtime": {"name": "node", "version": 22}}}'
expect "devEngines.runtime version that is a number" 1 "package.json" node_rejected=true

fixture reject-tool-versions-bare
put .tool-versions 'node'
expect ".tool-versions node line with no version" 1 ".tool-versions" node_rejected=true

fixture reject-tool-versions-ref
put .tool-versions 'nodejs ref:v22.1.0'
expect ".tool-versions node ref: version" 1 ".tool-versions" node_rejected=true

fixture reject-tool-versions-list
put .tool-versions 'nodejs 22.1.0 20.1.0'
expect ".tool-versions node line with two versions" 1 ".tool-versions" node_rejected=true

fixture reject-tool-versions-two-lines
put .tool-versions 'node 22' 'nodejs 20'
expect ".tool-versions with two node lines" 1 ".tool-versions" node_rejected=true

fixture reject-quotes-no-content
put .tool-versions 'node lts/secret-content'
expect "a rejection warning quotes nothing the file holds" 1 "!secret-content" node_rejected=true

# Bytes that are not valid UTF-8, read under a UTF-8 locale.
UTF8_LOCALE=$(locale -a 2>/dev/null | grep -i -E '\.utf-?8$' | head -n 1)
if [ -z "$UTF8_LOCALE" ]; then
  echo "SKIP [no UTF-8 locale for the invalid UTF-8 cases]"
else
  fixture invalid-utf8-mise-comment
  put mise.toml '[tools]' "node = \"22\" # "$'\xff'" secret-content"
  LC_ALL="$UTF8_LOCALE" expect "invalid UTF-8 in a mise.toml comment is not TOML" 1 "!secret-content" \
    node_rejected=true python_rejected=true

  fixture invalid-utf8-tool-versions-comment
  put .tool-versions "node 22 # "$'\xff'" secret-content"
  LC_ALL="$UTF8_LOCALE" expect "invalid UTF-8 in a .tool-versions comment" 0 "" node=22 node_source=.tool-versions

  fixture invalid-utf8-mise-value
  put mise.toml '[tools]' "node = \""$'\xff'" secret-content\""
  LC_ALL="$UTF8_LOCALE" expect "invalid UTF-8 in a mise.toml value quotes nothing" 1 "!secret-content" \
    node_rejected=true python_rejected=true
fi

# =====================================================================
# accepted version below 22
# =====================================================================
fixture below-22
put .tool-versions 'node 18'
expect "a version below 22 is printed as pinned" 0 "" node=18 node_source=.tool-versions

# =====================================================================
# no candidate
# =====================================================================
fixture empty
expect "no candidate, no package.json" 0 ""

fixture no-candidate-package
put package.json '{"name": "x", "engines": {"node": ">=22"}}'
expect "no candidate, with a package.json" 0 ""

fixture candidate-directory
mkdir -p "$F/mise.toml"
put .tool-versions 'node 22'
expect "a candidate that is not a file is absent" 0 "" node=22 node_source=.tool-versions

fixture candidate-unreadable
mise_node mise.toml 20
put .tool-versions 'node 22'
chmod 000 "$F/mise.toml"
if [ -r "$F/mise.toml" ]; then
  echo "SKIP [$F/mise.toml stays readable to this user]"
else
  expect "a candidate that cannot be read is absent" 0 "" node=22 node_source=.tool-versions
fi

# =====================================================================
# package.json that is not a JSON object: pnpm is rejected, and Node too
# when no earlier candidate specifies it
# =====================================================================
fixture package-not-json
put package.json '{"packageManager": "pnpm@9.15.0",'
mise_node mise.toml 22
expect "package.json is not JSON, after a mise pin" 1 "package.json could not be read as a JSON object" \
  node=22 node_source=mise.toml pnpm_rejected=true

fixture package-not-object
put package.json '["pnpm@9.15.0"]'
mise_node mise.toml 22
expect "package.json is not a JSON object, after a mise pin" 1 "package.json could not be read as a JSON object" \
  node=22 node_source=mise.toml pnpm_rejected=true

fixture package-not-json-alone
put package.json '{"devEngines": {"runtime": {"name": "node", "version": "22"}}, "packageManager": "pnpm@9.15.0",'
expect "package.json is not JSON, with no earlier candidate" 1 "package.json could not be read as a JSON object" \
  node_rejected=true pnpm_rejected=true

fixture package-not-json-quotes-nothing
put package.json '{"secret-content": '
expect "an unusable package.json quotes nothing the file holds" 1 "!secret-content" \
  node_rejected=true pnpm_rejected=true

fixture bom-package-not-json
printf '\357\273\277%s\n' '{"packageManager": "pnpm@9.15.0",' > "$F/package.json"
expect "package.json starting with a byte-order mark that is not JSON" 1 \
  "package.json could not be read as a JSON object" node_rejected=true pnpm_rejected=true

# =====================================================================
# a UTF-8 byte-order mark is read as if it were absent
# =====================================================================
# The package.json and mise cases run under a stand-in dasel that fails on
# input starting with the mark and otherwise runs the dasel on PATH;
# `dasel version` it passes straight through. The pinned dasel 3.12.1
# accepts a leading mark, so run on it directly none of these cases would
# show whether the script removes the mark. Under the stand-in, each
# passes only when the script removes it.
REAL_DASEL=$(command -v dasel)
mkdir -p "$TMP/dasel-rejects-bom"
printf '%s\n' '#!/bin/sh' \
  'PATH=/usr/bin:/bin' \
  "if [ \"\$1\" = version ]; then exec \"$REAL_DASEL\" \"\$@\"; fi" \
  "input=\"$TMP/dasel-rejects-bom/input\"" \
  "cat > \"\$input\"" \
  "if [ \"\$(head -c 3 \"\$input\" | od -An -tx1 | tr -d ' \\n')\" = efbbbf ]; then exit 1; fi" \
  "exec \"$REAL_DASEL\" \"\$@\" < \"\$input\"" > "$TMP/dasel-rejects-bom/dasel"
chmod +x "$TMP/dasel-rejects-bom/dasel"
TV_PATH="$TMP/dasel-rejects-bom"

fixture bom-package
printf '\357\273\277%s\n' '{"devEngines": {"runtime": {"name": "node", "version": "22"}}, "packageManager": "pnpm@9.15.0"}' \
  > "$F/package.json"
expect "package.json starting with a byte-order mark" 0 "" node=22 node_source=package.json pnpm=9.15.0

fixture bom-mise
printf '\357\273\277%s\n%s\n' '[tools]' 'node = "22"' > "$F/.mise.toml"
put .tool-versions 'node 20'
expect ".mise.toml starting with a byte-order mark" 0 "" node=22 node_source=.mise.toml

TV_PATH=

# The script reads .tool-versions itself, so no case of it needs the
# stand-in.
fixture bom-tool-versions-python
printf '\357\273\277%s\n' 'python 3.13' > "$F/.tool-versions"
expect "a .tool-versions python line after a byte-order mark" 0 "" python=3.13 python_source=.tool-versions

fixture bom-tool-versions-node
printf '\357\273\277%s\n%s\n' 'node 22' 'python 3.13' > "$F/.tool-versions"
expect "a .tool-versions node line after a byte-order mark, then a python line" 0 "" \
  node=22 node_source=.tool-versions python=3.13 python_source=.tool-versions

fixture bom-tool-versions-rejected
printf '\357\273\277%s\n' 'python latest' > "$F/.tool-versions"
expect "a rejected .tool-versions python line after a byte-order mark" 1 ".tool-versions: Python" python_rejected=true

# Bytes a NUL precedes or splits are not a mark at the start of the file, so
# they stay part of the line's first word. bash 5 drops a NUL that `read`
# meets inside a line, which leaves the line starting with the mark.
fixture nul-before-bom-tool-versions
printf '\0\357\273\277%s\n' 'python 3.13' > "$F/.tool-versions"
expect "a .tool-versions python line after a NUL and a byte-order mark" 0 ""

i=0
for bytes in '\357\0\273\277' '\357\273\0\277'; do
  i=$((i + 1))
  fixture "nul-in-bom-tool-versions-$i"
  { printf '%b' "$bytes" && printf '%s\n' 'node 22' 'python 3.13'; } > "$F/.tool-versions"
  expect "a .tool-versions node line after a byte-order mark a NUL splits, $i" 0 "" \
    python=3.13 python_source=.tool-versions
done

# =====================================================================
# pnpm
# =====================================================================
fixture pnpm-pinned
put package.json '{"packageManager": "pnpm@9.15.0"}'
expect "pnpm pinned without a suffix" 0 "" pnpm=9.15.0

fixture pnpm-prerelease
put package.json '{"packageManager": "pnpm@10.0.0-rc.1"}'
expect "pnpm pinned to a prerelease" 0 "" pnpm=10.0.0-rc.1

fixture pnpm-suffix
put package.json '{"packageManager": "pnpm@9.15.0+sha224.0123abcd"}'
expect "pnpm pinned with a suffix that is not sha512" 0 "" pnpm=9.15.0

# =====================================================================
# pnpm_sha512
# =====================================================================
SHA512_HEX=$(printf '%0128d' 0 | tr 0 a)
SHA512_HEX_UPPER=$(printf '%s' "$SHA512_HEX" | tr a-f A-F)

fixture pnpm-sha512-package-manager
put package.json "{\"packageManager\": \"pnpm@9.15.0+sha512.$SHA512_HEX\"}"
expect "pnpm_sha512 from a hash-carrying packageManager" 0 "" pnpm=9.15.0 "pnpm_sha512=$SHA512_HEX"

fixture pnpm-sha512-devengines
put package.json "{\"devEngines\": {\"packageManager\": {\"name\": \"pnpm\", \"version\": \"10.1.0+sha512.$SHA512_HEX\"}}, \"packageManager\": \"pnpm@9.15.0\"}"
expect "pnpm_sha512 from a hash-carrying devEngines.packageManager" 0 "" pnpm=10.1.0 "pnpm_sha512=$SHA512_HEX"

fixture pnpm-sha512-not-chosen
put package.json "{\"devEngines\": {\"packageManager\": {\"name\": \"pnpm\", \"version\": \"10.1.0\"}}, \"packageManager\": \"pnpm@9.15.0+sha512.$SHA512_HEX\"}"
expect "pnpm_sha512 is absent where only the pin not chosen carries a hash" 0 "" pnpm=10.1.0

fixture pnpm-sha512-uppercase
put package.json "{\"packageManager\": \"pnpm@9.15.0+sha512.$SHA512_HEX_UPPER\"}"
expect "pnpm_sha512 is printed in lowercase" 0 "" pnpm=9.15.0 "pnpm_sha512=$SHA512_HEX"

fixture pnpm-sha512-unhashed
put package.json '{"packageManager": "pnpm@9.15.0"}'
expect "pnpm_sha512 is absent for an unhashed pin" 0 "" pnpm=9.15.0

fixture pnpm-sha512-no-pin
put package.json '{"packageManager": "npm@10.9.0+sha512.0123abcd"}'
expect "pnpm_sha512 is absent with no pnpm pin" 0 ""

i=0
for suffix in 'sha512.' 'sha512.xyz' "sha512.$SHA512_HEX;touch x" "sha224.ab+sha512.$SHA512_HEX"; do
  i=$((i + 1))
  fixture "pnpm-sha512-rejected-$i"
  put package.json "{\"packageManager\": \"pnpm@9.15.0+$suffix\"}"
  expect "a sha512 suffix that is not +sha512.<hex> is rejected: +${suffix:0:20}" 1 "package.json packageManager" \
    pnpm_rejected=true
done

fixture pnpm-sha512-rejected-devengines
put package.json '{"devEngines": {"packageManager": {"name": "pnpm", "version": "10.1.0+sha512.xyz"}}}'
expect "a devEngines.packageManager sha512 suffix that is not hex is rejected" 1 "devEngines.packageManager" \
  pnpm_rejected=true

fixture node-and-pnpm
put package.json '{"devEngines": {"runtime": {"name": "node", "version": "22.11.0"}}, "packageManager": "pnpm@9.15.0"}'
expect "Node and pnpm together, in output order" 0 "" node=22.11.0 node_source=package.json pnpm=9.15.0

i=0
for pin in 'pnpm@' 'pnpm@9' 'pnpm@latest' 'pnpm@file:../x' 'pnpm@9.15.0;touch x' 'pnpm@09.15.0' 'pnpm@9.015.0' 'pnpm@9.15.00'; do
  i=$((i + 1))
  fixture "pnpm-rejected-$i"
  put package.json "{\"packageManager\": \"$pin\"}"
  expect "pnpm rejected: $pin" 1 "package.json packageManager" pnpm_rejected=true
done

fixture pnpm-devengines
put package.json '{"devEngines": {"packageManager": {"name": "pnpm", "version": "10.1.0"}}}'
expect "pnpm pinned in devEngines.packageManager" 0 "" pnpm=10.1.0

fixture pnpm-devengines-array
put package.json '{"devEngines": {"packageManager": [{"name": "npm", "version": "10.9.0"}, {"name": "pnpm", "version": "10.1.0"}]}}'
expect "pnpm pinned in a devEngines.packageManager array" 0 "" pnpm=10.1.0

fixture pnpm-devengines-beside-other
put package.json '{"devEngines": {"packageManager": {"name": "pnpm", "version": "10.1.0"}}, "packageManager": "pnpm@9.15.0"}'
expect "devEngines.packageManager before a different packageManager" 0 "" pnpm=10.1.0

fixture pnpm-devengines-range
put package.json '{"devEngines": {"packageManager": {"name": "pnpm", "version": ">=10"}}, "packageManager": "pnpm@10.1.0"}'
expect "range in devEngines.packageManager" 1 "devEngines.packageManager" pnpm_rejected=true

fixture pnpm-devengines-leading-zero
put package.json '{"devEngines": {"packageManager": {"name": "pnpm", "version": "10.01.0"}}}'
expect "leading zero in devEngines.packageManager" 1 "devEngines.packageManager" pnpm_rejected=true

fixture pnpm-zero-components
put package.json '{"packageManager": "pnpm@10.0.0"}'
expect "a pnpm component that is 0 is accepted" 0 "" pnpm=10.0.0

fixture pnpm-devengines-two-entries
put package.json '{"devEngines": {"packageManager": [{"name": "pnpm", "version": "10.1.0"}, {"name": "pnpm", "version": "9.15.0"}]}}'
expect "devEngines.packageManager with two pnpm entries" 1 "devEngines.packageManager" pnpm_rejected=true

fixture pnpm-devengines-no-version
put package.json '{"devEngines": {"packageManager": {"name": "pnpm"}}, "packageManager": "pnpm@9.15.0"}'
expect "devEngines.packageManager pnpm entry with no version leaves packageManager" 0 "" pnpm=9.15.0

fixture both-rejected
put package.json '{"packageManager": "pnpm@latest"}'
mise_node mise.toml 'lts/*'
expect "Node and pnpm both rejected" 2 "" node_rejected=true pnpm_rejected=true

fixture pnpm-unpinned
put package.json '{"packageManager": "npm@10.9.0"}'
expect "no pnpm pin" 0 ""

# =====================================================================
# Python accepted from each file, and the file order
# =====================================================================
fixture python-dot-mise
mise_python .mise.toml v3.12.4
mise_python mise.toml 3.13
expect "Python in .mise.toml, before mise.toml" 0 "" python=3.12.4 python_source=.mise.toml

fixture python-mise
mise_python mise.toml 3.13
put .tool-versions 'python 3.12'
expect "Python in mise.toml, before .tool-versions" 0 "" python=3.13 python_source=mise.toml

fixture python-mise-core
put mise.toml '[tools]' '"core:python" = "3.13"'
expect "mise [tools] core:python key" 0 "" python=3.13 python_source=mise.toml

fixture python-tool-versions
put .tool-versions 'nodejs-python 1' 'python 3.12.1 # pinned'
expect "Python in .tool-versions" 0 "" python=3.12.1 python_source=.tool-versions

fixture python-mise-without-python
put .mise.toml '[tools]' 'node = "22"' '"pipx:python" = "2"' '[env]' 'python = "2"'
put .tool-versions 'python 3.12' 'node 20'
expect "a mise file naming no Python does not stop its search" 0 "" \
  node=22 node_source=.mise.toml python=3.12 python_source=.tool-versions

fixture python-after-pnpm
put mise.toml '[tools]' 'node = "22"' 'python = "3.13"'
put package.json '{"packageManager": "pnpm@9.15.0"}'
expect "Node, pnpm and Python together, in output order" 0 "" \
  node=22 node_source=mise.toml pnpm=9.15.0 python=3.13 python_source=mise.toml

i=0
for version in 3 3.11 3.11.0 3.100 4 4.0 20.1; do
  i=$((i + 1))
  fixture "python-accepted-$i"
  put .tool-versions "python $version"
  expect "Python accepted: $version" 0 "" "python=$version" python_source=.tool-versions
done

# =====================================================================
# no Python pin
# =====================================================================
fixture python-package-json
put package.json '{"devEngines": {"runtime": {"name": "python", "version": "3.12"}}, "engines": {"python": "3.12"}}'
expect "package.json is no source of Python" 0 ""

fixture python-lookalikes
put mise.toml '[tools]' 'python3 = "3.13"'
put .tool-versions 'python3 3.13' '# python 3.13'
expect "a python3 key, a python3 line and a commented python line are no Python pin" 0 ""

# =====================================================================
# rejected Python pins; no later file is read
# =====================================================================
# Each version is read from mise.toml, beside a valid .tool-versions, and
# from .tool-versions.
i=0
for version in '>=3.12' '^3.12' latest 3.x system ref:v3.12.0 3.13.0rc1 3.012 \
  0 2 3.0 3.1 3.9.18 3.10 3.10.14 2.7.18; do
  i=$((i + 1))
  fixture "python-rejected-mise-$i"
  mise_python mise.toml "$version"
  put .tool-versions 'python 3.13'
  expect "Python rejected in mise.toml: $version" 1 "mise.toml: Python is not pinned in an accepted form; accepted: " \
    python_rejected=true
  fixture "python-rejected-tool-versions-$i"
  put .tool-versions "python $version"
  expect "Python rejected in .tool-versions: $version" 1 \
    ".tool-versions: Python is not pinned in an accepted form; accepted: " python_rejected=true
done

fixture python-rejected-dot-mise
mise_python .mise.toml 3.10
mise_python mise.toml 3.13
expect "Python rejected in .mise.toml, mise.toml not read" 1 ".mise.toml" python_rejected=true

# reject_mise_python <name> <line>... -- reject_mise, for Python.
i=0
reject_mise_python() {
  local name="$1"
  shift
  i=$((i + 1))
  fixture "reject-mise-python-form-$i"
  put mise.toml "$@"
  put .tool-versions 'python 3.13'
  expect "$name" 1 "mise.toml" python_rejected=true
}
reject_mise_python 'mise [tools] python array' '[tools]' 'python = ["3.13", "3.12"]'
reject_mise_python 'mise [tools] python inline table' '[tools]' 'python = { version = "3.13" }'
reject_mise_python 'mise [tools] python unquoted' '[tools]' 'python = 3.13'
reject_mise_python 'mise [tools] python and core:python keys' '[tools]' 'python = "3.13"' '"core:python" = "3.13"'

fixture python-rejected-two-versions
put .tool-versions 'python 3.13 3.12'
expect ".tool-versions python line with two versions" 1 ".tool-versions" python_rejected=true

fixture python-rejected-two-lines
put .tool-versions 'python 3.13' 'python 3.12'
expect ".tool-versions with two python lines" 1 ".tool-versions" python_rejected=true

fixture python-rejected-bare
put .tool-versions 'python'
expect ".tool-versions python line with no version" 1 ".tool-versions" python_rejected=true

fixture python-rejected-names-minimum
mise_python mise.toml 3.10
expect "a rejected Python warning names the minimum" 1 "3.11 or later" python_rejected=true

fixture python-rejected-quotes-nothing
mise_python mise.toml secret-content
expect "a rejected Python warning quotes nothing the file holds" 1 "!secret-content" python_rejected=true

fixture python-and-node-rejected
put mise.toml '[tools]' 'node = "lts"' 'python = "latest"'
expect "Node and Python both rejected, a warning each" 2 "" node_rejected=true python_rejected=true

fixture python-rejected-node-accepted
put mise.toml '[tools]' 'node = "22"' 'python = "latest"'
expect "a rejected Python leaves Node" 1 "mise.toml: Python" node=22 node_source=mise.toml python_rejected=true

# A mise file that is not TOML rejects only a tool no earlier file specified.
fixture python-unreadable-after-python
mise_python .mise.toml 3.13
put mise.toml '[tools'
expect "a mise.toml that is not TOML, after a .mise.toml Python pin" 1 "mise.toml: the file could not be read as TOML" \
  node_rejected=true python=3.13 python_source=.mise.toml

fixture python-unreadable-after-node
mise_node .mise.toml 22
put mise.toml '[tools'
put .tool-versions 'python 3.13'
expect "a mise.toml that is not TOML, after a .mise.toml Node pin" 1 "mise.toml: the file could not be read as TOML" \
  node=22 node_source=.mise.toml python_rejected=true

# =====================================================================
# warning prefixes
# =====================================================================
fixture warning-local
mise_node mise.toml '>=22'
GH=false
expect "warning prefix outside GitHub Actions" 1 "toolchain-versions: warning: mise.toml" node_rejected=true

fixture warning-github
mise_node mise.toml '>=22'
GH=true
expect "::warning:: prefix under GitHub Actions" 1 "::warning::mise.toml" node_rejected=true
GH=false

# =====================================================================
# exit 2
# =====================================================================
# Each case's PATH holds dasel v3 unless the case replaces it, so only the
# check the case exists for can stop the run.
fixture usage-two-arguments
expect_usage "two arguments" "" \
  "takes at most one argument, got 2; usage: toolchain-versions.sh [DIR]" "$F" "$F"

fixture usage-a-file
put a-file 'x'
expect_usage "a file, not a directory" "" "'$F/a-file' is not a directory" "$F/a-file"

fixture usage-missing-path
expect_usage "a missing path" "" "'$F/missing' is not a directory" "$F/missing"

fixture usage-empty-path
expect_usage "an empty path" "" "'' is not a directory" ""

# fake_dasel <name> <version> <exit status> -- a PATH directory holding only
# a dasel that prints <version> for `dasel version`, and for any other
# command prints nothing and exits with <exit status>.
fake_dasel() {
  mkdir -p "$TMP/$1"
  printf '%s\n' '#!/bin/sh' "if [ \"\$1\" = version ]; then echo $2; exit 0; fi" "exit $3" > "$TMP/$1/dasel"
  chmod +x "$TMP/$1/dasel"
}
fake_dasel dasel-v2 2.8.1 0
fake_dasel dasel-v4 4.0.0 0
fake_dasel dasel-dev development 0
fake_dasel dasel-3-11 3.11.2 0
fake_dasel dasel-3-0 v3.0.0 0
fake_dasel dasel-3-12-rc 3.12.0-rc.1 0
fake_dasel dasel-fails 3.12.0 1
fake_dasel dasel-silent v3.12.0 0
mkdir -p "$TMP/no-dasel"

fixture usage-no-dasel
expect_usage "no dasel on PATH" "$TMP/no-dasel" "dasel v3 is required, and no dasel is on PATH" "$F"

fixture usage-dasel-v2
expect_usage "dasel v2 on PATH" "$TMP/dasel-v2" "dasel v3 is required, and the dasel on PATH is not version 3" "$F"

fixture usage-dasel-v4
expect_usage "dasel v4 on PATH" "$TMP/dasel-v4" "dasel v3 is required, and the dasel on PATH is not version 3" "$F"

fixture usage-dasel-dev
expect_usage "a dasel with no version on PATH" "$TMP/dasel-dev" \
  "dasel v3 is required, and the dasel on PATH is not version 3" "$F"

fixture usage-dasel-3-11
expect_usage "dasel 3.11.2 on PATH" "$TMP/dasel-3-11" \
  "dasel 3.12.0 or later is required, and the dasel on PATH is older" "$F"

fixture usage-dasel-3-0
expect_usage "dasel v3.0.0 on PATH" "$TMP/dasel-3-0" \
  "dasel 3.12.0 or later is required, and the dasel on PATH is older" "$F"

fixture usage-dasel-3-12-rc
expect_usage "dasel 3.12.0-rc.1 on PATH" "$TMP/dasel-3-12-rc" \
  "dasel 3.12.0 or later is required, and the dasel on PATH is older" "$F"

# =====================================================================
# a dasel that fails or prints nothing is never a silent absence
# =====================================================================
fixture dasel-fails-mise
mise_node mise.toml 20
put .tool-versions 'node 22'
TV_PATH="$TMP/dasel-fails"
expect "a failing dasel on mise.toml" 1 "mise.toml: the file could not be read as TOML" \
  node_rejected=true python_rejected=true

fixture dasel-silent-mise
mise_node .mise.toml 20
TV_PATH="$TMP/dasel-silent"
expect "a dasel printing nothing on .mise.toml" 1 ".mise.toml: the file could not be read as TOML" \
  node_rejected=true python_rejected=true

fixture dasel-fails-package
put package.json '{"devEngines": {"runtime": {"name": "node", "version": "22"}}, "packageManager": "pnpm@9.15.0"}'
TV_PATH="$TMP/dasel-fails"
expect "a failing dasel on package.json makes it unusable" 1 "package.json could not be read as a JSON object" \
  node_rejected=true pnpm_rejected=true

fixture dasel-silent-package
put package.json '{"devEngines": {"runtime": {"name": "node", "version": "22"}}, "packageManager": "pnpm@9.15.0"}'
TV_PATH="$TMP/dasel-silent"
expect "a dasel printing nothing on package.json makes it unusable" 1 "package.json could not be read as a JSON object" \
  node_rejected=true pnpm_rejected=true

fixture dasel-fails-package-after-tool-versions
put package.json '{"packageManager": "pnpm@9.15.0"}'
put .tool-versions 'node 20'
TV_PATH="$TMP/dasel-fails"
expect "a failing dasel on package.json after a .tool-versions pin" 1 "package.json could not be read as a JSON object" \
  node=20 node_source=.tool-versions pnpm_rejected=true

fixture dasel-fails-tool-versions
put .tool-versions 'node 20'
TV_PATH="$TMP/dasel-fails"
expect ".tool-versions is read without dasel" 0 "" node=20 node_source=.tool-versions
TV_PATH=

# A dasel whose query, given no -c or --config, fails as one does on a
# ~/dasel.yaml that does not parse, and otherwise runs the dasel on PATH.
# dasel finds ~/dasel.yaml through the account's passwd entry rather than
# HOME, so no HOME fixture stands in for this.
mkdir -p "$TMP/dasel-bad-config"
printf '%s\n' '#!/bin/sh' \
  "if [ \"\$1\" != version ]; then" \
  "  for a in \"\$@\"; do" \
  "    case \$a in -c | --config | --config=*) exec \"$REAL_DASEL\" \"\$@\" ;; esac" \
  '  done' \
  '  echo "dasel: error: error parsing config file" >&2' \
  '  exit 1' \
  'fi' \
  "exec \"$REAL_DASEL\" \"\$@\"" > "$TMP/dasel-bad-config/dasel"
chmod +x "$TMP/dasel-bad-config/dasel"

fixture dasel-default-config
mise_node mise.toml 22
put package.json '{"packageManager": "pnpm@9.15.0"}'
TV_PATH="$TMP/dasel-bad-config"
expect "a malformed default dasel config is never read" 0 "" node=22 node_source=mise.toml pnpm=9.15.0
TV_PATH=

# DIR defaults to `.`.
fixture default-dir
put .tool-versions 'node 22'
NO_ARG=1
expect "no argument reads ." 0 "" node=22 node_source=.tool-versions
NO_ARG=

# =====================================================================
echo
echo "toolchain-versions self-test: $pass passed, $fail failed."
[ "$fail" -eq 0 ]
