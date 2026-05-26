---
name: wiki-research
description: >
  Autonomously research a topic via multi-round web search, synthesize findings, and file structured
  results into the SiYuan-backed wiki. Use this skill when the user says "/wiki-research [topic]",
  "research X", "find everything about Y", "do a deep dive on Z", "autonomous research on X",
  or wants comprehensive, web-sourced knowledge on a topic filed directly into their wiki.
---

# Wiki Research — Autonomous Multi-Round Research

> **Link format (per `llm-wiki/SKILL.md` §15 + §13 calibration note 7):** all internal links between wiki pages — body text, `## Related` lists, `relationships:` mirrors, `redirects_to`, dashboards, anything — are emitted as SiYuan native block references `((<doc-id> "display text"))`. SiYuan does **not** parse `[[wikilink]]` markdown; only block references populate the `refs` table, the backlink index, and the global graph view. Resolve doc ids once via `SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000`. The legacy `[[...]]` notation that appears in some examples below is shorthand for the same target — when you actually emit text, write `((id "text"))`.

You are running an autonomous research loop on a topic, synthesizing what you find, and filing the results into the SiYuan-backed wiki as permanent knowledge.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md` (walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup). This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`), `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths), and `SIYUAN_LINK_FORMAT` (default `wikilink`).
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. This is a write-class skill — halt unless permission is `rwd`. Do NOT silently fall back to filesystem writes.
3. Read the manifest: `siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest"`. Strip the ` ```json … ``` ` fence and parse. If the document does not exist, prompt the user to run `wiki-setup` first.
4. Read `/<SIYUAN_NOTEBOOK_NAME>/index` (`fs read`) for the page inventory and `/<SIYUAN_NOTEBOOK_NAME>/hot` for recent-activity context.


## Research Configuration (optional)

If `references/research-config.md` exists in the notebook, read it and apply any rules it defines:
- Source preferences (e.g., prefer academic sources, avoid certain domains)
- Domains to skip
- Confidence scoring adjustments
- Topic-specific constraints

If the file doesn't exist, proceed with defaults.

## Round 1 — Broad Survey

**Goal:** Get a wide map of the topic.

1. Decompose the topic into **3-5 distinct angles** (e.g., for "vector databases": what they are, when to use them, leading implementations, trade-offs, production gotchas)
2. For each angle, run **2-3 `WebSearch` queries** using varied phrasing
3. For the top 2-3 results per angle, use `WebFetch` (or `defuddle <url>` if available — cleaner extraction) to get content
4. From each fetched page, extract:
   - **Key claims** — what the source explicitly states
   - **Concepts** — ideas, terms, frameworks introduced
   - **Entities** — tools, people, organizations mentioned
   - **Contradictions** — places where sources disagree with each other

Track what's covered and what's missing as you go.

## Round 2 — Gap Fill

**Goal:** Close the holes left by Round 1.

Review what Round 1 produced:
- What questions did sources raise but not answer?
- Where do sources contradict each other?
- Which angles got thin coverage?

Run **up to 5 targeted searches** specifically addressing these gaps. Prefer primary sources, official documentation, and authoritative analyses over link aggregators.

Add findings to your working set. Update the contradiction list.

## Round 3 — Synthesis Check

**Goal:** Resolve contradictions; confirm depth is sufficient.

If major contradictions remain unresolved:
- Run one final targeted pass (2-3 searches) to find authoritative resolution
- If resolution is impossible, flag the contradiction explicitly in the synthesis page

If contradictions are minor or the topic feels well-covered after Round 2, skip additional searching and proceed to filing.

**Halt condition:** Stop when depth is achieved or 3 rounds are complete — do not loop indefinitely.

## Filing — Write Wiki Pages

Organize all findings into wiki pages across four output areas:

### 1. sources/ — One page per major reference

For each significant source (typically 4-8 pages total):

```yaml
---
title: >-
  <Source title>
category: references
tags: [<2-4 domain tags>]
sources:
  - "<URL>"
source_url: "<URL>"
created: <ISO-8601 timestamp>
updated: <ISO-8601 timestamp>
summary: >-
  <1-2 sentences describing what this source covers, ≤200 chars>
provenance:
  extracted: 0.X
  inferred: 0.X
  ambiguous: 0.X
base_confidence: <0.17 + 0.5 × classify(url) for a single source>
lifecycle: draft
lifecycle_changed: <ISO date today>
---
```

Body: title, URL, what it covers, key claims (with provenance markers), limitations.

### 2. concepts/ — One page per substantive concept

For each significant concept surfaced across sources:

Standard concept frontmatter + body. Link concepts to each other and to source pages.

### 3. entities/ — Tools, organizations, people

For each significant entity encountered (tools, libraries, companies, key authors):

Standard entity frontmatter. Link back to concepts that use the entity and sources where it appears.

### 4. synthesis/Research: [Topic].md — Master synthesis

The primary output: a structured synthesis of everything found.

```yaml
---
title: >-
  Research: <Topic>
category: synthesis
tags: [<3-5 domain tags>, research]
sources: [<list of source URLs or page paths>]
created: <ISO-8601 timestamp>
updated: <ISO-8601 timestamp>
summary: >-
  Synthesis of <N>-round research on <topic>. Covers <core findings in ≤200 chars>.
provenance:
  extracted: 0.X
  inferred: 0.X
  ambiguous: 0.X
base_confidence: <min(N_unique_sources/3,1.0)×0.5 + avg_source_quality×0.5>
lifecycle: draft
lifecycle_changed: <ISO date today>
---

# Research: <Topic>

## Overview
<2-4 sentence executive summary of what the research found>

## Key Findings
<Bulleted list of the most important claims, each with a [[source page]] citation>

## Core Concepts
<Links to concept pages created, with one-line descriptions>

## Entities & Tools
<Links to entity pages, with one-line descriptions>

## Contradictions & Open Questions
<Where sources disagree or where the research hit limits>

## Sources Consulted
<Linked list of all source pages>
```

## Cross-linking

After filing all pages:
- Every concept page should link to at least 2 source pages
- Every source page should link to the concept pages it informed
- The synthesis page should link to all concept, entity, and source pages produced

Check `/<SIYUAN_NOTEBOOK_NAME>/index` for existing pages on the same topics — merge into existing pages rather than creating duplicates.

## Update Tracking Files

**`/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest`** — Add a `research` entry:
```json
{
  "type": "research",
  "topic": "<topic>",
  "researched_at": "TIMESTAMP",
  "rounds_completed": 3,
  "sources_fetched": N,
  "pages_created": ["..."],
  "pages_updated": ["..."]
}
```

**`/<SIYUAN_NOTEBOOK_NAME>/index`** — Add all new pages under their respective sections.

**`/<SIYUAN_NOTEBOOK_NAME>/log`** — Append:
```
- [TIMESTAMP] WIKI_RESEARCH topic="<topic>" rounds=N sources_fetched=N pages_created=M
```

**`/<SIYUAN_NOTEBOOK_NAME>/hot`** — Update **Recent Activity** with the research topic and core finding. Update **Active Threads** if this is ongoing. Update `updated` timestamp.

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

- [ ] 3 rounds completed (or halted at sufficient depth)
- [ ] Synthesis page exists at `synthesis/Research: [Topic].md`
- [ ] Source pages written for major references
- [ ] Concept and entity pages written for significant items
- [ ] Contradictions flagged in synthesis page
- [ ] All pages cross-linked
- [ ] `/<SIYUAN_NOTEBOOK_NAME>/index`, `/<SIYUAN_NOTEBOOK_NAME>/log`, `/<SIYUAN_NOTEBOOK_NAME>/hot`, `/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest` updated
