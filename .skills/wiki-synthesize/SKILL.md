---
name: wiki-synthesize
description: >
  Systematically discover synthesis opportunities across the SiYuan-backed wiki — pairs or clusters of
  concepts that co-occur frequently across pages but have no synthesis page connecting them. Creates
  new synthesis/ pages that draw explicit cross-cutting conclusions. Use when the user says "synthesize
  my wiki", "find connections", "what concepts keep coming up together", "/wiki-synthesize", or after
  a large ingest when the notebook has grown significantly.
---

# Wiki Synthesize — First-Class Synthesis Discovery

> **Link format (per `llm-wiki/SKILL.md` §15 + §13 calibration note 7):** all internal links between wiki pages — body text, `## Related` lists, `relationships:` mirrors, `redirects_to`, dashboards, anything — are emitted as SiYuan native block references `((<doc-id> "display text"))`. SiYuan does **not** parse `[[wikilink]]` markdown; only block references populate the `refs` table, the backlink index, and the global graph view. Resolve doc ids once via `SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000`. The legacy `[[...]]` notation that appears in some examples below is shorthand for the same target — when you actually emit text, write `((id "text"))`.

You are scanning the wiki for concepts that co-occur across many pages but have no dedicated synthesis page connecting them. Your job is to surface these gaps and fill the most valuable ones with cross-cutting synthesis pages.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md` (walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup). This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`), `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths), and `SIYUAN_LINK_FORMAT` (default `wikilink`).
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. This is a write-class skill — halt unless permission is `rwd`. Do NOT silently fall back to filesystem writes.
3. Read the manifest: `siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest"`. Strip the ` ```json … ``` ` fence and parse. If the document does not exist, prompt the user to run `wiki-setup` first.
4. Read `/<SIYUAN_NOTEBOOK_NAME>/index` (`fs read`) for the page inventory and `/<SIYUAN_NOTEBOOK_NAME>/hot` for recent-activity context.


## Step 1: Build the Co-occurrence Map

Scan every non-special page in the notebook (skip `/<SIYUAN_NOTEBOOK_NAME>/index`, `/<SIYUAN_NOTEBOOK_NAME>/log`, `/<SIYUAN_NOTEBOOK_NAME>/hot`, `_insights.md`, `_meta/*`, `_archives/*`, `_raw/*`).

For each page, collect:
- All `[[wikilinks]]` it contains (outgoing links)
- Its `tags` frontmatter
- Its `category` frontmatter

Build a co-occurrence matrix: for every pair of concept/entity pages (A, B), count how many other pages link to **both** A and B. This is their co-occurrence score.

You don't need to be exhaustive — aim for the top 20-30 pairs by co-occurrence score. Use the server-maintained backlink index instead of a body grep:

```
# For each top candidate concept page, get all pages that link to it
DOC_ID=$(siyuan-sisyphus document lookup --notebook "<SIYUAN_NOTEBOOK_ID>" --hpath "/concepts/<concept-slug>" --json | jq -r '.idPath.path' | awk -F/ '{print $NF}' | sed -E 's|\.sy$||')
siyuan-sisyphus search get_backlinks --id "$DOC_ID" --mode both --json
```

Intersect the resulting page-id sets to find pages that link to both concepts in a candidate pair. This is `O(deg)` per concept rather than a full notebook scan, and unlike a markdown grep it catches both `[[wikilinks]]` and `((blockref))` references uniformly.

## Step 2: Filter Out Already-Synthesized Pairs

Check the `synthesis/` directory for existing pages. For each existing synthesis page:
- Read its `sources` frontmatter or its body for `[[wikilinks]]`
- Mark those concept pairs as already covered

Remove covered pairs from your candidate list.

## Step 3: Score and Rank Candidates

For each remaining candidate pair (or cluster of 3+), assign a synthesis value score:

| Signal | Points |
|---|---|
| Co-occurrence count ≥ 5 | +3 |
| Co-occurrence count 3-4 | +2 |
| Co-occurrence count 1-2 | +1 |
| Concepts are in different categories (cross-domain) | +2 |
| Concepts share tags but live in different folders | +1 |
| One or both concepts are tagged as hubs in `_insights.md` | +1 |
| A synthesis would resolve a flagged contradiction | +2 |

Pick the top 5 candidates. If the user asked for a specific topic ("synthesize everything about observability"), filter candidates to that domain first.

## Step 4: Draft Synthesis Pages

For each top candidate, create a page in `synthesis/` using this template:

```markdown
---
title: <Concept A> × <Concept B>
category: synthesis
tags: [<shared tags>, <domain tags>]
sources: [<all pages that link to both>]
created: TIMESTAMP
updated: TIMESTAMP
summary: "Cross-cutting synthesis of how <A> and <B> interact, with implications for <domain>."
provenance:
  extracted: 0.2
  inferred: 0.7
  ambiguous: 0.1
base_confidence: <min(base_confidence of all input pages)>
lifecycle: draft
lifecycle_changed: TIMESTAMP_DATE
---

# <Concept A> × <Concept B>

## The Connection

*What makes these two concepts worth synthesizing together — the non-obvious relationship that pages about each individually don't capture.*

## Where They Co-occur

*The pages and contexts where both appear. What situations bring them together.*

## Cross-cutting Insight

*The conclusion that only becomes visible when you look at both together. This is the point of the page — the thing you couldn't see from either concept page alone.*

## Tensions and Trade-offs

*Where the two concepts pull in opposite directions. Unresolved contradictions. Cases where applying one undermines the other.*

## Open Questions

*What this synthesis surfaces that the wiki doesn't yet have an answer for. Good candidates for future research.*

## Related

- [[<Concept A>]]
- [[<Concept B>]]
- [[<other related pages>]]
```

**Synthesis pages are mostly `^[inferred]`.** You are drawing connections across sources — that's synthesis by definition. Apply `^[inferred]` to cross-cutting conclusions and `^[ambiguous]` where sources disagree.

**The title format is `A × B`** — this signals to readers that it's a synthesis page, not a page about either concept alone.

## Step 5: Back-link from Source Pages

For each synthesis page you created, add a link to it from the two (or more) concept pages it synthesizes. In the concept page, add to its `## Related` section:

```markdown
- [[Concept A × Concept B]] — synthesis
```

If the concept page has no `## Related` section, add one at the bottom.

## Step 6: Report Synthesis Opportunities Not Taken

After creating pages for the top 5, list the next 10 candidates in your output — pairs that scored well but you didn't write pages for. This gives the user visibility into what the wiki thinks is worth exploring without forcing every synthesis in one run.

Format:
```
Skipped (consider next time):
- [[Caching]] × [[Consistency]] — co-occurs in 4 pages, cross-domain
- [[Testing]] × [[Observability]] — co-occurs in 3 pages, shares tags
...
```

## Step 7: Update Special Files

**`/<SIYUAN_NOTEBOOK_NAME>/index`** — Add entries for all new synthesis pages.

**`/<SIYUAN_NOTEBOOK_NAME>/log`** — Append:
```
- [TIMESTAMP] WIKI_SYNTHESIZE pages_scanned=N synthesis_created=M candidates_skipped=K
```

**`/<SIYUAN_NOTEBOOK_NAME>/hot`** — Read `/<SIYUAN_NOTEBOOK_NAME>/hot` (create from the template in `wiki-ingest` if missing). Update **Recent Activity** with what was synthesized — e.g. "Synthesized 5 cross-cutting pages: Caching × Consistency, Testing × Observability, …". Update **Active Threads** with any open questions the synthesis surfaced. Update `updated` timestamp.

## Writing Pages with `siyuan-sisyphus`

Every page-write throughout this skill uses the **two-call pattern** documented in `llm-wiki/SKILL.md` §4–§5: keep the YAML frontmatter at the top of the document body for export/migration parity, AND mirror the same fields into custom attributes via `block set-attrs` so `query_sql ... WHERE ial LIKE '%custom-tags=%foo%' AND box='<SIYUAN_NOTEBOOK_ID>'` can hit the index without ever reading the body.

```
# 1. Whole-page write (parent doc must exist; fs write does NOT auto-create missing parents)
siyuan-sisyphus fs write \
  --path "/<SIYUAN_NOTEBOOK_NAME>/<category>/<slug>" \
  --markdown "<body only — no YAML frontmatter, no leading # H1; SiYuan auto-generates both from the document name and writes them as block-level metadata. See llm-wiki §13 calibration notes 5+6.>" \
  --overwrite

# 2. Look up the doc id, mirror frontmatter into custom-* attrs
DOC_ID=$(siyuan-sisyphus document lookup \
  --notebook "<SIYUAN_NOTEBOOK_ID>" \
  --hpath "/<category>/<slug>" \
  --json | jq -r '.idPath.path' | awk -F/ '{print $NF}' | sed -E 's|\.sy$||')
siyuan-sisyphus block set-attrs \
  --id "$DOC_ID" \
  --attrs '{"custom-title":"…","custom-category":"…","custom-tags":"a,b,c","custom-summary":"…","custom-base-confidence":"0.42","custom-lifecycle":"draft","custom-tier":"supporting","custom-updated":"…"}'
```

Multi-line markdown bodies MUST go through `fs write --overwrite` — `block update` truncates multi-paragraph content. For incremental appends to an existing page (e.g. journal entries), use `block append --parent-id <docId> --data-type markdown --data "<line>"`.

After all pages have been written and their attrs set, perform the manifest/log/hot/index updates as a single batch (see the manifest update section below or in the corresponding step):

```
# Manifest read-mutate-write held until everything else has succeeded
MANIFEST=$(siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest")
# … strip ```json … ``` fence, parse, mutate, re-serialize, re-wrap …
siyuan-sisyphus fs write \
  --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest" \
  --markdown "<rebuilt manifest>" \
  --overwrite

# log: append one line via cached log doc id
siyuan-sisyphus block append \
  --parent-id <log-doc-id> \
  --data-type markdown \
  --data "- [<ISO-8601>] <one-line summary>"

# index / hot: rebuild from a fresh registry query, then fs write --overwrite
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, name, ial FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' AND hpath NOT LIKE '/_%'
  LIMIT 500
"
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/index" --overwrite --markdown "<rebuilt-index>"
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/hot"   --overwrite --markdown "<rebuilt-hot>"
```

Hold the manifest write until pages, index, log, and hot all wrote successfully — a mid-write crash will not then leave the manifest claiming pages that don't exist.

## Quality Checklist

- [ ] Every synthesis page has a `summary:` field (≤200 chars)
- [ ] Every synthesis page links back to its source concepts
- [ ] Source concept pages link forward to the synthesis page
- [ ] No synthesis page just restates what's already on the source pages — it must add a cross-cutting insight
- [ ] `/<SIYUAN_NOTEBOOK_NAME>/index` and `/<SIYUAN_NOTEBOOK_NAME>/log` updated
- [ ] `/<SIYUAN_NOTEBOOK_NAME>/hot` updated

## Tips

- **A synthesis page that only summarizes its sources is useless.** The value is the connection — the thing neither source page says explicitly.
- **Don't synthesize for synthesis's sake.** If two concepts just happen to appear together a lot without a real conceptual link, skip them.
- **Three-way syntheses are powerful but rare.** Only create them when three concepts form a genuine triangle of mutual influence — not just because all three appear in the same project page.
- **Check `_insights.md` first.** The wiki-status skill may have already flagged synthesis candidates there — start with those before running the co-occurrence scan from scratch.
