#!/usr/bin/env bash
# graph-impact.sh — blast radius for a file or symbol, from the knowledge graph.
#
# Everything that depends on the target, up to --depth CALLS hops: callers of the
# symbol, or callers of anything defined in the file plus the files that import
# it. Callers inside the target file are not downstream and are skipped.
#
# Usage:
#   scripts/tools/graph-impact.sh --repo DIR (--file PATH | --symbol NAME) [--depth N]
#
# Output: JSON {target, kind, impacted:[{name,file,qualified,hop}], downstream_files,
#   affected_modules, max_depth, by_category:{code,test}, status, truncated, source,
#   text_only (--symbol only)}.
#   `impacted` lists each dependent once at its nearest hop, capped at 200; the
#   aggregates always cover the full set. `truncated` is true when the list was
#   capped or the engine row limit was hit. A module is a file's top-level path
#   segment ("." for root files), as in classify-files.sh.
#   status = ok | no-edges (target known, no dependent found) | no-match
#            (target unknown to the graph). no-edges is not proof that nothing
#            depends on it: the engine misses edges.
#   text_only = {total, lines}: source lines naming the symbol in files outside
#            downstream_files (max 50; null if the search failed). Read them
#            before calling a change safe.
#   source = "memory-graph" | "unavailable"
#
# Exit codes: 0 OK, 1 invocation error, 2 graph engine unavailable.
set -euo pipefail

# shellcheck source=_graph_queries.sh
source "$(dirname "${BASH_SOURCE[0]}")/_graph_queries.sh"

REPO="."
FILE=""
SYMBOL=""
DEPTH=3

usage() {
    cat <<'EOF'
graph-impact.sh — blast radius for a file or symbol.

Usage:
  scripts/tools/graph-impact.sh --repo DIR (--file PATH | --symbol NAME) [--depth N]

Flags:
  --repo DIR     Repository root (default: cwd).
  --file PATH    Dependents of a file (repo-relative, ./-prefixed, or absolute).
  --symbol NAME  Dependents (transitive callers) of a function.
  --depth N      Caller traversal depth (default: 3).
  --help         Show this help.

Output: JSON {target, kind, impacted, downstream_files, affected_modules,
max_depth, by_category, status, truncated, source}, plus text_only for --symbol:
source lines naming it in files the graph did not link. Exit 2 when engine
unavailable.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo) REPO="${2:?--repo requires a value}"; shift 2;;
        --file) FILE="${2:?--file requires a value}"; shift 2;;
        --symbol) SYMBOL="${2:?--symbol requires a value}"; shift 2;;
        --depth) DEPTH="${2:?--depth requires a value}"; shift 2;;
        --help|-h) usage; exit 0;;
        *) echo "Unknown flag: $1" >&2; usage >&2; exit 1;;
    esac
done

[[ -d "$REPO" ]] || { echo "ERROR: --repo '$REPO' is not a directory" >&2; exit 1; }
[[ -n "$FILE" || -n "$SYMBOL" ]] || { echo "ERROR: provide --file or --symbol" >&2; usage >&2; exit 1; }
[[ "$DEPTH" =~ ^[0-9]+$ ]] || { echo "ERROR: --depth must be a non-negative integer" >&2; exit 1; }

unavailable() {
    local t="$1" k="$2"
    jq -n --arg t "$t" --arg k "$k" '{target:$t, kind:$k, impacted:[], source:"unavailable"}' 2>/dev/null \
        || echo '{"impacted":[],"source":"unavailable"}'
    exit 2
}

if [[ -n "$SYMBOL" ]]; then TARGET="$SYMBOL"; KIND="symbol"; else TARGET="$FILE"; KIND="file"; fi

graph_bootstrap "$REPO" || unavailable "$TARGET" "$KIND"

if [[ -n "$SYMBOL" ]]; then
    T_ESC="$(gq_escape "$SYMBOL")"
    DEPENDENTS=gq_q_dependents_symbol; EXISTS=gq_q_exists
else
    # The graph keys files by repo-relative path.
    REL="${FILE#"$REPO_ABS"/}"; REL="${REL#./}"
    T_ESC="$(gq_escape "$REL")"
    DEPENDENTS=gq_q_dependents_file; EXISTS=gq_q_file_exists
fi

# One query per depth (0 = importers), up to four at a time: since engine v0.13
# every call costs most of a second before it does any work.
PAGES="$(mktemp -d)"
trap 'rm -rf "$PAGES"' EXIT
page() { gq_run "$PROJECT" "$2" > "$PAGES/$1" || : > "$PAGES/failed"; }
[[ -z "$FILE" ]] || page 0 "$(gq_q_importers "$T_ESC")" &
for ((k = 1; k <= DEPTH; k++)); do
    (( k % 4 )) || wait
    page "$k" "$("$DEPENDENTS" "$T_ESC" "$k")" &
done
wait
[[ ! -e "$PAGES/failed" ]] || unavailable "$TARGET" "$KIND"

# Accumulate {q,name,file,test,hop} JSONL in a file: the row sets of a hot target
# can exceed argv limits.
ROWS="$PAGES/rows"
: > "$ROWS"
TRUNC=false
for page in "$PAGES"/[0-9]*; do
    [[ -f "$page" ]] || continue
    k="$(basename "$page")"
    [[ "$(jq '.rows | length' "$page")" -lt "$GQ_DEP_LIMIT" ]] || TRUNC=true
    jq -c --argjson k "$k" '.rows[]
        | if $k == 0 then {q:"", name:.[0], file:.[0], test:false, hop:1}
          else {q:(.[0] // ""), name:(.[1] // ""), file:(.[2] // ""),
                test:((.[3] | tostring) == "true"), hop:$k} end' "$page" >> "$ROWS"
done

# No dependent found: tell a known target from one the graph has never seen.
STATUS=ok
if [[ ! -s "$ROWS" ]]; then
    EX="$(gq_run "$PROJECT" "$("$EXISTS" "$T_ESC")")" || unavailable "$TARGET" "$KIND"
    if [[ "$(gq_rows_len "$EX")" -gt 0 ]]; then STATUS=no-edges; else STATUS=no-match; fi
fi

RESULT="$(jq -s --arg t "$TARGET" --arg kind "$KIND" --arg status "$STATUS" --argjson trunc "$TRUNC" '
    (group_by([.q, .file]) | map(min_by(.hop))) as $u
    | ($u | map(.file) | map(select(. != "")) | unique) as $files
    | ($u | map(select(.test) | .file) | unique) as $tests
    | {target:$t, kind:$kind,
       impacted: ($u | sort_by(.hop, .file, .name) | .[:200]
                  | map({name, file, qualified:.q, hop})),
       downstream_files: $files,
       affected_modules: ($files | map(if test("/") then split("/")[0] else "." end) | unique),
       max_depth: ($u | map(.hop) | max // 0),
       by_category: {code: ($files - $tests | length), test: ($tests | length)},
       status: $status,
       truncated: ($trunc or ($u | length) > 200),
       source: "memory-graph"}' "$ROWS")"
if [[ -n "$SYMBOL" ]]; then
    TEXT_ONLY="$(gq_text_only "$REPO_ABS" "$SYMBOL" "$(jq -c .downstream_files <<< "$RESULT")")"
    RESULT="$(jq --argjson text "$TEXT_ONLY" '. + {text_only: $text}' <<< "$RESULT")"
fi
printf '%s\n' "$RESULT"
