#!/usr/bin/env bash
#
# toolchain-versions.sh -- reports the Node and pnpm versions a repo pins.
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
#   pnpm_rejected  true: the field that decides pnpm is not a release, or
#                  package.json exists and dasel cannot read it as an object
#
# Accepted forms, where a version is MAJOR, MAJOR.MINOR or MAJOR.MINOR.PATCH,
# optionally prefixed v, a release is X.Y.Z[-prerelease], and no component of
# a version or of X.Y.Z has a leading zero:
#
#   .mise.toml, mise.toml      exactly one node, nodejs or core:node key in
#                              the tools table, set to a version string
#   .tool-versions             exactly one node or nodejs line: the word and
#                              one version
#   devEngines.runtime         exactly one entry named node, whose version is
#                              a version string
#   devEngines.packageManager  exactly one entry named pnpm, whose version is
#                              a release
#   packageManager             pnpm@<release>, then an optional +suffix
#
# Node is named by a node, nodejs or core:node key in a mise tools table, a
# node or nodejs line, or a devEngines.runtime node entry that has a version
# or is one of several; pnpm by a devEngines.packageManager pnpm entry that
# has a version or is one of several, else a packageManager starting pnpm@.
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
# In a pattern with no group before NODE_ERE, BASH_REMATCH[1] is the
# matched version without its v.
NODE_ERE="v?(${VERSION_ERE})"
PNPM_ERE="${NUM_ERE}[.]${NUM_ERE}[.]${NUM_ERE}(-[0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?"

NODE_FORM='MAJOR, MAJOR.MINOR or MAJOR.MINOR.PATCH, optionally prefixed v, no component with a leading zero'
PNPM_FORM='X.Y.Z with an optional -prerelease, no component of X.Y.Z with a leading zero'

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

# query <format> <path> <query> -- dasel's JSON result, past any UTF-8 BOM.
# LC_ALL=C makes `read -n 3` count bytes.
query() {
  local LC_ALL=C mark=''
  IFS= read -r -d '' -n 3 mark < "$dir/$2" || true
  if [ "$mark" = $'\xef\xbb\xbf' ]; then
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

# Prints "<deciding field> <version>", "rejected <that field>" or "none".
append PNPM_QUERY <<'DASEL'
$field = "packageManager"; $name = "pnpm";
DASEL
PNPM_QUERY+=$ENTRIES
append PNPM_QUERY <<'DASEL'
$pm = $root.has("packageManager") ? $root.packageManager : null;
$named = typeOf($pm) == "string" ? $pm.startsWith("pnpm@") : false;
$parts = $named ? $pm.trimPrefix("pnpm@").split("+") : [""];
if (len($entries) > 1) { "rejected devEngines.packageManager" }
elseif ($one.has("version")) {
  typeOf($one.version) == "string" ? "devEngines.packageManager " + $one.version : "rejected devEngines.packageManager"
}
elseif ($named) { "packageManager " + $parts[0] }
else { "none" }
DASEL

# Prints "none", "ok <version>" or "rejected" for the tools table's Node key.
append MISE_QUERY <<'DASEL'
$tools = typeOf($root) == "map" ? ($root.has("tools") ? $root.tools : null) : null;
$keys = typeOf($tools) == "map" ? $tools.keys().filter($this == "node" || $this == "nodejs" || $this == "core:node") : [];
$value = len($keys) == 1 ? $tools.get($keys[0]) : null;
if (len($keys) == 0) { "none" }
elseif (len($keys) > 1) { "rejected" }
elseif (typeOf($value) == "string") { "ok " + $value }
else { "rejected" }
DASEL

# mise_result <path> -- `none`, `ok <version>`, `rejected` or `unreadable`.
mise_result() {
  local result
  result=$(query toml "$1" "$MISE_QUERY") || result=
  if [ "$result" = '"none"' ] || [ "$result" = '"rejected"' ]; then
    printf '%s\n' "${result//\"/}"
  elif [[ $result =~ ^\"ok\ $NODE_ERE\"$ ]]; then
    printf 'ok %s\n' "${BASH_REMATCH[1]}"
  elif [[ $result =~ ^\"ok\  ]]; then
    echo rejected
  else
    echo unreadable
  fi
}

# tool_versions_result <path> -- `none`, `ok <version>` or `rejected`.
tool_versions_result() {
  local LC_ALL=C line word version extra lines=0 found='' bad=''
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%%#*}
    line=${line//[[:space:]]/ }
    line=${line#"${line%%[! ]*}"}
    word=${line%% *}
    line=${line#"$word"}
    line=${line#"${line%%[! ]*}"}
    version=${line%% *}
    extra=${line#"$version"}
    extra=${extra// /}
    if [ "$word" != node ] && [ "$word" != nodejs ]; then
      continue
    fi
    lines=$((lines + 1))
    if [ -z "$extra" ] && [[ $version =~ ^$NODE_ERE$ ]]; then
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

node=
node_source=
node_rejected=
pnpm=
pnpm_rejected=

# node_from <path> <result> <accepted form> -- applies a result; fails on none.
node_from() {
  case $2 in
    none) return 1 ;;
    "ok "*)
      node=${2#ok }
      node_source=$1
      ;;
    unreadable)
      node_rejected=true
      warn "$1: the file could not be read as TOML; accepted: $3"
      ;;
    unusable)
      node_rejected=true
      ;;
    *)
      node_rejected=true
      warn "$1: Node is not pinned in an accepted form; accepted: $3"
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
  elif [[ $runtime =~ ^\"ok\ $NODE_ERE\"$ ]]; then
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

mise_form="a tools table with exactly one of node, nodejs and core:node, set to a string that is $NODE_FORM"
if readable .mise.toml && node_from .mise.toml "$(mise_result .mise.toml)" "$mise_form"; then
  :
elif readable mise.toml && node_from mise.toml "$(mise_result mise.toml)" "$mise_form"; then
  :
elif readable .tool-versions && node_from .tool-versions "$(tool_versions_result .tool-versions)" \
  "exactly one node or nodejs line holding one version, $NODE_FORM"; then
  :
else
  node_from package.json "$runtime_result" \
    "exactly one devEngines.runtime entry named node, whose version is $NODE_FORM" || true
fi

if [ "$pnpm_result" = unusable ]; then
  pnpm_rejected=true
elif [[ $pnpm_result =~ ^\"(devEngines[.])?packageManager\ ($PNPM_ERE)\"$ ]]; then
  pnpm=${BASH_REMATCH[2]}
elif [[ $pnpm_result =~ ^\"(rejected\ )?devEngines[.]packageManager[\ \"] ]]; then
  pnpm_rejected=true
  warn "package.json devEngines.packageManager: pnpm is not pinned in an accepted form; accepted: exactly one entry named pnpm, whose version is $PNPM_FORM"
elif [[ $pnpm_result =~ ^\"packageManager\  ]]; then
  pnpm_rejected=true
  warn "package.json packageManager: pnpm is not pinned in an accepted form; accepted: pnpm@$PNPM_FORM, then an optional +suffix"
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
emit pnpm_rejected "$pnpm_rejected"
