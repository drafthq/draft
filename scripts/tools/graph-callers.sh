#!/usr/bin/env bash
# graph-callers.sh — enumerate callers of a function, from the knowledge graph.
#
# Replaces `graph --query --symbol <name> --mode callers`. Backed by the
# codebase-memory-mcp engine. All Cypher lives in _graph_queries.sh (single
# source of query truth); this entrypoint only parses args and shapes JSON.
#
# Usage:
#   scripts/tools/graph-callers.sh --repo DIR --symbol NAME
#                                  [--transitive[=N]] [--prod-only] [--qualified]
#
# Output: JSON {symbol, callers:[{name,file,qualified[,hop]}], text_only, status,
#   source}.
#   `file` is always a path (empty when the engine does not carry one — the
#   trace_path expander behind --transitive returns no file_path); the symbol's
#   qualified name is in `qualified`, never smuggled into `file`.
#   source = "memory-graph" | "unavailable"
#   status = "ok" | "no-edges" | "no-match" | "ambiguous" | "unavailable"
#            (fail-loud: distinguishes node-not-found from no-caller-found from
#             engine-unavailable). no-edges is not proof that nothing calls the
#             symbol: the engine misses edges. ambiguous (--transitive only)
#             means several symbols share the name: pass one of the qualified
#             names in `candidates` as --symbol.
#   text_only = {total, lines}: source lines naming the symbol in files with no
#            caller above (max 50; null if the search failed). Read them before
#            claiming a complete caller list. With --transitive it is filled in
#            only when no caller was found.
#
# Exit codes: 0 OK, 1 invocation error, 2 graph engine unavailable.
set -euo pipefail

# shellcheck source=_graph_queries.sh
source "$(dirname "${BASH_SOURCE[0]}")/_graph_queries.sh"

REPO="."
SYMBOL=""
TRANSITIVE=0
DEPTH=3
PROD_ONLY=0
QUALIFIED=0

usage() {
    cat <<'EOF'
graph-callers.sh — callers of a function from the knowledge graph.

Usage:
  scripts/tools/graph-callers.sh --repo DIR --symbol NAME [options]

Flags:
  --repo DIR      Repository root (default: cwd).
  --symbol NAME   Function name to find callers of (required).
  --transitive[=N] Transitive (upstream) callers via the trace_path expander,
                  depth N (default 3). Adds a `hop` field per caller.
  --prod-only     Best-effort exclude test/mock callers (is_test=false AND not
                  under tests/). is_test is partial in the engine, so this is a
                  heuristic, not a guarantee. Ignored with --transitive.
  --qualified     Match SYMBOL against qualified_name instead of name (use to
                  disambiguate same-named nodes). Ignored with --transitive.
  --help          Show this help.

Output: JSON {symbol, callers, text_only, status, source}. text_only lists source
lines naming the symbol in files the graph did not link. Exit 2 when engine
unavailable.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo) REPO="${2:?--repo requires a value}"; shift 2;;
        --symbol) SYMBOL="${2:?--symbol requires a value}"; shift 2;;
        --transitive) TRANSITIVE=1; shift;;
        --transitive=*) TRANSITIVE=1; DEPTH="${1#*=}"; shift;;
        --prod-only) PROD_ONLY=1; shift;;
        --qualified) QUALIFIED=1; shift;;
        --help|-h) usage; exit 0;;
        *) echo "Unknown flag: $1" >&2; usage >&2; exit 1;;
    esac
done

[[ -d "$REPO" ]] || { echo "ERROR: --repo '$REPO' is not a directory" >&2; exit 1; }
[[ -n "$SYMBOL" ]] || { echo "ERROR: --symbol is required" >&2; usage >&2; exit 1; }
[[ "$DEPTH" =~ ^[0-9]+$ ]] || { echo "ERROR: --transitive depth must be a non-negative integer" >&2; exit 1; }

unavailable() {
    jq -n --arg s "$SYMBOL" '{symbol:$s, callers:[], status:"unavailable", source:"unavailable"}' 2>/dev/null \
        || echo '{"callers":[],"status":"unavailable","source":"unavailable"}'
    exit 2
}

graph_bootstrap "$REPO" || unavailable

SYM_ESC="$(gq_escape "$SYMBOL")"

if [[ "$TRANSITIVE" -eq 1 ]]; then
    # Transitive upstream callers via the trace_path depth-bounded expander.
    # direction:"both" is the reliable form; we read its .callers array.
    PAYLOAD="$(jq -n --arg p "$PROJECT" --arg f "$SYMBOL" --argjson d "$DEPTH" \
        '{project:$p, function_name:$f, depth:$d, direction:"both",
          include_tests:true, limit:5000, max_output_tokens:10000000}')"
    RES="$(memory_cli trace_path "$PAYLOAD" 2>/dev/null || true)"
    STATUS="$(jq -r 'if (.callers | type) == "array" then (if .callers == [] then "no-edges" else "ok" end)
        elif .status == "ambiguous" then "ambiguous" else "" end' <<< "$RES" 2>/dev/null || true)"
    if [[ -z "$STATUS" ]]; then
        gq_unknown_symbol "$PROJECT" "$SYM_ESC" || unavailable
        STATUS=no-match RES='{}'
    fi
    TEXT_ONLY=null
    [[ "$STATUS" == ok ]] || TEXT_ONLY="$(gq_text_only "$REPO_ABS" "$SYMBOL" '[]')"
    echo "$RES" | jq --arg s "$SYMBOL" --arg st "$STATUS" --argjson text "$TEXT_ONLY" '
        {symbol:$s,
         callers: [ (.callers // [])[] | {name:.name, file:(.file_path // ""), qualified:(.qualified_name // ""), hop:(.hop // 1)} ],
         text_only:$text, status:$st, source:"memory-graph"}
        + (if $st == "ambiguous"
           then {candidates: [.suggestions[] | {qualified_name, file: .file_path}]} else {} end)'
    exit 0
fi

# Direct (single-hop) callers. Pick the builder by mode.
EXISTS=gq_q_exists
if [[ "$QUALIFIED" -eq 1 ]]; then
    Q="$(gq_q_callers_qualified "$SYM_ESC")"; EXISTS=gq_q_exists_qualified
elif [[ "$PROD_ONLY" -eq 1 ]]; then
    Q="$(gq_q_callers_prod "$SYM_ESC")"
else
    Q="$(gq_q_callers "$SYM_ESC")"
fi

RES="$(gq_run "$PROJECT" "$Q" || true)"
[[ -n "$RES" ]] || unavailable

STATUS="$(gq_symbol_status "$PROJECT" "$SYM_ESC" "$RES" "$EXISTS")"
TEXT_ONLY="$(gq_text_only "$REPO_ABS" "$SYMBOL" "$(jq -c '[.rows[][1] // empty]' <<< "$RES")")"

echo "$RES" | jq --arg s "$SYMBOL" --arg st "$STATUS" --argjson text "$TEXT_ONLY" '
    {symbol:$s,
     callers: [ (.rows // [])[] | {name:.[0], file:(.[1] // ""), qualified:""} ],
     text_only:$text, status:$st, source:"memory-graph"}'
