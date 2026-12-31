#!/usr/bin/env bash
# Every gate must survive context compaction.
#
# After compaction Claude Code re-attaches only the first 5,000 tokens of a
# skill. Six skills had approval stops, commit rules, or verification steps past
# that point, so a long run lost them without a word. Each gate past the cut must
# now be named in a `## Gates` list near the top, by the heading of its section.
#
# This reads the skill text, so a new late gate fails here until it is listed.
#
# Usage: ./tests/test-skill-gates.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/test-helpers.sh"

# 5,000 tokens at 3 characters each. English prose runs nearer 4, so this errs
# toward calling a gate late.
CUT=15000
GATE_RE='STOP[.*]|CHECKPOINT|HALT|Iron Law|[Ww]ait for (developer|user)|[Oo]nly proceed|Gate|gate [(]|[(](REQUIRED|MANDATORY|mandatory)|[Oo]n (user )?approval|for approval|developer approval|ask first|user confirms|Self-Check'

# late_gates FILE — headings of the sections that hold a gate past CUT.
late_gates() {
    LC_ALL=C awk -v cut="$CUT" -v re="$GATE_RE" '
        /^[[:space:]]*```/ { fenced = !fenced }
        !fenced && /^##+ / { heading = $0; sub(/^#+ /, "", heading) }
        offset > cut && $0 ~ re && !seen[heading]++ { print heading }
        { offset += length($0) + 1 }
    ' "$1"
}

# gates_section FILE — the text of `## Gates`, and nothing past CUT.
gates_section() {
    head -c "$CUT" "$1" | awk '/^## / { on = ($0 == "## Gates") } on'
}

echo "=== skill gate placement tests ==="
CHECKED=0
for skill in "$ROOT_DIR"/skills/*/SKILL.md; do
    name="$(basename "$(dirname "$skill")")"
    late="$(late_gates "$skill")"
    [[ -n "$late" ]] || continue
    CHECKED=$((CHECKED + 1))
    section="$(gates_section "$skill")"
    missing=""
    while IFS= read -r heading; do
        grep -qF -- "$heading" <<< "$section" || missing+=" [$heading]"
    done <<< "$late"
    assert "$name: every late gate is listed in ## Gates$missing" \
        "$([[ -z "$missing" ]] && echo true || echo false)"
done

# Guards the scan itself: a pattern that matched nothing would pass every skill.
assert "the scan finds late gates in the long skills ($CHECKED)" \
    "$([[ "$CHECKED" -ge 6 ]] && echo true || echo false)"

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
exit "$FAIL"
