#!/usr/bin/env bash
# Module: design
# Verifies the reusable-workflow input-type guard in scripts/check_design.py.
#
# A typed input is evaluated before the called workflow exists: a bare expression into a
# `boolean` or `number` input is a refused call - no job in the list, no log, and
# `needs.<job>.result` reads `failure` with nothing to read. That is how the 25.12.3
# upstream release was lost: upstream-watch.yml passed `${{ inputs.dry-run }}` to
# release-publish.yml's `type: boolean` input on a `schedule` run, where the `inputs`
# context is empty.
#
# The guard is only worth having if it reads every shape YAML authors actually write - a
# flow-mapping declaration, a block declaration, a quoted literal - and if what it cannot
# read is reported instead of skipped. So half of these cases are spellings and shapes.
#
#   ac-1 the guard rejects a bare expression into a boolean input, and takes it with a fallback
#   ac-1 it rejects a bare expression into a number input, an empty value and a wrong literal
#   ac-1 it rejects an input the called workflow does not declare
#   ac-1 it reports what it cannot parse - an entry it silently skipped would be an unchecked call
#   ac-2 every workflow in the repository passes the guard, and the check is registered
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../../.." && pwd)
source "$root/tests/lib/assert.sh"

cd "$root" || exit 1

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# The guard is a pure function of the workflow texts, so each case is a directory of small
# workflows written here instead of injected into a copy of the real tree.
guard_dir() { # <dir> -> problem count, then one `file: message` line per problem
  python3 - "$1" <<'PY'
import pathlib
import sys

sys.path.insert(0, "scripts")
import check_design

directory = pathlib.Path(sys.argv[1])
texts = {path.name: path.read_text(encoding="utf-8") for path in sorted(directory.glob("*.yml"))}
problems = check_design._workflow_call_input_problems(texts)
print(len(problems))
for where, message in problems:
    print(f"{where}: {message}")
PY
}

write_workflow() { # <dir> <file> <heredoc on stdin>
  mkdir -p "$1"
  cat >"$1/$2"
}

# The called side of the regression, declared the way release-publish.yml declares it: a
# block mapping whose `type:` sits on its own line.
write_publisher() { # <dir>
  write_workflow "$1" release-publish.yml <<'YAML'
name: Publish
on:
  workflow_call:
    inputs:
      tag:
        description: "Release tag, exactly as it will be created"
        required: true
        type: string
      dry-run:
        description: "Create the release as a draft and never publish it"
        required: false
        type: boolean
        default: false
jobs:
  publish:
    runs-on: ubuntu-latest
    steps:
      - run: echo publish
YAML
}

assert_problems() { # <dir> <count> <description>
  assert_eq "$(guard_dir "$1" | head -n 1)" "$2" "$3"
}

# --------------------------------------------------------------------------- #
# ac-1: a bare expression into a boolean input is the defect
# --------------------------------------------------------------------------- #

bare=$tmp/bare
write_publisher "$bare"
write_workflow "$bare" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
  publish:
    uses: ./.github/workflows/release-publish.yml
    with:
      dry-run: ${{ inputs.dry-run }}
YAML
assert_problems "$bare" "1" "ac-1 a bare expression into a boolean input is a problem"
assert_contains "$(guard_dir "$bare")" "watch.yml:" \
  "ac-1 the problem names the caller file"
assert_contains "$(guard_dir "$bare")" "dry-run" \
  "ac-1 the problem names the input"
assert_contains "$(guard_dir "$bare")" "boolean" \
  "ac-1 the problem says what the input is declared as"
assert_contains "$(guard_dir "$bare")" "fallback" \
  "ac-1 the problem says what to do about it"

# `|| false` is a fallback, so the argument is a boolean on both triggers: a dispatch still
# passes its true/false through and a schedule run lands on false.
fallback=$tmp/fallback
write_publisher "$fallback"
write_workflow "$fallback" watch.yml <<'YAML'
name: Watch
on:
  workflow_dispatch:
    inputs:
      dry-run:
        description: "Rehearse: publish a draft release"
        type: boolean
        default: false
  schedule:
    - cron: "0 16 * * *"
jobs:
  publish:
    uses: ./.github/workflows/release-publish.yml
    with:
      dry-run: ${{ inputs.dry-run || false }}
YAML
assert_problems "$fallback" "0" \
  "ac-1 the same call is accepted once the argument has a fallback"

# --------------------------------------------------------------------------- #
# ac-1: the same rule for a number, declared in the flow style
# --------------------------------------------------------------------------- #

write_stage() { # <dir>
  write_workflow "$1" stage.yml <<'YAML'
name: Stage
on:
  workflow_call:
    inputs:
      retries: {description: "Retry budget, counted per stage", required: false, type: number, default: 3}
jobs:
  stage:
    runs-on: ubuntu-latest
    steps:
      - run: echo stage
YAML
}

number=$tmp/number
write_stage "$number"
write_workflow "$number" caller.yml <<'YAML'
name: Caller
on:
  push:
    branches: [main]
jobs:
  stage:
    uses: ./.github/workflows/stage.yml
    with:
      retries: ${{ inputs.retries }}
YAML
assert_problems "$number" "1" "ac-1 a bare expression into a number input is a problem"
assert_contains "$(guard_dir "$number")" "number" \
  "ac-1 the problem says the input is a number"

number_ok=$tmp/number-ok
write_stage "$number_ok"
write_workflow "$number_ok" caller.yml <<'YAML'
name: Caller
on:
  push:
    branches: [main]
jobs:
  fallback:
    uses: ./.github/workflows/stage.yml
    with:
      retries: ${{ inputs.retries || 3 }}
  literal:
    uses: ./.github/workflows/stage.yml
    with: {retries: 3}
YAML
assert_problems "$number_ok" "0" \
  "ac-1 a numeric fallback and a numeric literal are both accepted"

# --------------------------------------------------------------------------- #
# ac-1: undeclared names, empty values and literals of the wrong type
# --------------------------------------------------------------------------- #

undeclared=$tmp/undeclared
write_publisher "$undeclared"
write_workflow "$undeclared" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
  publish:
    uses: ./.github/workflows/release-publish.yml
    with:
      dry-runn: ${{ inputs.dry-run }}
YAML
assert_problems "$undeclared" "1" \
  "ac-1 an input the called workflow does not declare is a startup failure of its own"
assert_contains "$(guard_dir "$undeclared")" "dry-runn" \
  "ac-1 the problem names the misspelled input"

empty=$tmp/empty
write_publisher "$empty"
write_workflow "$empty" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
  publish:
    uses: ./.github/workflows/release-publish.yml
    with:
      dry-run:
YAML
assert_problems "$empty" "1" "ac-1 an empty value for a typed input is a problem"

mismatch=$tmp/mismatch
write_publisher "$mismatch"
write_workflow "$mismatch" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
  quoted:
    uses: ./.github/workflows/release-publish.yml
    with:
      dry-run: "yes"
  bare:
    uses: ./.github/workflows/release-publish.yml
    with:
      dry-run: yes
YAML
assert_problems "$mismatch" "2" \
  "ac-1 a literal that is not true or false is a problem, quoted or not"
assert_contains "$(guard_dir "$mismatch")" "yes" \
  "ac-1 the problem quotes the literal that does not fit"

quoted=$tmp/quoted
write_publisher "$quoted"
write_workflow "$quoted" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
  publish:
    uses: ./.github/workflows/release-publish.yml
    with:
      dry-run: "false"
YAML
assert_problems "$quoted" "0" "ac-1 a quoted false is still the boolean it spells"

# A string input takes anything, including a bare context: the guard judges typed inputs
# only, and a check that fired on every `needs:` would be a check nobody keeps.
strings=$tmp/strings
write_publisher "$strings"
write_workflow "$strings" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
  publish:
    uses: ./.github/workflows/release-publish.yml
    with:
      tag: ${{ needs.detect.outputs.version }}
      dry-run: true
YAML
assert_problems "$strings" "0" \
  "ac-1 a string input takes a bare expression and a boolean input takes true"

# --------------------------------------------------------------------------- #
# ac-1: what the guard cannot parse is reported, never skipped
# --------------------------------------------------------------------------- #

unreadable=$tmp/unreadable
write_publisher "$unreadable"
write_workflow "$unreadable" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
  publish:
    uses: ./.github/workflows/release-publish.yml
    with:
      dry-run:
        rehearsed: true
YAML
assert_problems "$unreadable" "1" \
  "ac-1 a with: entry the guard cannot read is reported instead of skipped"
assert_contains "$(guard_dir "$unreadable")" "not parsed" \
  "ac-1 the report says the entry was not parsed"

indented=$tmp/indented
write_publisher "$indented"
write_workflow "$indented" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
    publish:
        uses: ./.github/workflows/release-publish.yml
        with:
            dry-run: ${{ inputs.dry-run }}
YAML
assert_contains "$(guard_dir "$indented")" "not parsed" \
  "ac-1 a call the parser cannot follow is reported, because a silent skip is an unchecked call"

# `&&` is not a boolean: GitHub returns one of the operands, so `inputs.x && true` is the
# empty string when `inputs.x` is, and the call is refused like a bare expression. Only a
# trailing boolean fallback pins the result, and a comparison pins it wherever it appears.
ands=$tmp/ands
write_publisher "$ands"
write_workflow "$ands" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
  publish:
    uses: ./.github/workflows/release-publish.yml
    with:
      dry-run: ${{ inputs.dry-run && true }}
YAML
assert_problems "$ands" "1" "ac-1 an && chain is not a boolean and is reported"

ands_fallback=$tmp/ands-fallback
write_publisher "$ands_fallback"
write_workflow "$ands_fallback" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
  publish:
    uses: ./.github/workflows/release-publish.yml
    with:
      dry-run: ${{ inputs.a && inputs.b || false }}
YAML
assert_problems "$ands_fallback" "0" "ac-1 an && chain with a boolean fallback is accepted"

compared=$tmp/compared
write_publisher "$compared"
write_workflow "$compared" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
  publish:
    uses: ./.github/workflows/release-publish.yml
    with:
      dry-run: ${{ (inputs.dry-run || 'false') == 'true' }}
YAML
assert_problems "$compared" "0" \
  "ac-1 a comparison pins the boolean even when a || precedes it"

# A call this check cannot resolve - GitHub does not run a reusable workflow from a
# subdirectory - is reported: an unchecked call is the failure mode this guard exists for.
nested=$tmp/nested
write_workflow "$nested" release-publish.yml <<'YAML'
name: Publish
on:
  workflow_call:
    inputs:
      dry-run: {required: false, type: boolean}
jobs:
  publish:
    runs-on: ubuntu-latest
    steps:
      - run: echo publish
YAML
write_workflow "$nested" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
  publish:
    uses: ./.github/workflows/ci/release-publish.yml
    with:
      dry-run: ${{ inputs.dry-run }}
YAML
assert_problems "$nested" "1" "ac-1 a call the guard cannot resolve is reported"
assert_contains "$(guard_dir "$nested")" "cannot read" \
  "ac-1 the report says the arguments went unexamined"

# --------------------------------------------------------------------------- #
# ac-2: the real tree passes, and the check is wired into the suite
# --------------------------------------------------------------------------- #
# A declaration block written in the flow style is a shape this check has no model for, and
# the file that carries one has to be named: an unread declaration is an unchecked call.
inline=$tmp/inline
write_workflow "$inline" release-publish.yml <<'YAML'
name: Publish
on: {workflow_call: {inputs: {dry-run: {required: false, type: boolean}}}}
jobs:
  publish:
    runs-on: ubuntu-latest
    steps:
      - run: echo publish
YAML
write_workflow "$inline" watch.yml <<'YAML'
name: Watch
on:
  schedule:
    - cron: "0 16 * * *"
jobs:
  publish:
    uses: ./.github/workflows/release-publish.yml
    with:
      dry-run: ${{ inputs.dry-run }}
YAML
assert_problems "$inline" "1" \
  "ac-1 an input declaration the guard cannot read is reported instead of skipped"
assert_contains "$(guard_dir "$inline")" "cannot read" \
  "ac-1 the report says what it could not read"


assert_command_ok "ac-2 every workflow in the repository passes the input-type guard" \
  python3 scripts/check_design.py reusable-input-types
assert_contains "$(python3 scripts/check_design.py no-such-check 2>&1 || true)" \
  "reusable-permissions, reusable-input-types" \
  "ac-2 the check is registered next to the permission guard"
assert_contains "$(python3 scripts/check_design.py all 2>&1 || true)" "reusable-input-types" \
  "ac-2 the guard runs as part of the aggregate"
assert_contains "$(python3 scripts/check_design.py all 2>&1 || true)" \
  $'[ok] reusable-permissions\n[ok] reusable-input-types' \
  "ac-2 the aggregate reports both guards, one after the other"

finish
