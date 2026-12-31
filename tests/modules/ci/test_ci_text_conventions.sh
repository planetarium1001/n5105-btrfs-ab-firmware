#!/usr/bin/env bash
# Module: ci
# Guards docs/ci.md: the seven rules that decide what the pipeline says to a
# human - workflow, job and step labels, input descriptions, the stage summary, the report,
# the diagnostics block, the issue and pull request bodies the upstream watch renders, and
# the release title and notes.
#
# The rules exist because a text rewrite is the one change that looks harmless and is not:
# a label and the `id:` below it are one line apart, and the pipeline happily runs a step
# whose name no longer matches what it does. Six rules are asserted here; the seventh - the
# judgement call - is a review checklist in the document itself.
#
# Rule 7 is the seatbelt for the other six. It compares the surface against
# tests/fixtures/ci-structure-fingerprint.txt, a sorted list of the keys, action pins,
# identifiers and judge tokens that no prose change may touch. A batch that only rewrites
# words leaves the fingerprint byte-identical; a batch that moves a key prints exactly which
# one. Regenerating the baseline is a separate commit with a filled-in `# reason:` header,
# because a re-baseline mixed into a text batch hides the one thing the file is for.
#
#   CI_TEXT_FINGERPRINT_WRITE=1 \
#   CI_TEXT_FINGERPRINT_REASON='ci-s5 passes CI_BOOT_SOURCE_*, L2' \
#     bash tests/modules/ci/test_ci_text_conventions.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../../.." && pwd)
source "$root/tests/lib/assert.sh"

cd "$root" || exit 1

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

FINGERPRINT="tests/fixtures/ci-structure-fingerprint.txt"
# The one release title template, rendered with a version for the length and punctuation
# assertions below.
TITLE_TEMPLATE="N5105 AB Firmware {tag}"
UPSTREAM_TITLE_TEMPLATE="ImmortalWrt N5105 AB Firmware {tag}"

# Writing the baseline needs a reason. Refusing here rather than trusting the convention is
# what keeps a re-baseline reviewable: the header is the only record of why the structure
# moved, and an empty one is a baseline nobody can judge.
if [ "${CI_TEXT_FINGERPRINT_WRITE:-0}" = "1" ] && [ -z "${CI_TEXT_FINGERPRINT_REASON:-}" ]; then
  echo "CI_TEXT_FINGERPRINT_REASON is empty: state why the structure changed" >&2
  exit 2
fi

# text_scan <mode>: one python pass over the surface, one subcommand per rule, so a failure
# names the rule and prints `path:line: what` instead of a diff nobody can attribute.
text_scan() {
  python3 - "$root" "$1" <<'PY'
import re
import sys
from pathlib import Path

pathlib_root = Path.cwd()

root = Path(sys.argv[1])
mode = sys.argv[2]

WORKFLOWS = sorted((root / ".github" / "workflows").glob("*.yml"))
ACTIONS = sorted((root / ".github" / "actions").glob("*/action.yml"))
SCRIPTS = sorted((root / "scripts" / "ci").glob("*.sh"))
# Files whose `name:` is a label. The scripts print labels instead of declaring them, so
# they are covered by the fingerprint and by the rendered-body assertions, not by rule 2.
LABELS = WORKFLOWS + ACTIONS

STEP_RE = re.compile(r"^\s*- name: (.+)$")
JOB_RE = re.compile(r"^ {4}name: (.+)$")
WORKFLOW_NAME_RE = re.compile(r"^name: (.+)$")
ON_RE = re.compile(r"""^(?:on|"on"|'on'):[ ]*(.*)$""")
TRIGGER_RE = re.compile(r"^ {2}([A-Za-z_][\w-]*):")

# The pipeline's own verb vocabulary. A step either acts - first word from this list - or
# opens a phase with one of the markers below. Adding a verb here is a deliberate widening
# of the vocabulary; inventing a noun is what the rule is there to stop.
VERBS = {
    "Add", "Assert", "Assemble", "Boot", "Build", "Bump", "Check", "Collect", "Commit",
    "Create", "Cross-check", "Decide", "Derive", "Detect", "Download", "Export", "Fetch",
    "Guard", "Install", "Keep", "Lint", "Mount", "Open", "Preflight", "Prepare", "Print",
    "Publish",
    "Push", "Read", "Record", "Render", "Report", "Resolve", "Restore", "Run", "Select",
    "Squash", "Stop", "Tag", "Unmount", "Unpack", "Upload", "Verify", "Write",
}
MARKER_RE = re.compile(r"^(?:Boot [1-9]|Phase [1-9][a-z]?|Fixture|Preflight) - \S")
# Rule 2's capitalisation vocabulary. Every slot of a workflow or job label is Title Case: it
# opens and closes on a capitalised word, and the short articles, prepositions and conjunctions
# below may stay lowercase only inside the slot. A hyphen or a slash joins the parts of one
# word (`Same-Base`, `A/B`), ` - ` remains the one separator, and an all-lowercase slot - the
# grab-bag spelling - no longer matches anything.
SMALL_WORDS = r"a|an|the|and|of|for|to|in|on|by|or"
TITLE_WORD = r"[A-Z][A-Za-z0-9]*(?:[-/][A-Za-z0-9]+)*"
TITLE_PHRASE = rf"(?:{TITLE_WORD}|{TITLE_WORD}(?: (?:{TITLE_WORD}|(?:{SMALL_WORDS})))* {TITLE_WORD})"
ENTRY_PREFIX = "Firmware CI - "
STAGE_JOB_RE = re.compile(rf"^S[1-5] {TITLE_WORD} - {TITLE_PHRASE}$")
PHRASE_JOB_RE = re.compile(rf"^{TITLE_PHRASE}(?: - {TITLE_PHRASE})?$")
STAGE_WORKFLOW_RE = re.compile(rf"^{TITLE_PHRASE}$")

# Rule 5: the seven header rows. `release.sh` and both workflows render key-value blocks, so
# a header that spells `item | value` is the same table with a second name for `field`. The
# sixth is the change table of the automatic pull request: it is not a key-value block (one
# column is a file, the other what was written to it), and folding it into `field | value`
# would read like a key-value pair that it is not. The seventh is the automation audit log:
# one row per event, and the link is the reason the row exists at all, so it is neither a
# key-value block nor one of the stage tables.
HEADERS = {
    "| stage | verdict | key line | artifact and sha256 | next command |",
    "| stage | verdict | duration | artifact |",
    "| field | value |",
    "| job | result |",
    "| artifact | size | sha256 |",
    "| file | written this run |",
    "| time | event | detail | result | link |",
}
# How many header rows exist on the surface today. The number is the guard against a scan
# that silently stops reaching the tables - which is exactly how this assertion was empty
# once. Adding a table means raising it, deliberately.
HEADER_ROWS_EXPECTED = 12
PRINTF_RE = re.compile(r"printf '([^']*)'")
DIVIDER_CELLS = re.compile(r"^\|( *-{3,} *\|)+$")


def lines_of(path):
    return path.read_text(encoding="utf-8").splitlines()


def rel(path):
    return path.relative_to(root).as_posix()


def label_values():
    """Every `name:` value that a reader sees, raw: the whitespace rule needs the trailing
    spaces, so stripping here would make that rule unreachable."""
    for path in LABELS:
        for number, line in enumerate(lines_of(path), 1):
            match = WORKFLOW_NAME_RE.match(line) or JOB_RE.match(line) or STEP_RE.match(line)
            if match:
                yield path, number, match.group(1)


def triggers_of(path):
    """Top-level keys of the `on:` block; flow style (`on: [push]`) included."""
    lines = lines_of(path)
    for index, line in enumerate(lines):
        match = ON_RE.match(line)
        if not match:
            continue
        rest = match.group(1).strip()
        if rest:
            return {name for name in re.findall(r"[A-Za-z_]+", rest)}
        keys = set()
        for follow in lines[index + 1:]:
            if not follow.strip() or follow.lstrip().startswith("#"):
                continue
            if not follow.startswith(" "):
                break
            key = TRIGGER_RE.match(follow)
            if key:
                keys.add(key.group(1))
        return keys
    return set()


def non_ascii():
    problems = []
    for path in WORKFLOWS + ACTIONS + SCRIPTS:
        for number, line in enumerate(lines_of(path), 1):
            if line.lstrip().startswith("#"):
                continue
            if any(ord(ch) > 0x7F for ch in line):
                problems.append(f"{rel(path)}:{number}: {line.strip()[:160]}")
    return problems


def bad_labels():
    problems = []
    for path, number, raw in label_values():
        if raw.strip().startswith("${{"):
            # A composite forwarding its caller's name: the caller's label is the one that
            # has to obey the rule, and it is checked where it is written.
            continue
        if raw != raw.strip():
            problems.append(f"{rel(path)}:{number}: whitespace around {raw!r}")
        value = raw.strip()
        if value.endswith((".", "!", ";")):
            problems.append(f"{rel(path)}:{number}: punctuation at the end of {value!r}")
    return problems


def overlong():
    problems = []
    caps = {"workflow": 40, "job": 40, "step": 60}
    for path in WORKFLOWS + ACTIONS:
        for number, line in enumerate(lines_of(path), 1):
            kind = None
            value = ""
            if WORKFLOW_NAME_RE.match(line):
                kind, value = "workflow", WORKFLOW_NAME_RE.match(line).group(1)
            elif STEP_RE.match(line):
                kind, value = "step", STEP_RE.match(line).group(1)
            elif JOB_RE.match(line):
                kind, value = "job", JOB_RE.match(line).group(1)
            if not kind:
                continue
            cap = caps[kind]
            if len(value.strip()) > cap:
                problems.append(f"{rel(path)}:{number}: {kind} name is {len(value.strip())} characters, cap is {cap}: {value.strip()!r}")
    return problems


def workflow_shapes():
    problems = []
    for path in WORKFLOWS:
        name = lines_of(path)[0]
        match = WORKFLOW_NAME_RE.match(name)
        if not match:
            problems.append(f"{rel(path)}: no workflow name on the first line")
            continue
        value = match.group(1).strip()
        entry = triggers_of(path) != {"workflow_call"}
        if entry:
            if not value.startswith("Firmware CI - "):
                problems.append(f"{rel(path)}: an entry point is named 'Firmware CI - <role>', not {value!r}")
        elif value.startswith("Firmware CI - "):
            problems.append(f"{rel(path)}: a reusable workflow may not carry the entry point prefix: {value!r}")
        elif not (re.match(rf"^S[1-5] {TITLE_WORD}$", value) or STAGE_WORKFLOW_RE.match(value)):
            problems.append(f"{rel(path)}: a reusable workflow is named for its role: {value!r}")
    return problems


def step_shapes():
    problems = []
    for path in WORKFLOWS + ACTIONS:
        for number, line in enumerate(lines_of(path), 1):
            match = STEP_RE.match(line)
            if not match:
                continue
            value = match.group(1).strip()
            if MARKER_RE.match(value):
                continue
            if value.split()[0] not in VERBS:
                problems.append(f"{rel(path)}:{number}: a step starts with a verb or a phase marker: {value!r}")
            if re.search(r"\bS[1-5]\b", value):
                problems.append(f"{rel(path)}:{number}: a step carries no stage number, its job already does: {value!r}")
    return problems


def job_shapes():
    problems = []
    for path in WORKFLOWS:
        for number, line in enumerate(lines_of(path), 1):
            match = JOB_RE.match(line)
            if not match:
                continue
            value = match.group(1).strip()
            if STAGE_JOB_RE.match(value) or PHRASE_JOB_RE.match(value):
                continue
            problems.append(f"{rel(path)}:{number}: a job is a stage label or a verb phrase: {value!r}")
    return problems


def title_case():
    """Rule 2's capitalisation half: a workflow and a job label is Title Case.

    The entry-point prefix is a fixed string, so only the role behind it is measured. A step
    keeps sentence case - it opens with a capitalised verb and the rest stays lowercase - and
    is checked by its shape in rule 4, not here.
    """
    problems = []
    for path in WORKFLOWS:
        for number, line in enumerate(lines_of(path), 1):
            match = WORKFLOW_NAME_RE.match(line) or JOB_RE.match(line)
            if not match:
                continue
            value = match.group(1).strip()
            if value.startswith(ENTRY_PREFIX):
                value = value[len(ENTRY_PREFIX):]
            if not PHRASE_JOB_RE.match(value):
                problems.append(
                    f"{rel(path)}:{number}: a workflow or job label is Title Case: {value!r}"
                )
    return problems


def printed_rows(path):
    """Every line a script prints, in order, with its source line number.

    A table header and its divider may be in one literal (`| a | b |\\n| --- | --- |`) or
    in two calls on adjacent lines, so the two are compared as printed text, not as source.
    """
    rows = []
    for number, line in enumerate(lines_of(path), 1):
        for literal in PRINTF_RE.findall(line):
            for segment in literal.split("\\n"):
                # A literal ends with the escape, so the last segment is always empty. Keeping
                # it made the divider invisible to the neighbour check below, and the header
                # that is written as its own printf - which is how nearly every table in this
                # repository is written - was never compared with anything.
                if segment.strip():
                    rows.append((number, segment.strip()))
    return rows


def header_rows():
    """Every printed row that is followed by a divider is a header row, and must be one of
    the six allowed shapes. A row that carries a format specifier is a data row, not a
    header; every script in this repository writes the divider on its own line, so a data
    row followed by a divider would itself be a mistake worth reporting."""
    problems = []
    seen = []
    for path in WORKFLOWS + ACTIONS + SCRIPTS:
        rows = printed_rows(path)
        for index, (number, segment) in enumerate(rows[:-1]):
            if not (segment.startswith("|") and segment.endswith("|")):
                continue
            if "%" in segment:
                continue
            if not DIVIDER_CELLS.match(rows[index + 1][1]):
                continue
            seen.append(segment)
            if segment not in HEADERS:
                problems.append(f"{rel(path)}:{number}: {segment}")
    # The scan is only worth having if it reaches the tables: a list that came back empty
    # would pass the membership test above without comparing anything.
    if len(seen) != HEADER_ROWS_EXPECTED:
        problems.append(
            f"{len(seen)} header rows were found, expected {HEADER_ROWS_EXPECTED}: the scan is "
            "not reaching the tables (or a table was added without updating HEADER_ROWS_EXPECTED)"
        )
    return problems


def fingerprint():
    """Structure only: the keys a prose rewrite must not touch.

    Human-readable values are dropped (`name:`, a flow mapping's `description:`, trailing
    comments), so the output is identical before and after a text-only change.
    """
    struct_keys = {
        "on", "jobs", "steps", "runs", "uses", "needs", "with", "outputs", "inputs",
        "env", "id", "if", "runs-on", "timeout-minutes", "continue-on-error", "shell",
        "working-directory", "permissions", "secrets", "matrix", "include", "exclude",
        "concurrency", "group", "cancel-in-progress", "default", "required", "type",
        "strategy", "max-parallel", "fail-fast", "defaults",
    }
    name_parents = {"with", "matrix", "outputs", "env", "inputs"}
    value_parents = ("with", "env", "outputs", "inputs", "matrix")
    key_re = re.compile(r"^( *)(?:- +)?([A-Za-z_][A-Za-z0-9_.-]*):(.*)$")
    item_re = re.compile(r"^( *)- ")
    description_re = re.compile(r'description:\s*("(?:[^"\\]|\\.)*"|[^,}]*)')
    judge_re = re.compile(r"S[1-5]-RESULT=")
    var_re = re.compile(r"\b((?:CI|AB)_[A-Z0-9_]+)\b")
    flag_re = re.compile(r"(--[a-z][a-z0-9-]+)")
    function_re = re.compile(r"^([a-z][a-z0-9_]*)\(\)")

    def sanitize(value):
        value = description_re.sub("description:<text>", value)
        return re.sub(r"\s+#.*$", "", value).strip()

    out = []
    for path in WORKFLOWS + ACTIONS:
        stack: list[tuple[int, str]] = []
        counters: dict[tuple[int, str], int] = {}

        def pop_at_least(indent):
            while stack and stack[-1][0] >= indent:
                stack.pop()

        for line in lines_of(path):
            text = line.strip()
            if not text or text.startswith("#"):
                continue
            item = item_re.match(line)
            if item:
                indent = len(item.group(1))
                pop_at_least(indent)
                parent = ".".join(segment for _, segment in stack)
                index = counters.get((indent, parent), 0)
                counters[(indent, parent)] = index + 1
                stack.append((indent, f"[{index}]"))
            match = key_re.match(line)
            if not match:
                continue
            indent = len(match.group(1))
            key = match.group(2)
            if not item:
                pop_at_least(indent)
            segments = [segment for _, segment in stack]
            where = ".".join(segments + [key])
            if (
                key in struct_keys
                or (key == "name" and name_parents.intersection(segments))
                or (segments and segments[-1] in value_parents)
            ):
                out.append(f"yaml {rel(path)} {where} = {sanitize(match.group(3))}")
            stack.append((indent + 2 if item else indent, key))

    for path in SCRIPTS:
        text = path.read_text(encoding="utf-8")
        for name in sorted({match.group(1) for match in map(function_re.match, text.splitlines()) if match}):
            out.append(f"sh-fn {rel(path)} {name}")
        for name in sorted({match.group(1) for match in var_re.finditer(text)}):
            out.append(f"sh-var {rel(path)} {name}")
        for name in sorted({match.group(1) for match in flag_re.finditer(text)}):
            out.append(f"sh-flag {rel(path)} {name}")

    for path in WORKFLOWS + ACTIONS + SCRIPTS:
        text = path.read_text(encoding="utf-8")
        for name in sorted(set(judge_re.findall(text))):
            out.append(f"judge {rel(path)} {name}")

    return sorted(set(out))


def scope():
    """What the surface scan covers. Printed so the exemption for docs/ is asserted rather
    than assumed: the Chinese translations live outside this list, which is the only reason
    rule 1 can require ASCII everywhere it looks."""
    roots = [".github/workflows", ".github/actions", "scripts/ci"]
    covered = sorted(
        root_dir
        for root_dir in roots
        if any(str(path).startswith(str(pathlib_root / root_dir)) for path in WORKFLOWS + ACTIONS + SCRIPTS)
    )
    return [" ".join(covered)]


modes = {
    "non-ascii": non_ascii,
    "scope": scope,
    "labels": bad_labels,
    "title-case": title_case,
    "lengths": overlong,
    "workflow-shapes": workflow_shapes,
    "step-shapes": step_shapes,
    "job-shapes": job_shapes,
    "headers": header_rows,
}
if mode == "fingerprint":
    sys.stdout.write("\n".join(fingerprint()) + "\n")
else:
    sys.stdout.write("\n".join(modes[mode]()))
PY
}

# --------------------------------------------------------------------------- #
# Rule 1 - English on the CI surface
# --------------------------------------------------------------------------- #

assert_eq "$(text_scan non-ascii)" "" \
  "rule 1 every non-comment line of the CI surface is ASCII"

# The exemption is a scope, not a promise: the scan covers the three CI trees and nothing
# else, so the Chinese translations are outside it by construction. Both halves are asserted -
# what is scanned, and that the excluded tree really does hold non-ASCII (a rule whose
# exemption vanished would otherwise be a rule the repository cannot follow).
assert_eq "$(text_scan scope)" ".github/actions .github/workflows scripts/ci" \
  "rule 1 the scan covers the CI surface and only the CI surface"
zh_hits=$(LC_ALL=C grep -c '[^ -~]' docs/ci.zh-CN.md 2>/dev/null || true)
assert_eq "$([ "${zh_hits:-0}" -gt 0 ] && echo yes || echo no)" "yes" \
  "rule 1 the translation sits outside the scan, and it does carry non-ASCII"

# --------------------------------------------------------------------------- #
# Rule 2 - a label is not a sentence
# --------------------------------------------------------------------------- #

assert_eq "$(text_scan labels)" "" \
  "rule 2 no label ends in a period, an exclamation mark or whitespace"

# The two halves of the rule are two assertions: a label carries no sentence punctuation, and
# a workflow or job label is Title Case. A step label stays sentence case, which is why this
# check covers the two label kinds above the step and not the step itself.
assert_eq "$(text_scan title-case)" "" \
  "rule 2 a workflow and job label is Title Case; a sentence stays sentence case"

# --------------------------------------------------------------------------- #
# Rule 3 - length caps
# --------------------------------------------------------------------------- #

assert_eq "$(text_scan lengths)" "" \
  "rule 3 workflow 40, job 40, step 60 characters"

# --------------------------------------------------------------------------- #
# Rule 4 - one grammatical slot per level
# --------------------------------------------------------------------------- #

assert_eq "$(text_scan workflow-shapes)" "" \
  "rule 4 an entry point is 'Firmware CI - <role>', a reusable file names its stage or role"
assert_eq "$(text_scan job-shapes)" "" \
  "rule 4 a stage job is 'S<n> <Semantic> - <What It Proves>', any other job is a Title Case role"
assert_eq "$(text_scan step-shapes)" "" \
  "rule 4 a step is '<Verb phrase>' or '<Marker> - <claim>'"

# --------------------------------------------------------------------------- #
# Rule 5 - fixed summary tables
# --------------------------------------------------------------------------- #

assert_eq "$(text_scan headers)" "" \
  "rule 5 every one of the 12 table headers is one of the seven allowed rows"

assert_contains "$(cat scripts/ci/stage-summary.sh)" \
  "| stage | verdict | key line | artifact and sha256 | next command |" \
  "rule 5 the stage summary keeps its five columns"
assert_contains "$(cat scripts/ci/report.sh)" "| stage | verdict | duration | artifact |" \
  "rule 5 the report keeps its four columns"

# --------------------------------------------------------------------------- #
# Rule 6 - fixed title templates
# --------------------------------------------------------------------------- #

# Both bodies are rendered by the real code path, so the template is asserted where it is
# produced and not only where it is documented.
cp ".github/upstream-pin.conf" "$tmp/pin.conf"
# The tracked pin is read, not written down: a hard-coded copy goes stale on the commit that
# moves it - the one the watch merges with `GITHUB_TOKEN`, so no pull request run checks it.
tracked_pin="$(sed -n 's/^UPSTREAM_VERSION=//p' .github/upstream-pin.conf | tr -d '[:space:]')"
render_body() {
  local sub="$1" out="$2"
  shift 2
  env -u GITHUB_OUTPUT -u GITHUB_STEP_SUMMARY CI_OUTPUT_ENV="$tmp/render.env" \
    CI_TMP_ROOT="$tmp/ci" CI_UPSTREAM_PIN_FILE="$tmp/pin.conf" \
    CI_UPSTREAM_VERSION=25.13.0 CI_PREVIOUS_PIN=25.12.2 \
    CI_MATRIX_CANDIDATES="25.13.0 25.12.2 25.12.1 25.12.0" CI_MATRIX_GAPS=1 \
    CI_RUN_URL="https://github.com/example/repo/actions/runs/42" \
    CI_AUTO_FAILED_STAGE=s5 CI_AUTO_REASON="S5-RESULT=fail reason=qemu-timeout" \
    CI_LOG_ARTIFACT=evidence-s5 \
    bash scripts/ci/upstream-watch.sh "${sub}" --out "${out}" >/dev/null 2>&1
}

render_body pr-body "$tmp/pr.md"
assert_file_exists "$tmp/pr.md" "rule 6 the pull request body renders"
assert_eq "$(head -n 1 "$tmp/pr.md")" "# Upstream 25.13.0 (pin 25.12.2 -> 25.13.0)" \
  "rule 6 the pull request heading names the version and both sides of the pin"
assert_contains "$(cat "$tmp/pr.md")" "## Rollback" \
  "rule 6 the pull request gives the reader the one action that undoes it"

render_body issue-body "$tmp/issue.md"
assert_file_exists "$tmp/issue.md" "rule 6 the issue body renders"
# The title is the issue's deduplication key, so it is measured the way the job builds it: the
# assignment is taken out of the workflow and evaluated with the version the run knows.
issue_title_expr="$(grep -m1 -oE 'title="\[auto-release\][^"]*"' .github/workflows/upstream-watch.yml || true)"
assert_eq "$(VERSION=25.13.0 bash -c "${issue_title_expr}; printf '%s' \"\${title}\"" 2>/dev/null)" \
  "[auto-release] 25.13.0" \
  "rule 6 the issue title renders to '[auto-release] <version>', the deduplication key"
assert_eq "$(grep -c 'select(.title == ' .github/workflows/upstream-watch.yml || true)" "1" \
  "rule 6 the same string is what the deduplication looks up"
assert_contains "$(cat .github/workflows/upstream-watch.yml)" '--label auto-release' \
  "rule 6 the issue carries the label the run page filters on"
assert_eq "$(grep -c '^# ' "$tmp/issue.md" || true)" "0" \
  "rule 6 the issue body carries no heading: the title already says the version once"
assert_eq "$(head -n 1 "$tmp/issue.md")" \
  "The daily run detected upstream \`25.13.0\` (pin \`${tracked_pin}\`) and could not finish." \
  "rule 6 the issue body opens with what happened, in one sentence"
assert_contains "$(cat "$tmp/issue.md")" "Nothing was merged, tagged or published." \
  "rule 6 the issue body states the consequence, not the procedure"
assert_contains "$(cat "$tmp/issue.md")" "## Next" \
  "rule 6 the issue body ends with what to do next"
assert_contains "$(cat "$tmp/issue.md")" "| field | value |" \
  "rule 6 the issue facts are a key-value table"

# The title is measured by running the publisher's render step, not by restating its rules:
# a copy of the substitution here would stay green while the workflow drifted, which is
# exactly what "the assertion proves itself" means. The step is extracted from
# release-publish.yml and executed with the inputs the job hands it.
render_step_script() {
  python3 - "$root" <<'PY'
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1]) / ".github" / "workflows" / "release-publish.yml"
lines = path.read_text(encoding="utf-8").splitlines()
start = next(
    (index for index, line in enumerate(lines)
     if re.match(r"^      - name: Render the release title\s*$", line)),
    None,
)
if start is None:
    raise SystemExit("release-publish.yml has no render-title step")
block, in_run = [], False
for line in lines[start:]:
    if block and re.match(r"^ {6}- ", line):
        break
    if not in_run:
        if re.match(r"^ {8}run: \|\s*$", line):
            in_run = True
        continue
    block.append(line[10:] if line.startswith(" " * 10) else line.strip())
print("\n".join(block))
PY
}

render_step_script >"$tmp/render-title.sh"
assert_eq "$(grep -c 'TAG_POLICY' "$tmp/render-title.sh" | awk '{print ($1 > 0) ? "yes" : "no"}')" \
  "yes" "rule 6 the extracted step is the one that reads the tag policy"

# render_release_title <tag-policy> <bare-version> [template]: the title the publisher would
# create, produced by the code that creates it.
render_release_title() {
  local policy="$1" version="$2" template="${3:-}" out="$tmp/title.out"
  : >"${out}"
  TITLE_TEMPLATE="${template}" TAG_POLICY="${policy}" BARE_VERSION="${version}" \
    GITHUB_OUTPUT="${out}" bash "$tmp/render-title.sh" >/dev/null 2>&1
  sed -n 's/^release_title=//p' "${out}" | tail -n 1
}

tagged_title="$(render_release_title v 0.0.8)"
upstream_title="$(render_release_title bare 25.13.0)"
assert_eq "${tagged_title}" "${TITLE_TEMPLATE//\{tag\}/0.0.8}" \
  "rule 6 the publisher renders the tagged line as 'N5105 AB Firmware <version>'"
assert_eq "${upstream_title}" "${UPSTREAM_TITLE_TEMPLATE//\{tag\}/25.13.0}" \
  "rule 6 the publisher renders the automatic line as 'ImmortalWrt N5105 AB Firmware <version>'"
assert_eq "$(render_release_title v 0.0.8 'Custom {tag}')" "Custom 0.0.8" \
  "rule 6 an explicit template still wins over the derived one"

# One template owner. The publisher already reads the tag policy for the preflight, so it
# derives the title from it; a call site that spells a template again is the same decision
# made twice, and the two drift.
title_step="$(sed -n '/- name: Render the release title/,/release_title=%s/p' \
  .github/workflows/release-publish.yml)"
assert_contains "${title_step}" 'TAG_POLICY' \
  "rule 6 the publisher derives the release title from the tag policy"
assert_contains "${title_step}" "${TITLE_TEMPLATE}" \
  "rule 6 the tagged line is titled 'N5105 AB Firmware <version>'"
assert_contains "${title_step}" "${UPSTREAM_TITLE_TEMPLATE}" \
  "rule 6 the automatic line is titled 'ImmortalWrt N5105 AB Firmware <version>'"
for caller in release.yml upstream-watch.yml; do
  assert_eq "$(grep -cE '^ +title: ' ".github/workflows/${caller}" || true)" "0" \
    "rule 6 ${caller} leaves the release title to the publisher"
done
# Exactly one file spells each template, so there is nothing to keep in step.
for template in "${TITLE_TEMPLATE}" "${UPSTREAM_TITLE_TEMPLATE}"; do
  assert_eq "$(grep -rlF "${template}" .github | wc -l | tr -d ' ')" "1" \
    "rule 6 the template '${template}' is spelled in exactly one file"
done
assert_eq "$(grep -c 'default: "{tag}"' .github/workflows/release-publish.yml || true)" "0" \
  "rule 6 the release title is never the bare tag"

assert_contains "$(cat .github/workflows/upstream-watch.yml)" \
  'chore(ci): pin upstream ${VERSION}' \
  "rule 6 the pull request and its commit share the pin-bump template"

# The stage verdict in the release notes is read from the run. A fixed sentence would print
# 'five stages passed' for a run that was asked to prove one.
assert_eq "$(grep -c 'S1 to S5 all passed' .github/workflows/release-publish.yml || true)" "0" \
  "rule 6 the release notes carry the conclusion, not a fixed claim"
assert_contains "$(cat .github/workflows/release-publish.yml)" "Verified by CI run" \
  "rule 6 the release notes still name the run that proved the release"

# A title is capped at 80 columns and ends without punctuation - measured on what the
# publisher rendered above, so a longer template or a stray period fails here even though the
# constants in this file are unchanged.
for rendered in "${tagged_title}" "${upstream_title}"; do
  assert_eq "$(printf '%s' "${rendered}" | LC_ALL=C awk '{ print (length($0) <= 80) ? "ok" : "over 80" }')" \
    "ok" "rule 3 the rendered release title stays inside 80 columns: '${rendered}'"
  case "${rendered}" in
    *.) tail=period ;;
    *'!' | *':') tail=punctuation ;;
    *) tail=clean ;;
  esac
  assert_eq "${tail}" "clean" "rule 2 '${rendered}' carries no trailing punctuation"
done

# --------------------------------------------------------------------------- #
# Rule 7 - structure is not text
# --------------------------------------------------------------------------- #

text_scan fingerprint >"$tmp/fingerprint.txt"

# The refusal above is asserted, not only written down: a writer that accepts an empty
# reason is the one hole in this rule.
refusal="$(CI_TEXT_FINGERPRINT_WRITE=1 CI_TEXT_FINGERPRINT_REASON= bash "${BASH_SOURCE[0]}" 2>&1)"
assert_contains "${refusal}" "CI_TEXT_FINGERPRINT_REASON is empty" \
  "rule 7 the writer refuses to re-baseline without a reason"

if [ "${CI_TEXT_FINGERPRINT_WRITE:-0}" = "1" ]; then
  {
    printf '# CI structure fingerprint - docs/ci.md, rule 7.\n'
    printf '# Structure only: keys, action pins, identifiers and judge tokens. A prose\n'
    printf '# change must leave every line below byte-identical.\n'
    printf '# Regenerate: CI_TEXT_FINGERPRINT_WRITE=1 CI_TEXT_FINGERPRINT_REASON=<why> \\\n'
    printf '#   bash tests/modules/ci/test_ci_text_conventions.sh\n'
    printf '# reason: %s\n' "${CI_TEXT_FINGERPRINT_REASON:-}"
    cat "$tmp/fingerprint.txt"
  } >"$FINGERPRINT"
  echo "wrote $FINGERPRINT ($(wc -l <"$FINGERPRINT" | tr -d ' ') lines)"
  exit 0
fi

assert_file_exists "$FINGERPRINT" "rule 7 the structure baseline exists"
assert_matches "$(sed -n 's/^# reason: //p' "$FINGERPRINT" | head -n 1)" ".+" \
  "rule 7 the baseline records why it was taken"
assert_contains "$(cat "$FINGERPRINT")" "S1-RESULT=" \
  "rule 7 the baseline carries the frozen judge tokens"

grep -v '^#' "$FINGERPRINT" | sed '/^$/d' >"$tmp/baseline.txt"
structural_diff=$(diff -u "$tmp/baseline.txt" "$tmp/fingerprint.txt" | sed -n '3,40p')
assert_eq "${structural_diff}" "" \
  "rule 7 the structure fingerprint is unchanged (- baseline, + current; first 40 lines)"

if [ -n "${structural_diff}" ]; then
  printf 'rule 7: a text batch must not move a key. If this change is intended, re-baseline\n' >&2
  printf 'rule 7: in its own commit with a reason, and keep the diff in the review.\n' >&2
fi

finish
