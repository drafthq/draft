#!/usr/bin/env bash
# graph-snippet.sh — verified source + caller/callee counts for a symbol.
#
# Wraps the engine's get_code_snippet (graph-tooling-v2 Phase 3). Replaces the
# grep-then-Read dance with the engine's own attributed source plus its
# pre-computed caller/callee counts and loop-depth risk signal.
#
# Usage:
#   scripts/tools/graph-snippet.sh --repo DIR --qualified NAME
#
# NAME is a fully qualified_name (e.g. pkg.module.Class.method). Use
# graph-search.sh or `graph-arch.sh | jq` to discover qualified names.
#
# Output: JSON {qualified_name, file, start_line, end_line, callers, callees,
#               transitive_loop_depth, complexity, code, status, source}.
#   status = "ok" | "no-match" | "unavailable"
#
# Exit codes: 0 OK, 1 invocation error, 2 graph engine unavailable.
set -euo pipefail

# shellcheck source=_graph_queries.sh
source "$(dirname "${BASH_SOURCE[0]}")/_graph_queries.sh"

REPO="."
QNAME=""

usage() {
    cat <<'EOF'
graph-snippet.sh — verified source + caller/callee counts for a symbol.

Usage:
  scripts/tools/graph-snippet.sh --repo DIR --qualified NAME

Flags:
  --repo DIR       Repository root (default: cwd).
  --qualified NAME Fully qualified symbol name (required).
  --help           Show this help.

Output: JSON {qualified_name, file, start_line, end_line, callers, callees,
transitive_loop_depth, complexity, code, status, source}. Exit 2 when engine
unavailable.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo) REPO="${2:?--repo requires a value}"; shift 2;;
        --qualified|--symbol) QNAME="${2:?--qualified|--symbol requires a value}"; shift 2;;
        --help|-h) usage; exit 0;;
        *) echo "Unknown flag: $1" >&2; usage >&2; exit 1;;
    esac
done

[[ -d "$REPO" ]] || { echo "ERROR: --repo '$REPO' is not a directory" >&2; exit 1; }
[[ -n "$QNAME" ]] || { echo "ERROR: --qualified is required" >&2; usage >&2; exit 1; }

unavailable() {
    jq -n --arg q "$QNAME" '{qualified_name:$q, status:"unavailable", source:"unavailable"}' 2>/dev/null \
        || echo '{"status":"unavailable","source":"unavailable"}'
    exit 2
}

graph_bootstrap "$REPO" || unavailable

ARGS="$(jq -n --arg p "$PROJECT" --arg q "$QNAME" '{project:$p, qualified_name:$q, source_mode:"full"}')"
RES="$(memory_cli get_code_snippet "$ARGS" 2>/dev/null || true)"
if [[ -z "$RES" ]]; then
    gq_unknown_symbol "$PROJECT" "$(gq_escape "$QNAME")" || unavailable
    RES='{}'
fi
echo "$RES" | jq -e . >/dev/null 2>&1 || unavailable

# The engine stopped returning metrics with the source in v0.13; they are still on
# the node. A failed lookup leaves them null rather than failing the snippet.
FOUND="$(jq -r 'if has("complexity") then "" else .qualified_name // "" end' <<< "$RES")"
if [[ -n "$FOUND" ]] && METRICS="$(gq_run "$PROJECT" "$(gq_q_metrics "$(gq_escape "$FOUND")")")"; then
    RES="$(jq --argjson m "$METRICS" '($m.rows[0] // []) as $r
        | . + {complexity: ($r[0] | tonumber? // null),
               transitive_loop_depth: ($r[1] | tonumber? // null)}' <<< "$RES")"
fi

# The engine field `source` carries the code text; rename to `code` to avoid
# colliding with our provenance `source`. no-match when the engine returns an
# object without a qualified_name/source for the requested symbol; ambiguous, with
# the candidates to choose from, when several symbols share the name.
echo "$RES" | jq --arg q "$QNAME" '
    (.qualified_name // .name // null) as $found
    | {qualified_name: ($found // $q),
       file: (.file_path // ""),
       start_line: (.start_line // null),
       end_line: (.end_line // null),
       callers: (.callers // null),
       callees: (.callees // null),
       transitive_loop_depth: (.transitive_loop_depth // null),
       complexity: (.complexity // null),
       code: (.source // ""),
       status: (if ($found != null or (.source // "") != "") then "ok"
                elif .status == "ambiguous" then "ambiguous" else "no-match" end),
       source: "memory-graph"}
      + (if .status == "ambiguous"
         then {candidates: [.suggestions[] | {qualified_name, file: .file_path}]} else {} end)'
