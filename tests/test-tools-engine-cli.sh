#!/usr/bin/env bash
# Test suite for the engine-call helpers memory_cli and gq_run.
#
# The mock speaks the engine's CLI as of v0.13: text unless JSON is requested,
# columnar tables, results split into cursor pages, and a build conflict
# reported on stderr with a non-zero exit.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

source "$SCRIPT_DIR/test-helpers.sh"
# shellcheck source=../scripts/tools/_graph_queries.sh
source "$ROOT_DIR/scripts/tools/_graph_queries.sh"

echo "=== engine CLI helper tests ==="
echo ""

if ! command -v jq >/dev/null 2>&1; then
    echo "SKIP: jq not available"
    finish_test "engine cli"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
MEMORY_BIN="$WORK/codebase-memory-mcp"
cat > "$MEMORY_BIN" <<'MOCK'
#!/usr/bin/env bash
tool="$2"
if [[ "$tool" == list_projects ]]; then
    # Never reads stdin; options are flags.
    [[ " $* " == *" --format json "* ]] && echo '{"projects":[{"name":"p","root_path":"/r"}]}' || echo 'projects: 1'
    exit 0
fi
args="$(cat)"
if [[ "$tool" == conflicted ]]; then
    echo 'level=warn msg=daemon.noise' >&2
    echo 'CBM could not start because a conflicting CBM process is active' >&2
    exit 1
fi
[[ "$(jq -r .format <<< "$args")" == json ]] || { echo 'rows: 1  (cols: a)'; exit 0; }
case "$tool" in
  get_architecture)
    echo '{"total_nodes":2,"packages":{"cols":["name","nodes"],"rows":[["core",7]]},"hotspots":{"cols":["qn","fan_in"],"rows":[["p.lib.core",3]]},"routes":{"cols":["method","path","handler"],"rows":[]}}' ;;
  trace_path)
    echo '{"function":"f","callers":{"qn_rule":"…","cols":["name","hop"],"groups":[{"qn_prefix":"p.app","rows":[["main",2]]},{"qn_prefix":"","rows":[["top",1]]}]}}' ;;
  search_graph)
    echo '{"cols":["qn","label","file","lines","rank"],"rows":[["p.lib.core","Function","lib.py","5-9",-1.5]],"total":1}' ;;
  get_code_snippet) echo '{"name":"f","source":"x"}' ;;
  query_graph)
    case "$(jq -r '.query + "/" + (.cursor // "")' <<< "$args")" in
      paged/)   echo '{"columns":["a"],"rows":[["1"],["2"]],"has_more":true,"next_cursor":"c2"}' ;;
      paged/c2) echo '{"columns":["a"],"rows":[["3"]],"has_more":true,"next_cursor":"c3"}' ;;
      paged/c3) echo '{"columns":["a"],"rows":[["4"]],"has_more":false}' ;;
      stuck/)   echo '{"columns":["a"],"rows":[["1"]],"has_more":true}' ;;
      broken/)  echo '{"columns":["a"],"rows":[["1"]],"has_more":true,"next_cursor":"gone"}' ;;
      *)        echo '{}' ;;
    esac ;;
esac
MOCK
chmod +x "$MEMORY_BIN"

is() { [[ "$1" == "$2" ]] && echo true || { echo "   got: $1" >&2; echo false; }; }

# --- memory_cli: JSON is requested, tables come back as arrays of objects ---
assert "list_projects is asked for JSON through flags" \
    "$(is "$(memory_cli list_projects '{}' | jq -r '.projects[0].name')" p)"
arch="$(memory_cli get_architecture '{"project":"p"}')"
assert "a table becomes an array of objects under the documented field names" \
    "$(is "$(jq -c .packages <<< "$arch")" '[{"name":"core","node_count":7}]')"
assert "a qn column yields name and qualified_name" \
    "$(is "$(jq -cS '.hotspots[0]' <<< "$arch")" '{"fan_in":3,"name":"core","qualified_name":"p.lib.core"}')"
assert "an empty table becomes an empty array" "$(is "$(jq -c .routes <<< "$arch")" '[]')"
assert "grouped tables are flattened with their qualified name" \
    "$(is "$(memory_cli trace_path '{}' | jq -c '[.callers[] | [.name, .qualified_name, .hop]]')" \
        '[["main","p.app.main",2],["top","top",1]]')"
assert "a top-level table lands in .results and keeps its metadata" \
    "$(is "$(memory_cli search_graph '{}' | jq -c '[.total, .results[0].name, .results[0].file, .results[0].start_line, .results[0].end_line]')" \
        '[1,"core","lib.py",5,9]')"
assert "output without tables is passed through unchanged" \
    "$(is "$(memory_cli get_code_snippet '{}' | jq -c .)" '{"name":"f","source":"x"}')"

# --- memory_cli: an engine failure says why ---
rc=0
err="$(memory_cli conflicted '{}' 2>&1 >/dev/null)" || rc=$?
assert "an engine failure is a non-zero exit" "$([[ $rc -ne 0 ]] && echo true || echo false)"
assert "the engine's error reaches stderr without its log lines" \
    "$(is "$err" 'CBM could not start because a conflicting CBM process is active')"

# --- gq_run: a partial page is never returned as the whole result ---
assert "every page is fetched and joined in order" \
    "$(is "$(gq_run p paged | jq -c '.rows')" '[["1"],["2"],["3"],["4"]]')"
for q in stuck broken; do
    rc=0; out="$(gq_run p "$q")" || rc=$?
    assert "$q paging fails loud instead of returning partial rows" \
        "$([[ $rc -eq 3 && -z "$out" ]] && echo true || echo false)"
done

finish_test "engine cli"
