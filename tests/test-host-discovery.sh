#!/usr/bin/env bash
# Do Codex and opencode actually see an installed Draft?
#
# Both hosts can print what they would load without a model call or a login, so
# this installs Draft into a throwaway HOME and asks them. A file check cannot
# catch what broke before: Codex silently cut AGENTS.md at 32 KiB, so `review`
# never reached the model.
#
# Hosts that are not installed are skipped. CI sets DRAFT_REQUIRE_HOSTS=1, which
# makes a missing host a failure.
#
# Usage: ./tests/test-host-discovery.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
CLI="$ROOT_DIR/cli/bin/draft.js"
source "$SCRIPT_DIR/test-helpers.sh"

echo "=== host discovery tests ==="

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT
EXPECTED="$(for d in "$ROOT_DIR"/skills/*/; do
    name="$(basename "$d")"
    [[ "$name" == draft ]] && echo draft || echo "draft-$name"
done | sort)"

# have HOST BINARY — true when the host can be tested; records a failure when CI needs it.
have() {
    command -v "$2" >/dev/null 2>&1 && return 0
    if [[ "${DRAFT_REQUIRE_HOSTS:-0}" == 1 ]]; then
        assert "$1 is installed (required in CI)" "false"
    else
        echo "  SKIP: $1 is not installed"
    fi
    return 1
}

# host_run HOST CMD... — install Draft for HOST in its own HOME, then run CMD there.
host_run() {
    local host="$1" home="$SANDBOX/$1/home" project="$SANDBOX/$1/project"
    shift
    mkdir -p "$home/.codex" "$project"
    git -C "$project" init -q
    ( cd "$project" && HOME="$home" node "$CLI" install "$host" --no-graph >/dev/null 2>&1 )
    ( cd "$project" && env -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_CACHE_HOME -u XDG_STATE_HOME \
        HOME="$home" CODEX_HOME="$home/.codex" "$@" 2>/dev/null )
}

echo ""
echo "## Codex"
if have Codex codex; then
    host_run codex codex debug prompt-input > "$SANDBOX/codex.json" || true
    SEEN="$(grep -oE 'skills/draft(-[a-z-]+)?/SKILL\.md' "$SANDBOX/codex.json" | sed 's#skills/##; s#/SKILL.md##' | sort -u || true)"
    assert "Codex lists every Draft skill" "$([[ "$SEEN" == "$EXPECTED" ]] && echo true || echo false)"
    LAST_LINE="$(grep -v '^$' "$ROOT_DIR/integrations/agents/AGENTS.md" | tail -1)"
    assert "Codex loads AGENTS.md to its last line" \
        "$(jq -r '.. | strings' "$SANDBOX/codex.json" | grep -qF -- "$LAST_LINE" && echo true || echo false)"
fi

echo ""
echo "## opencode"
if have opencode opencode; then
    host_run opencode opencode debug skill > "$SANDBOX/opencode.json" || true
    SEEN="$(jq -r '.[].name | select(. == "draft" or startswith("draft-"))' "$SANDBOX/opencode.json" 2>/dev/null | sort || true)"
    assert "opencode lists every Draft skill" "$([[ "$SEEN" == "$EXPECTED" ]] && echo true || echo false)"
fi

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
exit "$FAIL"
