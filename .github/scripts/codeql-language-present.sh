#!/usr/bin/env bash
#
# codeql-language-present.sh
#
# Installed at <repo-root>/.github/scripts/codeql-language-present.sh by
# the converger (SCRIPTS in src/converge/files.ts), alongside the CodeQL
# workflow at <repo-root>/.github/workflows/codeql.yml. It has no
# placeholders. The one part that differs between repos is the
# `codeql-paths-ignore` slot in ls_present, filled from the repo's own
# settings file when the converger renders the script.
#
# Runtime language-presence detection for the CodeQL workflow. The
# workflow's detect STEP calls this script in `--matrix` mode and splits
# the emitted entries by RUNNER at RUNTIME (per PR): the ubuntu-latest
# languages become the comma-separated `languages:` list handed to the
# single `codeql-required` job's one init+analyze pair, and any
# non-ubuntu language (today only swift, on macOS) drives the separate
# `analyze-swift` job, which exists only when that set is non-empty. So
# a language is analyzed IFF the tracked tree holds that language's source
# outside the repo's `codeql-paths-ignore` patterns at that moment. A
# language that lands AFTER setup is analyzed on the next PR with nothing
# re-installed; an absent language is not analyzed at all (fails OPEN — no
# phantom check).
#
# Every mode below shares ONE `present()` predicate (a `git ls-files`
# check per language, plus the unconditional `actions` floor), defined
# once here, so what a single-language query reports cannot drift from
# what `--matrix` hands the workflow, and therefore cannot drift from
# what the analyze steps actually run.
#
# Modes:
#   --matrix          Emit a single-line JSON array of {language,runner}
#                     entries for every PRESENT language, e.g.
#                     [{"language":"python","runner":"ubuntu-latest"},
#                      {"language":"actions","runner":"ubuntu-latest"}]
#                     The empty case emits `[]` (valid JSON — NOT an empty
#                     string): `jq` given an empty string does not fail,
#                     it prints nothing and exits 0, so the workflow's
#                     split would silently derive empty language lists
#                     and trip its "no ubuntu language" invariant guard.
#                     `actions` is an unconditional floor, so the ubuntu
#                     list is never empty in practice anyway.
#                     `swift`, when present, carries runner=macos-latest;
#                     every other language carries runner=ubuntu-latest.
#                     The flag name predates the issue-#77 collapse of
#                     the analyze matrix into one job, and is kept
#                     because the workflow invokes it by that name.
#   --list            Emit the present languages one per line (for humans
#                     / the self-test). Same detection as --matrix.
#   <language>        Emit `present` / `absent` for one language and exit
#                     0 (present) / 1 (absent). Used by the self-test to
#                     exercise each predicate independently. `actions`
#                     is always `present`.
#
# Supported languages (CodeQL 2.26+, all GA — verify against the CodeQL
# supported-languages docs):
#   javascript-typescript, python, go, java-kotlin, csharp, c-cpp,
#   ruby, rust, swift, actions
#
# Presence heuristics via `git ls-files` (tracked files only, so
# gitignored generated/vendored trees never count; the grep excludes
# vendored trees force-added by mistake, and the repo's
# `codeql-paths-ignore` the files it matches). Swift is detected cheaply on
# Ubuntu here (a `git ls-files` for `*.swift`); ONLY when present does
# --matrix add its macos-latest entry, so a Swift-less repo never
# provisions macOS.
#
# Exit codes:
#   0 -- success (--matrix / --list always; <language> when present)
#   1 -- <language> mode: the language is absent
#   2 -- usage error
#
# bash 3.2 compatible (no `mapfile`, no associative arrays) so the
# script and its self-test run on macOS too.
#
# Used by .github/workflows/codeql.yml.

set -uo pipefail

MODE="${1:-}"

if [ -z "$MODE" ]; then
  echo "usage: $0 <--matrix|--list|LANGUAGE>" >&2
  exit 2
fi

EXCLUDE_RE='(^|/)(node_modules|vendor|cdk\.out|\.build)/'

# The full armed set, in a stable order. `actions` last so it reads as
# the floor.
ALL_LANGUAGES="javascript-typescript python go java-kotlin csharp c-cpp ruby rust swift actions"

# ls_present <glob>...  -> exit 0 if any tracked, non-vendored file
# matches at least one glob; exit 1 otherwise. Never prints. A file the
# repo's `codeql-paths-ignore` leaves out of analysis does not count, so a
# language found only among such files is absent. Paths are
# NUL-terminated (`-z`), so git never quotes one and the grep's `^`
# anchors at the path's first character.
ls_present() {
  local hit
  # codeql-paths-ignore renders here: leave out the files it matches.
  hit="$(git ls-files -z "$@" 2>/dev/null | grep -zvE "$EXCLUDE_RE" | tr '\0' '\n' | head -n 1)"
  [ -n "$hit" ]
}

# present <language> -> exit 0 when ls_present finds the language's source.
# `actions` is the unconditional floor (the converger always installs
# workflows).
present() {
  case "$1" in
    javascript-typescript)
      ls_present '*.js' '*.jsx' '*.ts' '*.tsx' '*.mjs' '*.cjs' '*.vue'
      ;;
    python)
      ls_present '*.py'
      ;;
    go)
      ls_present '*.go'
      ;;
    java-kotlin)
      ls_present '*.java' '*.kt' '*.kts'
      ;;
    csharp)
      ls_present '*.cs'
      ;;
    c-cpp)
      ls_present '*.c' '*.h' '*.cpp' '*.cc' '*.cxx' '*.hpp' '*.hh'
      ;;
    ruby)
      ls_present '*.rb' '*Gemfile' '*Rakefile'
      ;;
    rust)
      ls_present '*.rs' '*Cargo.toml'
      ;;
    swift)
      ls_present '*.swift'
      ;;
    actions)
      return 0 # always present (floor) — needs no source
      ;;
    *)
      echo "unknown CodeQL language: $1" >&2
      exit 2
      ;;
  esac
}

# runner_for <language> -> the runs-on value for the job that analyzes
# that language. Swift analysis requires macOS; everything else runs on
# Ubuntu. This function is the single owner of that rule: the workflow
# splits the emitted entries on their runner value rather than restating
# which language needs macOS.
runner_for() {
  case "$1" in
    swift) echo "macos-latest" ;;
    *)     echo "ubuntu-latest" ;;
  esac
}

case "$MODE" in
  --matrix)
    # Build a JSON array of {language,runner} objects for present
    # languages. Emit `[]` (never an empty string) in the no-match case
    # so the workflow's `jq` split parses it cleanly.
    entries=""
    for lang in $ALL_LANGUAGES; do
      if present "$lang"; then
        entry="{\"language\":\"$lang\",\"runner\":\"$(runner_for "$lang")\"}"
        if [ -z "$entries" ]; then
          entries="$entry"
        else
          entries="$entries,$entry"
        fi
      fi
    done
    json="[$entries]"
    # STDOUT IS THE WHOLE INTERFACE. This mode used to ALSO write
    # `languages=$json` into `$GITHUB_OUTPUT`, which the retired `detect`
    # job re-exported as a job output for its `analyze` matrix to consume.
    # The issue-#77 collapse removed that job, and the detect STEP that
    # replaced it captures this stdout and derives its OWN
    # `ubuntu_languages` / `swift_languages` / `swift_runner` outputs from
    # it. Nothing reads a `languages` output any more, so writing one back
    # would be dead code. Do not reinstate it.
    echo "$json"
    exit 0
    ;;
  --list)
    for lang in $ALL_LANGUAGES; do
      if present "$lang"; then
        echo "$lang"
      fi
    done
    exit 0
    ;;
  *)
    # Single-language query.
    if present "$MODE"; then
      echo "present"
      exit 0
    else
      echo "absent"
      exit 1
    fi
    ;;
esac
