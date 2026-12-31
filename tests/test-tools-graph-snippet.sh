#!/usr/bin/env bash
# Test suite for scripts/tools/graph-snippet.sh (get_code_snippet wrapper)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
TOOL="$ROOT_DIR/scripts/tools/graph-snippet.sh"

source "$SCRIPT_DIR/test-helpers.sh"

echo "=== graph-snippet.sh tests ==="
echo ""

FIXTURE="$(mktemp -d)"
trap 'rm -rf "$FIXTURE"' EXIT

# --- Invocation error: missing --qualified ---
set +e
"$TOOL" --repo "$FIXTURE" >/dev/null 2>&1; rc=$?
set -e
assert "Missing --qualified → exit 1" "$([[ "$rc" == "1" ]] && echo true || echo false)"

# --- Fallback: engine disabled ---
set +e
out="$(DRAFT_MEMORY_DISABLE=1 "$TOOL" --repo "$FIXTURE" --qualified pkg.foo)"
rc=$?
set -e
assert "Exit 2 when engine unavailable" "$([[ "$rc" == "2" ]] && echo true || echo false)"
if command -v jq >/dev/null 2>&1; then
    assert "Fallback emits source:unavailable" \
        "$(echo "$out" | jq -e '.source == "unavailable" and .status == "unavailable"' >/dev/null 2>&1 && echo true || echo false)"

    # --- Happy path via mock engine ---
    MOCK="$(make_mock_memory_engine "$FIXTURE/mockbin")"
    out2="$(DRAFT_MEMORY_BIN="$MOCK" "$TOOL" --repo "$FIXTURE" --qualified mock.foo)"
    assert "Mock yields status ok with code + counts" \
        "$(echo "$out2" | jq -e '.status == "ok" and (.code | length >= 1) and .callers == 2 and .source == "memory-graph"' >/dev/null 2>&1 && echo true || echo false)"

    # --- v0.13 answers: metrics live on the node, and a shared name is ambiguous ---
    mkdir -p "$FIXTURE/v13bin"
    cat > "$FIXTURE/v13bin/codebase-memory-mcp" <<'MOCK'
#!/usr/bin/env bash
case "$2" in
  list_projects)    echo '{"projects":[]}' ;;
  index_repository) echo '{"project":"mock"}' ;;
  query_graph)
    case "$(jq -r .query)" in
      *"f.name = 'gone'"*) echo '{"rows":[]}' ;;
      *)                   echo '{"rows":[["",""]]}' ;;
    esac ;;
  get_code_snippet)
    case "$(jq -r .qualified_name)" in
      gone)  echo 'symbol not found' >&2; exit 1 ;;
      stuck) echo 'index is locked' >&2; exit 1 ;;
      Shape) echo '{"qualified_name":"m.Shape","file_path":"m.py","source":"class Shape: ..."}' ;;
      *)     echo '{"status":"ambiguous","suggestions":[{"qualified_name":"a.run","file_path":"a.py"},{"qualified_name":"b.run","file_path":"b.py"}]}' ;;
    esac ;;
esac
MOCK
    chmod +x "$FIXTURE/v13bin/codebase-memory-mcp"
    snippet() { DRAFT_MEMORY_BIN="$FIXTURE/v13bin/codebase-memory-mcp" "$TOOL" --repo "$FIXTURE" --qualified "$1"; }
    assert "a symbol without metrics (a class) still returns its code" \
        "$(snippet Shape | jq -e '.status == "ok" and .code == "class Shape: ..." and .complexity == null' >/dev/null 2>&1 && echo true || echo false)"
    assert "an unknown symbol is no-match" \
        "$(snippet gone 2>/dev/null | jq -e '.status == "no-match" and .source == "memory-graph"' >/dev/null 2>&1 && echo true || echo false)"
    assert "an engine error on a known symbol is still unavailable" \
        "$({ snippet stuck 2>/dev/null || true; } | jq -e '.status == "unavailable"' >/dev/null 2>&1 && echo true || echo false)"
    assert "an ambiguous name is reported with its candidates, not as no-match" \
        "$(snippet run | jq -e '.status == "ambiguous" and .candidates == [{qualified_name:"a.run",file:"a.py"},{qualified_name:"b.run",file:"b.py"}]' >/dev/null 2>&1 && echo true || echo false)"
fi

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
exit "$FAIL"
