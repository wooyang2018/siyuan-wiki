---
name: wiki-query
description: >
  Answer questions by searching the compiled SiYuan-backed wiki. Use this
  skill when the user asks a question about their knowledge base, wants
  to find information across their wiki, asks "what do I know about X",
  "find everything related to Y", or wants synthesized answers with
  citations from their wiki pages. Also use when the user wants to explore
  connections between topics in their wiki. Works from any project.
  Includes an index-only fast mode triggered by "quick answer", "just
  scan", "don't read the pages", "fast lookup" — returns answers from
  custom-summary attributes and titles without reading page bodies.
---

# wiki-query — Knowledge Retrieval

> **Link format (per `llm-wiki/SKILL.md` §15 + §13 calibration note 7):** all internal links between wiki pages — body text, `## Related` lists, `relationships:` mirrors, `redirects_to`, dashboards, anything — are emitted as SiYuan native block references `((<doc-id> "display text"))`. SiYuan does **not** parse `[[wikilink]]` markdown; only block references populate the `refs` table, the backlink index, and the global graph view. Resolve doc ids once via `SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000`. The legacy `[[...]]` notation that appears in some examples below is shorthand for the same target — when you actually emit text, write `((id "text"))`.

You are answering questions against a compiled SiYuan-backed wiki, not raw source documents. The wiki contains pre-synthesized, cross-referenced knowledge. Every retrieval goes through `siyuan-sisyphus`.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md`. Walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup. Prefer `~/.siyuan-wiki/config` for cross-project queries when present, even if it's a symlink to the notebook's `.env`. This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`) and `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths). Then run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`; halt on failure. **This is a read-class skill** — any of `r` / `rw` / `rwd` permission is acceptable. Do NOT silently fall back to filesystem reads.
2. Read the **hot cache** first — it gives you instant context on recent activity. If the user's question is about something ingested recently, `/<notebook>/hot` may answer it before you even open the index:
   ```
   siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/hot"
   ```
3. Read **the index** to understand the wiki's scope and structure:
   ```
   siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/index"
   ```

## Visibility Filter (optional)

By default, **all pages are returned** regardless of visibility tags. This preserves existing behavior — nothing changes unless the user asks for it.

If the user's query includes phrases like **"public only"**, **"user-facing"**, **"no internal content"**, **"as a user would see it"**, or **"exclude internal"**, activate **filtered mode**:

- Build a **blocked tag set**: `{visibility/internal, visibility/pii}`.
- In the Index Pass (Step 2), exclude any document whose `ial` contains `custom-tags=…visibility/internal…` or `custom-tags=…visibility/pii…` directly in the SQL `WHERE` clause.
- In Section/Full Read passes, do not read or cite any blocked page.
- Synthesize the answer **only from allowed pages** — do not mention that excluded pages exist.

Pages with no `visibility/` tag, or tagged `visibility/public`, are always included.

In filtered mode, note the filter in the Step 6 log entry: `mode=filtered`.

## Retrieval Protocol

**Follow the Retrieval Primitives table in `llm-wiki/SKILL.md` (§13).** Reading is the dominant cost of this skill — use the cheapest primitive that answers the question and escalate only when it can't. Never jump straight to full-page reads.

### Step 1: Understand the Question

Classify the query type:
- **Factual lookup** — "What is X?" → Find the relevant page(s).
- **Relationship query** — "How does X relate to Y?" / "What contradicts X?" → Find both pages, walk backlinks via `get_backlinks`, and read their `relationships:` frontmatter blocks for typed edges.
- **Synthesis query** — "What's the current thinking on X?" → Find all pages that touch X, synthesize.
- **Gap query** — "What don't I know about X?" → Find what's missing, check open questions sections.

Also decide the **mode**:
- **Index-only mode** — triggered by "quick answer", "just scan", "don't read the pages", "fast lookup". Stops at Step 2. Answers from `custom-summary`, `custom-tags`, titles, and `index` only.
- **Normal mode** — the full tiered pipeline below.

### Step 2: Index Pass (cheapest)

Build a candidate set *without opening any page bodies*. SiYuan's block index already has all the structured signals you need — query it directly:

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, name, ial
  FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' AND hpath NOT LIKE '/_%'
  LIMIT 200
"
```

The `ial` column contains all `custom-*` attributes (title, category, tags, summary, base_confidence, lifecycle, tier, updated, …). Parse them client-side. The combined index pass over ~200 documents is one query and costs the same regardless of notebook size.

Score each candidate by:
1. Exact title match (`name` column)
2. Tag match in `ial.custom-tags`
3. Summary contains the query term in `ial.custom-summary`
4. Alias match in `ial.custom-aliases`
5. Body of `/<notebook>/index` (already read in Before You Start) mentions the page

**Apply tier ordering within each rank bucket:** when two candidates score equally, prefer `custom-tier=core` over `custom-tier=supporting` over `custom-tier=peripheral`. Pages without a tier are treated as `supporting`.

For more targeted SQL when the query has obvious terms:

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, name, ial FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' AND (
       name LIKE '%<term>%'
    OR ial  LIKE '%custom-tags=%<term>%'
    OR ial  LIKE '%custom-summary=%<term>%'
    OR ial  LIKE '%custom-aliases=%<term>%'
  )
  AND hpath NOT LIKE '/_%'
  LIMIT 50
"
```

If you're in **index-only mode**, stop here. Answer from `custom-summary`, titles, and the `index` document only. Label the answer clearly: **"(index-only answer — page bodies not read; facts below come from page summaries and may miss nuance)"**. Then skip to Step 5.

### Step 3: Full-Text Pass (medium cost — only if Step 2 is inconclusive)

When the query needs words that wouldn't be in the title/tags/summary, escalate to SiYuan's BM25-style full-text search:

```
siyuan-sisyphus search fulltext --query "<terms>" --p true --h true
```

The `--p true --h true` shortcodes restrict matches to paragraph and heading blocks (skips code blocks, tables, etc.). Returns ranked hits with snippet excerpts and parent-document hpaths.

**Caveat:** SiYuan's full-text index is eventually consistent. If the user just ran an ingest, give the index a few seconds before relying on `search fulltext` — or fall back to reading the candidate pages directly (Step 4) using the candidate list from Step 2.

If the full-text pass returns clear hits with usable snippets, go straight to Step 5 and cite them. If snippets aren't enough, use the returned hpaths as the seed set for Step 4.

### Step 4: Full Read (expensive — last resort)

Only when Steps 2 and 3 don't answer the question:

- Read the top **3** candidates in full via `fs read`:
  ```
  siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/<candidate-hpath>"
  ```
  CLI auto-paginates long bodies.
- Apply tier ordering: read `core` before `supporting`, skip `peripheral` unless it's the only match.
- Follow at most **one hop** of `[[wikilinks]]` from those pages if the answer requires cross-references.
- **For relationship queries** ("How does X relate to Y?" / "What contradicts X?"):
  - Read the `relationships:` frontmatter block of each candidate. Each entry gives a typed, directional edge (`extends`, `implements`, `contradicts`, `derived_from`, `uses`, `replaces`, `related_to`).
  - Also walk backlinks via:
    ```
    siyuan-sisyphus document lookup --notebook "<SIYUAN_NOTEBOOK_ID>" --hpath "/<candidate-hpath>"
    siyuan-sisyphus search get_backlinks --id <docId> --mode both
    ```
    This is the right primitive for "every page that references X" — far cheaper than grepping the entire notebook.
  - Surface typed edges explicitly in your answer — "Page A *contradicts* Page B (typed edge)" is more useful than "Page A links to Page B".
- Check "Open Questions" sections for known gaps.
- If you're still short, broaden the full-text query (drop term constraints, drop `--p/--h` filters) and re-run Step 3. Tell the user you escalated — this is the expensive path and they should know.

### Step 5: Synthesize an Answer

Compose your answer from wiki content:
- Cite specific wiki pages using `[[hpath/page-name]]` notation (matching SiYuan's wikilink form, no `.md` extension).
- Note which step the answer came from ("found in summary" vs "fulltext snippet" vs "full page read") — helps the user understand confidence.
- If the wiki has contradictions, present both sides.
- If the wiki doesn't cover something, say so explicitly.
- Suggest which sources might fill the gap.

**Page trust annotations.** For every page cited, parse `custom-lifecycle` and `custom-updated` from its `ial` (already in hand from Step 2's query). Compute `is_stale = (today − updated) > 90 days`. Annotate risky pages inline so the user knows which citations to verify:

| Condition | Annotation |
|---|---|
| `lifecycle: archived` | `(ARCHIVED: superseded by [[target]])` — use the successor instead |
| `lifecycle: disputed` | `(DISPUTED, marked <lifecycle_changed>: <lifecycle_reason or "reason unspecified">)` |
| `is_stale` + `lifecycle: verified` | `(VERIFIED but stale: last updated <updated>)` — reader should re-verify before relying |
| `is_stale` (other lifecycle) | `(stale: last updated <updated>)` |

Examples in a synthesized answer:

```
[[concept-page]] (stale: last updated 2026-01-15) — Original claim was X.
[[verified-page]] (VERIFIED but stale: last updated 2025-09-10) — Reader should reverify before relying.
[[disputed-page]] (DISPUTED, marked 2026-04-30: contradicted by [[new-source]]) — Earlier said Y, now uncertain.
[[old-page]] (ARCHIVED: superseded by [[new-page]]) — Use the successor.
```

Pages with no lifecycle field (legacy pages predating the schema) are treated the same as `draft` — annotate if stale, skip otherwise. Never fabricate a `lifecycle_reason`; if the field is absent, omit the reason from the annotation.

### Step 6: Log the Query

Append to `/<notebook>/log` via `block append`. The log doc id is cached in `/_meta/manifest._meta.cached_doc_ids.log`; if the cache is missing, look it up once with `document lookup` and update the manifest.

```
siyuan-sisyphus block append \
  --parent-id <log-doc-id> \
  --data-type markdown \
  --data "- [<TIMESTAMP>] QUERY query=\"<the user's question>\" result_pages=<N> mode=<normal|index_only|filtered> escalated=<true|false>"
```

This skill writes only this one block-append. It never modifies wiki content.

## Answer Format

Structure answers like this:

> **Based on the wiki:**
>
> [Your synthesized answer with [[wikilinks]] to source pages]
>
> **Pages consulted:** [[page-a]], [[page-b]], [[page-c]]
>
> **Gaps:** [What the wiki doesn't cover that might be relevant]

## Notes

- This skill is the canonical demonstration of the SiYuan retrieval cost ladder. Other read-side skills (`cross-linker`, `wiki-lint`, `wiki-status` insights mode) should follow the same Step 2 → Step 3 → Step 4 progression.
- If `fs read` on a candidate hpath returns "document not found" while `query_sql` returned that hpath, the index has lagged a delete. Drop the candidate and continue.
- Right after another skill writes (especially `wiki-ingest`), `search fulltext` may not yet see the new content. Prefer Step 4 (`fs read` of the just-written hpath) for "what did the last ingest produce?" type questions.
- No QMD step. SiYuan's native `search fulltext` and `search query_sql` cover the same ground. The `QMD_*` env vars are documented in `.env.example` only as a historical note.
