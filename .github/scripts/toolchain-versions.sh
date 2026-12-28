#!/usr/bin/env bash
#
# toolchain-versions.sh -- reports the Node, pnpm and Python versions a repo
# pins.
#
# Usage: toolchain-versions.sh [DIR]
#
# DIR is the directory to read, `.` when omitted. Needs dasel 3.12.0 or a
# later 3.x on PATH.
#
# Output: zero or more key=value lines on stdout, in this order, none empty:
#
#   node           MAJOR, MAJOR.MINOR or MAJOR.MINOR.PATCH, from the first of
#                  .mise.toml, mise.toml, .tool-versions and package.json
#                  devEngines.runtime that specifies Node
#   node_source    the file `node` came from, relative to DIR
#   node_rejected  true: that first candidate is not one exact version, or is
#                  a mise file dasel cannot read; or no earlier candidate
#                  specifies Node and package.json is unusable
#   pnpm           the X.Y.Z[-prerelease] release package.json pins, in
#                  devEngines.packageManager or else packageManager
#   pnpm_sha512    the lowercase hex of the +sha512.<hex> suffix of the pin
#                  `pnpm` came from; absent where that pin has no such suffix
#   pnpm_rejected  true: the field that decides pnpm is not an accepted pin,
#                  or package.json exists and dasel cannot read it as an
#                  object
#   python         MAJOR, MAJOR.MINOR or MAJOR.MINOR.PATCH, 3.11 or later, from
#                  the first of .mise.toml, mise.toml and .tool-versions that
#                  specifies Python
#   python_source  the file `python` came from, relative to DIR
#   python_rejected  true: that first candidate is not one exact version, is a
#                  version below 3.11, or is a mise file dasel cannot read
#
# Accepted forms, where a version is MAJOR, MAJOR.MINOR or MAJOR.MINOR.PATCH,
# optionally prefixed v, a release is X.Y.Z[-prerelease], no component of a
# version or of X.Y.Z has a leading zero, and a pin is a release, then an
# optional +suffix that, where it holds `sha512.` at all, is +sha512.<hex>:
#
#   .mise.toml, mise.toml      for Node, exactly one node, nodejs or core:node
#                              key in the tools table, and for Python exactly
#                              one python or core:python key, each set to a
#                              version string
#   .tool-versions             for Node, exactly one node or nodejs line, and
#                              for Python exactly one python line: the word
#                              and one version
#   devEngines.runtime         exactly one entry named node, whose version is
#                              a version string
#   devEngines.packageManager  exactly one entry named pnpm, whose version is
#                              a pin
#   packageManager             pnpm@<pin>
#
# A Python version is accepted only at 3.11 or later, 3 included: the
# dependency gates parse pyproject.toml with tomllib, which Python 3.11 added.
#
# Node is named by a node, nodejs or core:node key in a mise tools table, a
# node or nodejs line, or a devEngines.runtime node entry that has a version
# or is one of several; pnpm by a devEngines.packageManager pnpm entry that
# has a version or is one of several, else a packageManager starting pnpm@;
# Python by a python or core:python key in a mise tools table, or a python
# line, and never by package.json.
# When the first source that names a tool does so in a form the accepted
# forms above exclude, it yields that tool's _rejected key and a warning.
#
# Warnings: one stderr line each, `::warning::<message>` when GITHUB_ACTIONS
# is `true`, else `toolchain-versions: warning: <message>`.
#
# Exit codes:
#   0 -- the versions were reported, warnings included
#   2 -- more than one argument, DIR is not a directory, or no dasel on PATH
#        that is major version 3 and 3.12.0 or later

set -euo pipefail

# die <message> -- prints the error line on stderr and exits 2.
die() {
  printf 'toolchain-versions: error: %s\n' "$1" >&2
  exit 2
}

if [ "$#" -gt 1 ]; then
  die "takes at most one argument, got $#; usage: toolchain-versions.sh [DIR]"
fi
dir=${1-.}
if [ ! -d "$dir" ]; then
  die "'$dir' is not a directory"
fi
if ! command -v dasel >/dev/null 2>&1; then
  die "dasel v3 is required, and no dasel is on PATH"
fi
dasel_version=$(dasel version 2>/dev/null) || dasel_version=
if [[ ! $dasel_version =~ ^v?3[.]([0-9]+)([.]([0-9]+))?([.-].*)?$ ]]; then
  die "dasel v3 is required, and the dasel on PATH is not version 3"
fi
dasel_minor=${BASH_REMATCH[1]}
dasel_patch=${BASH_REMATCH[3]}
dasel_rest=${BASH_REMATCH[4]}
if [[ $dasel_minor =~ ^0*([0-9]|1[01])$ ]] \
  || { [[ $dasel_minor =~ ^0*12$ && $dasel_patch =~ ^0*$ ]] && [[ $dasel_rest == -* ]]; }; then
  die "dasel 3.12.0 or later is required, and the dasel on PATH is older"
fi

NUM_ERE='(0|[1-9][0-9]*)'
VERSION_ERE="${NUM_ERE}([.]${NUM_ERE})?([.]${NUM_ERE})?"
# In a pattern with no group before PIN_ERE, BASH_REMATCH[1] is the
# matched version without its v.
PIN_ERE="v?(${VERSION_ERE})"
# A mise_result or tool_versions_result accepting a version below 3.11; a
# bare 3 is not one.
OLD_PYTHON_ERE='^ok ([0-2]|3[.]([0-9]|10))([.]|$)'
PNPM_ERE="${NUM_ERE}[.]${NUM_ERE}[.]${NUM_ERE}(-[0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?"

VERSION_FORM='MAJOR, MAJOR.MINOR or MAJOR.MINOR.PATCH, optionally prefixed v, no component with a leading zero'
PYTHON_FORM="$VERSION_FORM, and is 3 or is 3.11 or later"
PNPM_FORM='X.Y.Z with an optional -prerelease, no component of X.Y.Z with a leading zero, then an optional +suffix that, where it holds sha512., is +sha512.<hex>'

# warn <message> -- prints one warning line on stderr, as GITHUB_ACTIONS selects.
warn() {
  if [ "${GITHUB_ACTIONS-}" = true ]; then
    printf '::warning::%s\n' "$1" >&2
  else
    printf 'toolchain-versions: warning: %s\n' "$1" >&2
  fi
}

# readable <path> -- whether DIR/<path> is a readable file, via any symlink.
readable() {
  [ -f "$dir/$1" ] && [ -r "$dir/$1" ]
}

BOM=$'\xef\xbb\xbf'

# starts_with_bom <path> -- whether DIR/<path> starts with a UTF-8 BOM.
# LC_ALL=C makes `read -n 3` count bytes. `-d ''` makes a NUL end the read;
# without it bash 5 drops the NUL, and a BOM one precedes or splits would
# match.
starts_with_bom() {
  local LC_ALL=C start=''
  IFS= read -r -d '' -n 3 start < "$dir/$1" || true
  [ "$start" = "$BOM" ]
}

# query <format> <path> <query> -- dasel's JSON result, past any UTF-8 BOM.
# LC_ALL=C makes `read -n 3` count bytes.
query() {
  local LC_ALL=C mark
  if starts_with_bom "$2"; then
    { IFS= read -r -d '' -n 3 mark && dasel -c /dev/null -i "$1" -o json --compact "$3"; } < "$dir/$2" 2>/dev/null
  else
    dasel -c /dev/null -i "$1" -o json --compact "$3" < "$dir/$2" 2>/dev/null
  fi
}

# append <var> -- appends its stdin, a quoted dasel heredoc, to <var>.
append() {
  local text
  IFS= read -r -d '' text || true
  printf -v "$1" '%s%s' "${!1-}" "$text"
}

# Sets $entries to devEngines.<$field>'s $name objects, $one to the lone one.
append ENTRIES <<'DASEL'
$de = $root.has("devEngines") ? $root.devEngines : null;
$f = typeOf($de) == "map" ? ($de.has($field) ? $de.get($field) : null) : null;
$list = typeOf($f) == "array" ? $f : [$f];
$entries = $list.filter(typeOf($this) == "map" ? (has("name") ? (typeOf(name) == "string" ? name == $name : false) : false) : false);
$one = len($entries) == 1 ? $entries[0] : {};
DASEL

# Prints "map" when package.json is a single JSON object.
append PACKAGE_QUERY <<'DASEL'
typeOf($root)
DASEL

# Prints "none", "ok <version>" or "rejected" for devEngines.runtime's node.
append RUNTIME_QUERY <<'DASEL'
$field = "runtime"; $name = "node";
DASEL
RUNTIME_QUERY+=$ENTRIES
append RUNTIME_QUERY <<'DASEL'
if (len($entries) == 0) { "none" }
elseif (len($entries) > 1) { "rejected" }
elseif ($one.has("version") == false) { "none" }
elseif (typeOf($one.version) == "string") { "ok " + $one.version }
else { "rejected" }
DASEL

# Prints "<deciding field> <pin>", "rejected <that field>" or "none".
append PNPM_QUERY <<'DASEL'
$field = "packageManager"; $name = "pnpm";
DASEL
PNPM_QUERY+=$ENTRIES
append PNPM_QUERY <<'DASEL'
$pm = $root.has("packageManager") ? $root.packageManager : null;
$named = typeOf($pm) == "string" ? $pm.startsWith("pnpm@") : false;
if (len($entries) > 1) { "rejected devEngines.packageManager" }
elseif ($one.has("version")) {
  typeOf($one.version) == "string" ? "devEngines.packageManager " + $one.version : "rejected devEngines.packageManager"
}
elseif ($named) { "packageManager " + $pm.trimPrefix("pnpm@") }
else { "none" }
DASEL

# Prints "none", "ok <version>" or "rejected" for the tools table's key named
# $plain, $alias or $core.
append MISE_QUERY <<'DASEL'
$tools = typeOf($root) == "map" ? ($root.has("tools") ? $root.tools : null) : null;
$keys = typeOf($tools) == "map" ? $tools.keys().filter($this == $plain || $this == $alias || $this == $core) : [];
$value = len($keys) == 1 ? $tools.get($keys[0]) : null;
if (len($keys) == 0) { "none" }
elseif (len($keys) > 1) { "rejected" }
elseif (typeOf($value) == "string") { "ok " + $value }
else { "rejected" }
DASEL

append MISE_NODE_QUERY <<'DASEL'
$plain = "node"; $alias = "nodejs"; $core = "core:node";
DASEL
MISE_NODE_QUERY+=$MISE_QUERY

# Python has one plain name, so $alias repeats it.
append MISE_PYTHON_QUERY <<'DASEL'
$plain = "python"; $alias = "python"; $core = "core:python";
DASEL
MISE_PYTHON_QUERY+=$MISE_QUERY

# mise_result <path> <query> -- `none`, `ok <version>`, `rejected` or
# `unreadable`, for the tool <query> reads.
mise_result() {
  local result
  result=$(query toml "$1" "$2") || result=
  if [ "$result" = '"none"' ] || [ "$result" = '"rejected"' ]; then
    printf '%s\n' "${result//\"/}"
  elif [[ $result =~ ^\"ok\ $PIN_ERE\"$ ]]; then
    printf 'ok %s\n' "${BASH_REMATCH[1]}"
  elif [[ $result =~ ^\"ok\  ]]; then
    echo rejected
  else
    echo unreadable
  fi
}

# tool_versions_result <path> <word> [<alias>] -- `none`, `ok <version>` or
# `rejected`, for the lines starting <word> or <alias>, past any UTF-8 BOM.
tool_versions_result() {
  local LC_ALL=C line word version extra lines=0 found='' bad='' mark=''
  if starts_with_bom "$1"; then
    mark=$BOM
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    # The BOM is on the first line alone.
    line=${line#"$mark"}
    mark=
    line=${line%%#*}
    line=${line//[[:space:]]/ }
    line=${line#"${line%%[! ]*}"}
    word=${line%% *}
    line=${line#"$word"}
    line=${line#"${line%%[! ]*}"}
    version=${line%% *}
    extra=${line#"$version"}
    extra=${extra// /}
    if [ "$word" != "$2" ] && [ "$word" != "${3-$2}" ]; then
      continue
    fi
    lines=$((lines + 1))
    if [ -z "$extra" ] && [[ $version =~ ^$PIN_ERE$ ]]; then
      found=${BASH_REMATCH[1]}
    else
      bad=1
    fi
  done < "$dir/$1" 2>/dev/null
  if [ "$lines" -eq 0 ]; then
    echo none
  elif [ "$lines" -gt 1 ] || [ -n "$bad" ]; then
    echo rejected
  else
    echo "ok $found"
  fi
}

# python_result <result> -- the result, or `rejected` where it accepts a
# Python below 3.11.
python_result() {
  if [[ $1 =~ $OLD_PYTHON_ERE ]]; then
    echo rejected
  else
    printf '%s\n' "$1"
  fi
}

node=
node_source=
node_rejected=
pnpm=
pnpm_sha512=
pnpm_rejected=
python=
python_source=
python_rejected=

MISE_NODE_FORM="a tools table with exactly one of node, nodejs and core:node, set to a string that is $VERSION_FORM"
MISE_PYTHON_FORM="a tools table with exactly one of python and core:python, set to a string that is $PYTHON_FORM"

# Set once a mise file that is not TOML has been warned about. Such a file
# ends the search of every tool that reaches it, so no second one is read.
unreadable_warned=

# pin_from <Node|Python> <path> <result> <accepted form> -- applies a result to
# that tool's variables; fails on none.
pin_from() {
  local key=node
  if [ "$1" = Python ]; then
    key=python
  fi
  case $3 in
    none) return 1 ;;
    "ok "*)
      printf -v "$key" '%s' "${3#ok }"
      printf -v "${key}_source" '%s' "$2"
      ;;
    unreadable)
      printf -v "${key}_rejected" true
      if [ -z "$unreadable_warned" ]; then
        unreadable_warned=1
        warn "$2: the file could not be read as TOML; accepted: a TOML file; for Node, $MISE_NODE_FORM; for Python, $MISE_PYTHON_FORM"
      fi
      ;;
    unusable)
      printf -v "${key}_rejected" true
      ;;
    *)
      printf -v "${key}_rejected" true
      warn "$2: $1 is not pinned in an accepted form; accepted: $4"
      ;;
  esac
}

runtime_result=none
pnpm_result='"none"'
if readable package.json; then
  package=$(query json package.json "$PACKAGE_QUERY") || package=
  runtime=
  if [ "$package" = '"map"' ]; then
    runtime=$(query json package.json "$RUNTIME_QUERY") || runtime=
    pnpm_result=$(query json package.json "$PNPM_QUERY") || pnpm_result=
  fi
  if [ "$runtime" = '"none"' ] || [ "$runtime" = '"rejected"' ]; then
    runtime_result=${runtime//\"/}
  elif [[ $runtime =~ ^\"ok\ $PIN_ERE\"$ ]]; then
    runtime_result="ok ${BASH_REMATCH[1]}"
  elif [[ $runtime =~ ^\"ok\  ]]; then
    runtime_result=rejected
  else
    runtime=
  fi
  # A query that fails, prints nothing or prints a shape its query never
  # yields makes package.json unusable.
  if [ -z "$runtime" ] || [[ ! $pnpm_result =~ ^\"(none|(rejected\ )?(devEngines[.])?packageManager[\ \"]) ]]; then
    warn "package.json could not be read as a JSON object, so neither Node nor pnpm is taken from it; accepted: a JSON object"
    runtime_result=unusable
    pnpm_result=unusable
  fi
fi

if readable .mise.toml \
  && pin_from Node .mise.toml "$(mise_result .mise.toml "$MISE_NODE_QUERY")" "$MISE_NODE_FORM"; then
  :
elif readable mise.toml \
  && pin_from Node mise.toml "$(mise_result mise.toml "$MISE_NODE_QUERY")" "$MISE_NODE_FORM"; then
  :
elif readable .tool-versions \
  && pin_from Node .tool-versions "$(tool_versions_result .tool-versions node nodejs)" \
    "exactly one node or nodejs line holding one version, $VERSION_FORM"; then
  :
else
  pin_from Node package.json "$runtime_result" \
    "exactly one devEngines.runtime entry named node, whose version is $VERSION_FORM" || true
fi

if readable .mise.toml \
  && pin_from Python .mise.toml "$(python_result "$(mise_result .mise.toml "$MISE_PYTHON_QUERY")")" "$MISE_PYTHON_FORM"; then
  :
elif readable mise.toml \
  && pin_from Python mise.toml "$(python_result "$(mise_result mise.toml "$MISE_PYTHON_QUERY")")" "$MISE_PYTHON_FORM"; then
  :
elif readable .tool-versions; then
  pin_from Python .tool-versions "$(python_result "$(tool_versions_result .tool-versions python)")" \
    "exactly one python line holding one version, $PYTHON_FORM" || true
fi

DEVENGINES_PNPM_WARNING="package.json devEngines.packageManager: pnpm is not pinned in an accepted form; accepted: exactly one entry named pnpm, whose version is $PNPM_FORM"
PACKAGE_MANAGER_PNPM_WARNING="package.json packageManager: pnpm is not pinned in an accepted form; accepted: pnpm@$PNPM_FORM"

if [ "$pnpm_result" = unusable ]; then
  pnpm_rejected=true
elif [[ $pnpm_result =~ ^\"(devEngines[.])?packageManager\ ($PNPM_ERE)([+].*)?\"$ ]]; then
  pnpm=${BASH_REMATCH[2]}
  pnpm_field=${BASH_REMATCH[1]}
  pnpm_suffix=${pnpm_result#\"*packageManager "$pnpm"}
  pnpm_suffix=${pnpm_suffix%\"}
  if [[ $pnpm_suffix =~ ^[+]sha512[.]([0-9A-Fa-f]+)$ ]]; then
    pnpm_sha512=$(printf '%s' "${BASH_REMATCH[1]}" | tr 'A-F' 'a-f')
  elif [[ $pnpm_suffix == *sha512.* ]]; then
    pnpm=
    pnpm_rejected=true
    if [ -n "$pnpm_field" ]; then
      warn "$DEVENGINES_PNPM_WARNING"
    else
      warn "$PACKAGE_MANAGER_PNPM_WARNING"
    fi
  fi
elif [[ $pnpm_result =~ ^\"(rejected\ )?devEngines[.]packageManager[\ \"] ]]; then
  pnpm_rejected=true
  warn "$DEVENGINES_PNPM_WARNING"
elif [[ $pnpm_result =~ ^\"packageManager\  ]]; then
  pnpm_rejected=true
  warn "$PACKAGE_MANAGER_PNPM_WARNING"
fi

# emit <key> <value> -- prints key=value when the value is set.
emit() {
  if [ -n "$2" ]; then
    printf '%s=%s\n' "$1" "$2"
  fi
}

emit node "$node"
emit node_source "$node_source"
emit node_rejected "$node_rejected"
emit pnpm "$pnpm"
emit pnpm_sha512 "$pnpm_sha512"
emit pnpm_rejected "$pnpm_rejected"
emit python "$python"
emit python_source "$python_source"
emit python_rejected "$python_rejected"
