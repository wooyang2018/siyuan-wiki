---
name: wiki-status
description: >
  Show the current state of the SiYuan-backed wiki — what's been ingested,
  what's pending, and the delta between filesystem sources and the notebook.
  Use this skill when the user asks "what's the status", "how much is
  ingested", "what's left to process", "show me the delta", "what changed
  since last ingest", "wiki dashboard", or wants an overview of their
  knowledge base health and completeness. Also use before deciding whether
  to append or rebuild. Includes an insights mode triggered by "wiki
  insights", "what's central", "show me the hubs", "central pages", "what's
  connected", "wiki structure" — analyzes the shape of the wiki itself to
  surface top hubs, cross-cluster bridges, and orphan-adjacent pages.
---

# wiki-status — Audit & Delta

> **Link format (per `llm-wiki/SKILL.md` §15 + §13 calibration note 7):** all internal links between wiki pages — body text, `## Related` lists, `relationships:` mirrors, `redirects_to`, dashboards, anything — are emitted as SiYuan native block references `((<doc-id> "display text"))`. SiYuan does **not** parse `[[wikilink]]` markdown; only block references populate the `refs` table, the backlink index, and the global graph view. Resolve doc ids once via `SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000`. The legacy `[[...]]` notation that appears in some examples below is shorthand for the same target — when you actually emit text, write `((id "text"))`.

You are computing the current state of the wiki: what's been ingested, what's new since last ingest, and what the delta looks like. This helps the user decide whether to append (ingest the delta) or rebuild (archive and reprocess everything).

This skill is **read-only** — it never writes wiki content. The single exception is insights mode, which writes `/<notebook>/_insights` (a regenerable analysis document).

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md`. Walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup. This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`), `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths), `SIYUAN_SOURCES_DIR`, `CLAUDE_HISTORY_PATH`. Then run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`; halt on failure. Default mode is read-class (any of `r` / `rw` / `rwd` works); insights mode is also read-only.
2. **Read the manifest.** Call `siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest"`, regex out the JSON between ` ```json ` … ` ``` `, and parse. If the manifest document doesn't exist, this is a fresh notebook with nothing ingested — proceed and report everything as "new".

## The Manifest

The manifest lives at `/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest`. Body shape (JSON inside a fenced code block):

```json
{
  "_meta": {
    "version": 1,
    "notebook_id": "20260525215547-c907o4t",
    "notebook_name": "<SIYUAN_NOTEBOOK_NAME>",
    "last_ingest_at": "2026-04-06T10:30:00Z",
    "cached_doc_ids": {
      "log": "20240101...",
      "index": "20240101...",
      "hot": "20240101...",
      "manifest": "20240101..."
    }
  },
  "sources": {
    "<sources-dir-relative>/path/to/file.md": {
      "ingested_at": "2026-04-06T10:30:00Z",
      "size_bytes": 4523,
      "modified_at": "2026-04-05T08:00:00Z",
      "content_hash": "sha256:...",
      "source_type": "document",
      "project": null,
      "doc_id": "20260525220632-xewixb8",
      "hpath": "/synthesis/transformers",
      "category": "synthesis",
      "title": "Transformers",
      "pages_created": ["/concepts/transformers"],
      "pages_updated": ["/entities/vaswani"]
    },
    "~/.claude/projects/-Users-name-my-app/abc123.jsonl": {
      "ingested_at": "2026-04-06T11:00:00Z",
      "size_bytes": 128000,
      "modified_at": "2026-04-06T09:00:00Z",
      "source_type": "claude_conversation",
      "project": "my-app",
      "pages_created": ["/entities/my-app"],
      "pages_updated": ["/skills/react-debugging"]
    }
  },
  "projects": {
    "my-app": {
      "source_path": "~/.claude/projects/-Users-name-my-app",
      "notebook_path": "/projects/my-app",
      "last_ingested": "2026-04-06T11:00:00Z",
      "conversations_ingested": 5,
      "conversations_total": 8,
      "memory_files_ingested": 3
    }
  },
  "stats": {
    "total_sources_ingested": 42,
    "total_pages": 87,
    "total_projects": 6,
    "last_full_rebuild": null
  }
}
```

The freshness check (`scripts/daily-update.sh`) reads `_meta.last_ingest_at` first; if absent it falls back to root-level `last_updated` for compat with manifests written by older versions of `wiki-setup`. Source paths in the `sources` map may be absolute, or relative to `SIYUAN_SOURCES_DIR`'s parent, or relative to `$HOME` — the freshness check tries all three.

Note that `pages_created` / `pages_updated` are now hpath strings (no `.md` suffix), reflecting the SiYuan document tree.

> **Calibration warning (per `llm-wiki/SKILL.md` §13 notes 3, 4, 8, 9):** every SQL in this skill avoids `SELECT COUNT(*)`, `WHERE ial LIKE '%custom-...%'`, and `WHERE hpath NOT LIKE '/_%'` because all three are silently filtered by SiYuan's permission layer. Pull rows with `SELECT id, hpath FROM blocks WHERE box='<id>' LIMIT 5000`, then aggregate / filter on the client side. Reads against the `refs` table must include `WHERE box='<id>'` even when the rest of the predicate seems sufficient.

## Step 1: Scan Current Sources

Build an inventory of everything available to ingest right now. **Sources still live on the filesystem — only the wiki itself is in SiYuan.** So this step still uses `Glob`/`Read` against the local filesystem.

### Documents (from `SIYUAN_SOURCES_DIR`)
```
Glob each directory in SIYUAN_SOURCES_DIR for all text files.
Record: path, size, modification time.
```

### Claude History (from `CLAUDE_HISTORY_PATH`)
```
Glob: ~/.claude/projects/*/                     → project directories
Glob: ~/.claude/projects/*/*.jsonl              → conversation files
Glob: ~/.claude/projects/*/memory/*.md          → memory files
Record: path, size, modification time, parent project.
```


### Any other sources the user has pointed at previously
Check the manifest's `sources` map for paths outside the standard directories.

## Step 2: Compute the Delta

Compare current sources against the manifest. Classify each source file:

| Status | Meaning | Action needed |
|---|---|---|
| **New** | File exists on disk, not in manifest | Needs ingesting |
| **Modified** | File in manifest, hash differs from `content_hash` | Needs re-ingesting |
| **Touched** | File in manifest, mtime newer but hash unchanged | Skip — content identical |
| **Unchanged** | File in manifest, mtime and hash both match | Nothing to do |
| **Deleted** | In manifest, but file no longer exists on disk | Note — wiki pages may be stale |

When a manifest entry has no `content_hash` (older entry), fall back to mtime comparison only.

For Claude history specifically, also compute new projects, new conversations within existing projects, updated memory files. For Codex history, also compute new rollout files, updated `session_index.jsonl` entries, archived rollout delta when archive coverage is requested.

## Step 3: Report the Status

**Visibility tally + per-category counts.** Per the §13 calibration notes in `llm-wiki/SKILL.md`, `siyuan-sisyphus 0.1.13` rejects aggregate (`COUNT/SUM/GROUP BY`) queries with `permission_filtered`, and its SQL `ial` column does not expose `custom-*` block-level attributes. The status report therefore must pull the registry of all live document ids in one query, then read attributes via `block get-attrs` per row, then aggregate on the client side.

```
# Step A: registry (no aggregates, no ial in SELECT or WHERE)
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, updated FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' -- (filter '/_*' prefixes client-side; SQL NOT LIKE '/_%' is silently empty per llm-wiki §13 note 8)
  LIMIT 1000
" --json

# Step B: per-doc attrs (only when --insights / --visibility is requested)
for each id: siyuan-sisyphus block get-attrs --id <id>
# parse 'Custom Visibility:' lines, tally internal / pii / public on the client.

# Step C (client side): bucket rows by hpath.split('/')[1] for per-category counts;
# max(row.updated) per bucket for last-updated timestamp; total from len(rows).
```

For notebooks with > ~200 documents, only run Step B when the user explicitly asks for visibility insights. Otherwise emit registry-derived totals only and omit the visibility line.

**Staged writes pending** (only when `WIKI_STAGED_WRITES=true`):

```
siyuan-sisyphus search query_sql --stmt "
  SELECT hpath, updated FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' AND hpath LIKE '/_staging/%'
  ORDER BY updated ASC
  LIMIT 50
"
```

Count rows; the oldest `updated` is the "oldest staged file age".

Render the summary:

```markdown
# Wiki Status — <SIYUAN_NOTEBOOK_NAME>

## Overview
- **Backend:** SiYuan (via siyuan-sisyphus)
- **Total wiki pages:** 87 across 6 categories
- **Page visibility:** 72 public · 11 internal · 4 pii
- **Total sources ingested:** 42
- **Projects tracked:** 6
- **Last ingest:** 2026-04-06T11:00:00Z
- **Staged writes pending:** 4 pages · 2 patches (oldest: 3 days ago)  ← only when WIKI_STAGED_WRITES=true

## Delta (what's changed since last ingest)

### New sources (never ingested): 12
| Source | Type | Size |
|---|---|---|
| ~/Documents/research/new-paper.pdf | document | 2.1 MB |
| ~/.claude/projects/-Users-.../session-xyz.jsonl | claude_conversation | 340 KB |
| ... | | |

### Modified sources (need re-ingesting): 3
| Source | Last ingested | Last modified | Delta |
|---|---|---|---|
| ~/notes/architecture.md | 2026-04-01 | 2026-04-05 | 4 days newer |
| ... | | | |

### New projects (not yet in wiki): 2
- **tractorex** (3 conversations, 2 memory files)
- **papertech** (1 conversation, 0 memory files)

### Deleted sources (ingested but gone): 0

## Summary
- **Ready to ingest:** 12 new + 3 modified = 15 sources
- **Up to date:** 27 sources unchanged
- **Recommendation:** Append (delta is small relative to total)

## Token Footprint (estimated)

| Scope | Pages | ~Tokens |
|---|---|---|
| core tier | 12 | 18,400 |
| supporting tier | 87 | 94,200 |
| peripheral tier | 43 | 31,600 |
| **Full notebook (all)** | **142** | **144,200** |

Index-only pass (custom-summary fields): ~8,900 tokens
Typical query (index + 5 full pages):     ~14,200 tokens

⚠️  Full notebook exceeds 100K tokens. Consider:
  - Demoting peripheral pages (see tier suggestions in insights mode)
  - Running /wiki-lint --consolidate to merge near-duplicates
  - Using wiki-query in fast mode for most queries
```

## Step 3b: Compute Token Footprint

After building the status summary:

1. **Per-tier page sizes** — query the index for `length` (the `blocks.length` column is the number of characters in the document content) and `custom-tier`:

   ```
   siyuan-sisyphus search query_sql --stmt "
     SELECT id, hpath, length FROM blocks
     WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' -- (filter '/_*' prefixes client-side; SQL NOT LIKE '/_%' is silently empty per llm-wiki §13 note 8)
     LIMIT 1000
   "
   ```

   The aggregate-by-tier shape (`SELECT CASE ... GROUP BY tier`) does NOT work on `siyuan-sisyphus 0.1.13` because (a) the `ial` SQL column does not expose `custom-tier`, and (b) `GROUP BY` triggers `permission_filtered`. Pull the registry above, then for each row call `block get-attrs --id <id>`, parse `Custom Tier: core | supporting | peripheral` (default `supporting` if unset), and aggregate `pages` count and `length` sum on the client side per tier. For notebooks > ~200 docs the per-row attr calls dominate runtime; cache the tier-by-id map in `manifest._meta.tier_cache_<date>` if running insights mode repeatedly within the same day.
   ```

2. **Estimate tokens** — `tokens ≈ chars / 4` per the standard 4 chars/token heuristic. No body reads needed.

3. **Index-only estimate** — for an index-only pass, count only what's in `ial` (custom attributes) per page. Approximate as `pages * 100 / 4` (assuming ~100 chars of attribute string per page). Cheap upper bound.

4. **Typical query estimate** — index-only + average full-read of 5 pages: `index_only + (total_chars / total_pages * 5 / 4)`.

5. **Threshold check** — read `WIKI_TOKEN_WARN_THRESHOLD` from config (default `100000`). If `0`, skip the warning. If full-notebook estimate exceeds the threshold, emit the `⚠️` block with the three remediation suggestions shown above.

6. **Include in every standard status run** — both normal and insights mode. The methodology note (`4 chars/token heuristic`) appears as a footnote below the table.

## Step 4: What to Do Next

Replace the old single-line Recommendation with a ranked **What to Do Next** section. Gather these signals before rendering:

### 4a: Gather signals

0. **Staged writes pending** (only when `WIKI_STAGED_WRITES=true`) — count from the `/_staging/%` query above. Always listed first if any staged docs exist.

1. **`/_raw/` files** — query for documents under that subtree:

   ```
   siyuan-sisyphus search query_sql --stmt "
     SELECT hpath, name FROM blocks
     WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' AND hpath LIKE '/_raw/%' AND name != '_index'
     LIMIT 50
   "
   ```

2. **Stale core pages** — pages whose `updated` is ≥90 days ago AND have ≥5 incoming wikilinks. The 90-day check uses the `blocks.updated` column directly:

   ```
   siyuan-sisyphus search query_sql --stmt "
     SELECT id, hpath, updated FROM blocks
     WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' -- (filter '/_*' prefixes client-side; SQL NOT LIKE '/_%' is silently empty per llm-wiki §13 note 8)
       AND updated < strftime('%Y%m%d%H%M%S', 'now', '-90 days')
     LIMIT 200
   "
   ```

   Then for each candidate, run `search get_backlinks --id <id> --mode links` and keep those with ≥5 incoming.

3. **Orphan pages** — pages with zero incoming wikilinks. The cheapest way is to enumerate documents and call `get_backlinks` on each, filtering to `incoming == 0`. For large notebooks, sample top-300 by `updated` desc to bound cost.

4. **Synthesis opportunities** — read `/<notebook>/hot` (single `fs read`) and check for a recent `/wiki-synthesize` summary. If the last synthesis-run line in `/log` is >14 days old (or absent), flag "synthesis scan overdue".

5. **Source delta** — count of new + modified sources from Step 2.

6. **Lint issues** — `fs read --path "/<notebook>/log"` and grep for the most recent `LINT` line. If older than 30 days, flag "lint not run recently".

### 4b: Rank and render

Score each category and emit a ranked list, **capped at 6 items**. Always rank in this priority order (skip any category whose count is 0):

| Priority | Category | Trigger |
|---|---|---|
| 0 | Staged writes pending | Any document under `/_staging/%` (only when `WIKI_STAGED_WRITES=true`) |
| 1 | `/_raw/` files waiting | Any documents under `/_raw/%` other than `_index` |
| 2 | Stale core pages | Updated ≥90 days ago AND ≥5 incoming links |
| 3 | Orphan pages | Zero incoming wikilinks |
| 4 | Synthesis opportunities | N opportunities from last synthesize run, OR scan overdue |
| 5 | New/modified sources | Count from delta in Step 2 |
| 6 | Lint issues | Known issues from last lint run, OR lint overdue |

Render exactly as in the original wiki-status template (emoji + headline + sub-bullets + "run:" command). Empty state: `✅  Wiki is healthy — nothing urgent.` Overflow: `_(N more items available — run /wiki-status --full to see all)_`.

## Insights Mode

Triggered when the user asks something like "wiki insights", "what's central in my wiki", "show me the hubs", "cross-cluster bridges", "what pages are most important", or "wiki structure". This mode is *additive* — it doesn't replace the delta report, it analyzes the *shape* of the wiki itself.

Where the delta report tells the user what's pending, insights mode tells them what they've already built and where the interesting structure lives. Complements `wiki-lint` (which finds *problems*) by surfacing *interesting structure*.

### What to compute

**First, build the block-reference graph.** Unlike a filesystem-backed grep, do not scan the notebook tree — use SiYuan's server-maintained `refs` table and backlink index:

1. Pull every non-system document via `query_sql`:

   ```
   siyuan-sisyphus search query_sql --stmt "
     SELECT id, hpath, name, ial FROM blocks
     WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' -- (filter '/_*' prefixes client-side; SQL NOT LIKE '/_%' is silently empty per llm-wiki §13 note 8)
     LIMIT 5000
   "
   ```

2. For each document `<id>`, fetch its backlinks:

   ```
   siyuan-sisyphus search get_backlinks --id <id> --mode both
   ```

   Build:
   - `incoming[doc]` = count of distinct documents in the backlink response
   - `tags[doc]` = parse `custom-tags` out of `ial`
   - `category[doc]` = first hpath segment

3. To compute outgoing links per doc, query for the `markdown` column:

   ```
   siyuan-sisyphus search query_sql --stmt "
     SELECT id, markdown FROM blocks
     WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' -- (filter '/_*' prefixes client-side; SQL NOT LIKE '/_%' is silently empty per llm-wiki §13 note 8)
     LIMIT 5000
   "
   ```

   Regex out `\[\[([^\]|]+)(\|[^\]]+)?\]\]` from each markdown body to get outgoing targets. (This is the only place the skill touches page bodies. The cost is bounded by total wiki size, but `length` is small for well-summarized pages.)

You'll reuse this graph across all sections below.

---

1. **Anchor pages (top hubs).** Pages with the most incoming links — the load-bearing concepts.
   - Rank all pages by `incoming` count; take top 10.
   - For each, note both incoming and outgoing counts: pages with high incoming *and* high outgoing are connector hubs (most valuable).
   - Pages with high incoming but zero outgoing are sink hubs — flag as cross-linker candidates.

2. **Bridge pages.** Pages connecting otherwise-disconnected tag clusters — removing them would partition the graph.
   - For each page P, find pairs (A, B) where A links to P, B is linked from P, A and B share **no tags**, and P is the only path between A's tag cluster and B's tag cluster within 2 hops.
   - Rank by how many cross-cluster pairs P bridges; show top 5.
   - Label: "`P` bridges `[tag-cluster-A]` ↔ `[tag-cluster-B]`".

3. **Tag cluster cohesion.** For each tag with ≥5 pages, score how tightly the pages within it are interconnected:
   - `n` = number of pages sharing this tag
   - `actual_links` = wikilinks between any two pages in the tag group (use the outgoing-links data already computed)
   - `cohesion = actual_links / (n × (n−1) / 2)`
   - **Fragmented clusters** (cohesion < 0.15, n ≥ 5): cross-linker targets.
   - Show top 5 (strongest) and bottom 5 (most fragmented).

4. **Surprising connections.** Cross-category wikilinks scored by how unexpected they are:
   - **+3** if the linking page or claim is marked `^[ambiguous]` (parse from body)
   - **+2** if marked `^[inferred]`
   - **+2** if categories are in different layers (e.g., `concepts` ↔ `entities`)
   - **+2** if source has ≤2 total links (peripheral) but target has ≥8 (hub)
   - Show top 5 with a plain-language reason.

5. **Orphan-adjacent suggestions.** Pages linked from a top-10 hub but with zero outgoing links of their own. Dead-ends in high-traffic areas — prime cross-linker candidates.

6. **Rough clusters.** Group anchor pages by dominant tag. Simple tag intersection — orientation only.

7. **Graph delta since last run.** Read the previous `/<notebook>/_insights` document; the last line is an HTML comment `<!-- GRAPH_SNAPSHOT: {edges, nodes} -->`. Diff against the current graph:
   - Pages added/removed
   - Wikilinks added/removed
   - Newly connected (was isolated, now linked)
   - Lost incoming links (target may have been renamed)
   - If no previous snapshot exists, skip this section.

8. **Tier assignment suggestions.** Recommend `custom-tier` changes — never write them.
   - **Promote to `core`:** pages with ≥5 incoming OR top-5 bridge position currently `supporting` or unset.
   - **Demote to `peripheral`:** pages with ≤1 incoming AND not updated in 90+ days currently `supporting` or `core`.
   - Show up to 10 (promotions first, then demotions) in the format:
     ```
     Tier Suggestions:
     ↑ core    [[concepts/attention-mechanism]] — 14 incoming links, currently tier=supporting
     ↓ peripheral [[concepts/old-concept]]      — 0 incoming, 120 days stale
     ```
   - Healthy state: "Tier assignments look healthy — no changes suggested."

9. **Suggested questions.** Questions this wiki structure is uniquely positioned to answer or that reveal gaps:
   - From `^[ambiguous]` claims: "Resolve: …"
   - From bridge pages: "Explore: Why does P connect [cluster-A] to [cluster-B]?"
   - From isolates: "Link: X has no incoming — what should reference it?"
   - From fragmented clusters: "Audit: Should tag T be split?"
   - Show up to 7, prioritizing AMBIGUOUS first, then bridges, then isolates.

---

### Output

Write the result to `/<notebook>/_insights` via `fs write --overwrite`. Embed a compact graph snapshot as an HTML comment at the very end so the next run can diff against it.

```markdown
# Wiki Insights — <TIMESTAMP>

## Anchor Pages (top 10 hubs)
| Page | Incoming | Outgoing | Note |
|---|---|---|---|
| [[concepts/transformer-architecture]] | 23 | 8 | connector hub |
| [[entities/andrej-karpathy]] | 17 | 0 | sink hub — cross-linker candidate |

## Bridge Pages (top 5)
…

## Tag Cluster Cohesion
…

## Surprising Connections (top 5)
…

## Orphan-Adjacent (dead-ends near hubs)
…

## Rough Clusters
…

## Graph Delta Since Last Run
…

## Tier Suggestions
…

## Questions Worth Asking
…

<!-- GRAPH_SNAPSHOT: {"nodes":["concepts/foo","entities/bar"],"edges":[["concepts/foo","entities/bar"]]} -->
```

After writing, append to `/<notebook>/log` via `block append --parent-id <log-doc-id> --data-type markdown --data "- [<TS>] STATUS_INSIGHTS anchors=10 bridges=N cohesion_checked=T surprising=5 questions=7 delta='+N pages +M links' tier_suggestions=N"`.

### When to skip

- Notebooks with fewer than 20 pages — not enough graph structure. Tell the user and skip.
- After a fresh `wiki-rebuild` — wait until at least one ingest has happened.
- If `get_backlinks` returns errors or is slow on >500 docs, emit a single warning and stop after Step 1 of insights (anchor pages from `incoming` only). Don't try to recover via filesystem fallback.

## Notes

- If the manifest document doesn't exist, report everything as "new" and recommend a full ingest.
- This skill only reads — except insights mode, which writes the regenerable `/_insights` document.
- The actual ingest work is done by the ingest skills (`wiki-ingest`, `claude-history-ingest`, `data-ingest`).
- Those skills are responsible for updating the manifest after they finish.
- Do **not** rely on `search fulltext` immediately after another skill writes — SiYuan's full-text index is eventually consistent (see `llm-wiki/SKILL.md` §7). Delta computation here is fine because it reads the manifest and the filesystem, not the full-text index.
