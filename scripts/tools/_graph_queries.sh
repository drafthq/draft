#!/usr/bin/env bash
# _graph_queries.sh — canonical Cypher builders + fail-loud runner for the
# codebase-memory-mcp engine. Sourced by the graph-*.sh wrappers; never executed.
#
# Single source of query truth (graph-tooling-v2 Guardrail 2): no Cypher literal
# should live in a wrapper entrypoint. A label or dialect fix is a one-line edit
# here, not a hunt across N scripts (the Phase 0 :Function bug was duplicated
# across two files precisely because the Cypher was inlined).
#
# Dialect notes (engine v0.13.0, verified live against this engine):
#   SAFE   : `=`, `<>`/`!=`, `<`, `>`, `<=`, `>=` against a literal; `STARTS WITH`,
#            `NOT x STARTS WITH`, `AND`, `OR`; explicit and variable-length
#            patterns (`[:R*1..3]`, fixed depth `[:R*2..2]`); relationship-type
#            alternation `[:A|B]`; `coalesce()`; `DISTINCT`; `count(x)`,
#            `count(DISTINCT x)`; `WITH`-grouping aggregation.
#            Newer than v0.9: `NOT EXISTS { pattern }`, and comparing two properties
#            (`=` always, `<`/`>` when numeric).
#   UNSAFE : ordering two string properties (`a.name < b.name` runs and silently
#            returns no rows), `NOT EXISTS(...)`, `NOT (pattern)`, path variables
#            (`p=(...)`, `length(p)`), and multi-pattern joins (`MATCH (a)…, (b)…`).
#   GOTCHA : up to v0.9 LIMIT applied before DISTINCT, so `RETURN DISTINCT … LIMIT n`
#            could return fewer than n rows while more existed — judge truncation on
#            raw rows. Every builder below stays inside the SAFE set, so it also runs
#            on a v0.9 engine that a user has not refreshed yet.
#
# Label-agnostic on name matches: code units are :Method ⪢ :Function in OO repos;
# pinning :Function silently returns [] (the graph-tooling-v2 Phase 0 bug). CALLS
# edges only connect callables, so dropping the label stays precise.

# shellcheck shell=bash

# Pull in memory_cli / find_memory_bin / MEMORY_BIN if a wrapper sourced only us.
_GQ_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ "$(type -t memory_cli 2>/dev/null)" != function ]]; then
    # shellcheck source=_lib.sh
    source "$_GQ_DIR/_lib.sh"
fi

# Escape for embedding inside a Cypher single-quoted string literal.
# Backslashes must be doubled BEFORE quotes are escaped, otherwise an input
# ending in `\` yields `\'` — an escaped quote that never closes the literal.
gq_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    printf '%s' "${s//\'/\\\'}"
}

# ── Cypher builders. Each echoes one query string. $1 = pre-escaped symbol. ──

gq_q_exists()            { printf "MATCH (f {name:'%s'}) RETURN f.name AS name LIMIT 1" "$1"; }
gq_q_exists_qualified()  { printf "MATCH (f {qualified_name:'%s'}) RETURN f.name AS name LIMIT 1" "$1"; }
gq_q_exists_any()        { printf "MATCH (f) WHERE f.name = '%s' OR f.qualified_name = '%s' RETURN f.name AS name LIMIT 1" "$1" "$1"; }
gq_q_callers()           { printf "MATCH (c)-[:CALLS]->(f {name:'%s'}) RETURN c.name AS caller, c.file_path AS file LIMIT 200" "$1"; }
gq_q_callers_prod()      { printf "MATCH (c)-[:CALLS]->(f {name:'%s'}) WHERE c.is_test=false AND NOT c.file_path STARTS WITH 'tests/' RETURN c.name AS caller, c.file_path AS file LIMIT 200" "$1"; }
gq_q_callers_qualified() { printf "MATCH (c)-[:CALLS]->(f {qualified_name:'%s'}) RETURN c.name AS caller, c.file_path AS file LIMIT 200" "$1"; }
# The `WHERE a.qualified_name < b.qualified_name` this used to carry was doing
# two jobs — drop self-loops, and emit each mutual pair once instead of twice —
# but the engine cannot order two string properties, so the query failed on every
# call and cycle-detect swallowed the error. Both jobs now happen
# in jq downstream; the limit is doubled because the raw rows come in pairs.
gq_q_cycles2()           { printf "MATCH (a)-[:CALLS]->(b)-[:CALLS]->(a) RETURN a.qualified_name AS a, b.qualified_name AS b LIMIT 200"; }
gq_q_cycles3()           { printf "MATCH (a)-[:CALLS]->(b)-[:CALLS]->(c)-[:CALLS]->(a) RETURN a.qualified_name AS a, b.qualified_name AS b, c.qualified_name AS c LIMIT 100"; }
gq_q_tests()             { printf "MATCH (t)-[:TESTS]->(f {name:'%s'}) RETURN t.qualified_name AS test, t.file_path AS file LIMIT 200" "$1"; }
gq_q_tested_all()        { printf "MATCH (t)-[:TESTS]->(f) RETURN f.qualified_name AS symbol LIMIT 2000"; }
gq_q_exported()          { printf "MATCH (f) WHERE f.is_exported=true RETURN f.qualified_name AS symbol, f.file_path AS file LIMIT 2000"; }
gq_q_imports()           { printf "MATCH (a)-[:IMPORTS]->(b) RETURN a.file_path AS src, b.file_path AS dst LIMIT 1000"; }
gq_q_co_change()         { printf "MATCH (a:File)-[r:FILE_CHANGES_WITH]->(b:File) RETURN a.name AS src, b.name AS dst, r.coupling_score AS score ORDER BY r.coupling_score DESC LIMIT 40"; }
gq_q_inherits()          { printf "MATCH (c)-[:INHERITS]->(p) RETURN c.qualified_name AS child, p.qualified_name AS parent LIMIT 500"; }
gq_q_inherits_sym()      { printf "MATCH (c)-[:INHERITS]->(p) WHERE c.name='%s' RETURN c.qualified_name AS child, p.qualified_name AS parent LIMIT 200" "$1"; }
gq_q_derived_sym()       { printf "MATCH (c)-[:INHERITS]->(p) WHERE p.name='%s' RETURN c.qualified_name AS child, p.qualified_name AS parent LIMIT 200" "$1"; }
gq_q_raises()            { printf "MATCH (f {name:'%s'})-[:RAISES|THROWS]->(e) RETURN e.name AS error, e.qualified_name AS qualified LIMIT 200" "$1"; }
gq_q_raisers()           { printf "MATCH (f)-[:RAISES|THROWS]->(e {name:'%s'}) RETURN f.qualified_name AS raiser, f.file_path AS file LIMIT 200" "$1"; }
gq_q_metrics()           { printf "MATCH (f {qualified_name:'%s'}) RETURN f.complexity AS c, f.transitive_loop_depth AS tld LIMIT 1" "$1"; }
# $1 = comma-separated list of pre-escaped, single-quoted qualified names.
gq_q_node_props()        { printf "MATCH (f) WHERE f.qualified_name IN [%s] RETURN f.qualified_name AS q, f.complexity AS c, f.cognitive AS cog, f.is_entry_point AS ep LIMIT 1000" "$1"; }
# Dependents at exactly $2 CALLS hops (one query per depth: path variables are
# unsupported, so the hop count comes from the fixed depth). Raw rows, no
# DISTINCT — LIMIT can apply before DISTINCT, so only a raw row count at the limit
# reveals truncation. The file form skips callers inside the target file itself.
GQ_DEP_LIMIT=5000
gq_q_dependents_file()   { printf "MATCH (a)-[:CALLS*%s..%s]->(b) WHERE b.file_path = '%s' AND a.file_path <> '%s' RETURN a.qualified_name AS q, a.name AS name, a.file_path AS file, a.is_test AS test LIMIT %s" "$2" "$2" "$1" "$1" "$GQ_DEP_LIMIT"; }
gq_q_dependents_symbol() { printf "MATCH (a)-[:CALLS*%s..%s]->(b {name:'%s'}) WHERE a.name <> '%s' RETURN a.qualified_name AS q, a.name AS name, a.file_path AS file, a.is_test AS test LIMIT %s" "$2" "$2" "$1" "$1" "$GQ_DEP_LIMIT"; }
gq_q_importers()         { printf "MATCH (a)-[:IMPORTS]->(b) WHERE b.file_path = '%s' AND a.file_path <> '%s' RETURN a.file_path AS file LIMIT %s" "$1" "$1" "$GQ_DEP_LIMIT"; }
gq_q_file_exists()       { printf "MATCH (f) WHERE f.file_path = '%s' RETURN f.file_path AS file LIMIT 1" "$1"; }
gq_q_risk()              { printf "MATCH (f) WHERE f.unguarded_recursion=true OR f.alloc_in_loop=true OR f.recursion_in_loop=true OR f.linear_scan_in_loop=true RETURN f.qualified_name AS symbol, f.file_path AS file, f.complexity AS complexity, f.unguarded_recursion AS unguarded_recursion, f.alloc_in_loop AS alloc_in_loop, f.recursion_in_loop AS recursion_in_loop, f.linear_scan_in_loop AS linear_scan_in_loop LIMIT 200"; }

# ── Runner + classifier ──

# _gq_page <payload> — one query_graph call; echoes the JSON only if it carries rows.
_gq_page() {
    local res
    res="$(memory_cli query_graph "$1" || true)"
    # Shapeless JSON (`{}`) is not an empty result — it is a failed query.
    # Callers must not treat it as a measured true-negative.
    jq -e 'has("rows") and (.rows | type == "array")' <<< "$res" >/dev/null 2>&1 || return 1
    printf '%s' "$res"
}

# gq_run <project> <cypher>
# Runs query_graph and echoes the validated raw engine JSON. Builds the JSON
# payload with jq so a quote/backslash in the query can never produce invalid
# JSON. The engine splits large results into pages (since v0.13): ask for the
# largest page, then follow the cursor, so callers always get the full row set.
# Requires MEMORY_BIN (set by find_memory_bin) and jq. Returns:
#   0  valid JSON emitted on stdout
#   3  engine unavailable / no binary / non-JSON output / a page that could not be
#      fetched  (FAIL-LOUD: the caller must NOT treat this as an empty
#      true-negative result)
gq_run() {
    local project="$1" query="$2" payload res cursor page
    [[ -n "${MEMORY_BIN:-}" ]] || return 3
    command -v jq >/dev/null 2>&1 || return 3
    payload="$(jq -n --arg p "$project" --arg q "$query" \
        '{project:$p, query:$q, max_rows:99998, max_output_tokens:10000000}')" || return 3
    res="$(_gq_page "$payload")" || return 3
    while cursor="$(jq -r 'if .has_more then .next_cursor // "missing" else "" end' <<< "$res")"; [[ -n "$cursor" ]]; do
        page="$(_gq_page "$(jq -c --arg c "$cursor" '. + {cursor:$c}' <<< "$payload")")" || return 3
        res="$(jq -c --slurpfile seen <(printf '%s' "$res") \
            '.rows = $seen[0].rows + .rows | .returned = (.rows | length)' <<< "$page")" || return 3
    done
    printf '%s' "$res"
}

# gq_rows_len <json> -> integer row count (0 on parse failure).
gq_rows_len() {
    printf '%s' "$1" | jq -r '(.rows // []) | length' 2>/dev/null || printf '0'
}

# gq_symbol_status <project> <sym_esc> <result_json> [exists-builder]
#   -> ok | no-edges | no-match | probe-failed
# Fail-loud disambiguation (Guardrail 4): an empty result is "no-edges" when the
# node exists, else "no-match". "no-edges" means the graph found none, not that
# none exist: the engine misses edges (see gq_text_only). An existence probe runs
# only when the primary result is empty (hot path stays one query). If the probe
# itself errors, that is NOT a true negative — report "probe-failed" so callers
# never mistake an engine failure for absence.
gq_symbol_status() {
    local project="$1" sym="$2" result="$3" exists="${4:-gq_q_exists}"
    if [[ "$(gq_rows_len "$result")" -gt 0 ]]; then
        printf 'ok'; return
    fi
    local ex
    if ! ex="$(gq_run "$project" "$("$exists" "$sym")")"; then
        printf 'probe-failed'; return
    fi
    if [[ "$(gq_rows_len "$ex")" -gt 0 ]]; then
        printf 'no-edges'
    else
        printf 'no-match'
    fi
}

# gq_unknown_symbol <project> <sym_esc>
# True only when the graph answered and holds no symbol with that name or qualified
# name. Tools that take a symbol report an unknown one as a plain error, which is
# otherwise indistinguishable from an engine failure.
gq_unknown_symbol() {
    local res
    res="$(gq_run "$1" "$(gq_q_exists_any "$2")")" || return 1
    [[ "$(gq_rows_len "$res")" -eq 0 ]]
}

# gq_text_only <repo-abs> <symbol> <linked-files-json-array>
#   -> {total, lines:["path:line:text", ...]} | null when the search could not run
# Source lines naming the symbol in files the graph did not link to it. The engine
# misses real CALLS edges, so callers and impact report this next to their graph
# result. Markdown and reStructuredText are skipped; at most 50 lines are listed.
gq_text_only() {
    local repo="$1" name="${2##*[.:]}" linked="$3" ignored=--exclude-standard out rc=0
    name="${name:-$2}"
    # Read the working tree, not the git index: that covers submodules, untracked
    # files, and directories outside git. Ignored files are left out, unless the
    # whole directory is ignored by an enclosing repo and nothing would remain.
    git -C "$repo" check-ignore -q . 2>/dev/null && ignored=--no-exclude-standard
    out="$(set -o pipefail
        git -C "$repo" grep --no-index "$ignored" -nIwF -e "$name" -- . ':!*.md' ':!*.rst' 2>/dev/null \
        | jq -nRc --slurpfile linked <(printf '%s' "$linked") '
            INDEX($linked[0][]; .) as $seen
            | reduce (inputs | select($seen[split(":")[0]] == null)) as $line ({total: 0, lines: []};
                .total += 1 | if .total <= 50 then .lines += [$line[:160]] else . end)')" || rc=$?
    # git grep exits 1 when nothing matches, which is an answer, not a failure.
    if [[ $rc -le 1 ]]; then printf '%s' "$out"; else printf 'null'; fi
}
