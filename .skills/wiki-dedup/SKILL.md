---
name: wiki-dedup
description: >
  Scan the SiYuan-backed wiki for page-level identity collisions — different pages covering the same
  concept under different names (e.g. "RSC" vs "React Server Components") — and merge them.
  Use this skill when the user says "dedup my wiki", "find duplicate pages", "merge duplicates",
  "identity resolution", "consolidate my wiki", "I have duplicate pages", or "my wiki has two pages
  for the same thing". Distinct from wiki-lint (which checks structure) and cross-linker (which adds
  links) — this skill makes destructive page-level merges and requires careful confirmation.
---

# Wiki Dedup — Identity Resolution and Page-Level Deduplication

> **Link format (per `llm-wiki/SKILL.md` §15 + §13 calibration note 7):** all internal links between wiki pages — body text, `## Related` lists, `relationships:` mirrors, `redirects_to`, dashboards, anything — are emitted as SiYuan native block references `((<doc-id> "display text"))`. SiYuan does **not** parse `[[wikilink]]` markdown; only block references populate the `refs` table, the backlink index, and the global graph view. Resolve doc ids once via `SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000`. The legacy `[[...]]` notation that appears in some examples below is shorthand for the same target — when you actually emit text, write `((id "text"))`.

You are finding and merging wiki pages that cover the same concept under different names. This is a write-heavy, potentially destructive skill — page merges cannot be automatically undone. Work carefully and confirm before acting in merge mode.

**Follow the Retrieval Primitives table in `llm-wiki/SKILL.md`.** The candidate-detection pass uses only frontmatter and titles (cheap). Only open full page bodies for confirmed candidate pairs.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md` (walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup). This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`), `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths), and `SIYUAN_LINK_FORMAT` (default `wikilink`).
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. This is a write-class skill — halt unless permission is `rwd`. Do NOT silently fall back to filesystem writes.
3. Read the manifest: `siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest"`. Strip the ` ```json … ``` ` fence and parse. If the document does not exist, prompt the user to run `wiki-setup` first.
4. Read `/<SIYUAN_NOTEBOOK_NAME>/index` (`fs read`) for the page inventory and `/<SIYUAN_NOTEBOOK_NAME>/hot` for recent-activity context.


## Modes

| Mode | Flag | Behavior |
|---|---|---|
| **Audit** | *(default)* | Report candidates only — no writes |
| **Merge** | `--merge` | Show each confirmed pair, ask for confirmation before merging |
| **Auto-merge** | `--auto` | Merge all high-confidence pairs (`score ≥ 0.90`) non-interactively |

If the user doesn't specify, run in **Audit** mode and present findings before asking whether to proceed.

## Step 1: Build the Page Registry

A single SQL query against the notebook block index pulls every live document with the metadata the dedup pass needs — title, aliases, tags, category prefix, summary — without ever reading a page body:

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, name, ial FROM blocks
  WHERE type='d'
    AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath NOT LIKE '/_%'
    AND hpath NOT LIKE '%/index'
    AND hpath NOT LIKE '%/log'
    AND hpath NOT LIKE '%/hot'
    AND hpath NOT LIKE '%/_insights'
  LIMIT 1000
"
```

The `hpath NOT LIKE '/_%'` predicate excludes `_archives/`, `_raw/`, `_staging/`, `_meta/`, and any other top-level underscore-prefixed subtree in one shot.

For each row, parse the `ial` column (it's a string like `{:title="…" custom-tags="a,b" custom-aliases="x|y" custom-category="concepts" custom-summary="…" custom-redirects-to=""}`) and extract:
- `node_id` — the document id (use this, not the hpath, as the stable key — survives renames)
- `hpath` — for display only
- `title` — `custom-title` or `title` from `ial`
- `aliases` — `custom-aliases` (split on `|`)
- `tags` — `custom-tags` (split on `,`)
- `category` — leading hpath segment (`hpath.split('/')[1]`)
- `summary` — `custom-summary`

Skip any row where `custom-redirects-to` is non-empty — those are already-merged redirect stubs.

Build a lookup table: `node_id → {hpath, title, aliases, tags, category, summary}`.

## Step 2: Detect Candidate Pairs

For every pair of pages in the registry, compute a **similarity score** using these signals:

### 2a. Title similarity signals

| Signal | How to assess | Max contribution |
|---|---|---|
| **Token overlap** | Jaccard similarity of lowercased title word-tokens (split on spaces, hyphens, underscores, punctuation) | 0.65 |
| **Edit distance** | Normalized edit distance on lowercased titles: `1 - (edits / max(len_a, len_b))` | 0.40 |
| **Substring containment** | One title is a substring of the other (e.g. "RSC" ⊂ "React Server Components") | 0.50 |
| **Alias cross-match** | Page A's title appears in page B's `aliases`, or vice versa | 0.65 |

Composite title score = `min(max(token_overlap, edit_distance, substring), 0.65) + alias_cross_bonus`.

You don't need exact arithmetic — make a confident judgement about degree of similarity.

**Title extraction note:** Some pages use YAML block scalars (`title: >-` or `title: |`). When the `title:` value is `>-`, `>`, `|`, or `|-`, the actual title is on the next indented line — read it from there. Never compare the literal string `>-` as a title.

### 2b. Semantic signals (cheap pass)

| Signal | Points |
|---|---|
| Same `category` directory | +0.10 |
| Tag overlap ≥ 3 shared tags | +0.15 |
| Tag overlap ≥ 2 shared tags | +0.05 |
| Same first tag (dominant tag) | +0.05 |

### 2c. Threshold

Flag pairs with composite score ≥ **0.75** as **candidates**. Pairs scoring 0.90+ are **high-confidence**.

Score ranges → confidence labels:

| Score | Label |
|---|---|
| ≥ 0.90 | HIGH — almost certainly the same concept |
| 0.75–0.89 | MEDIUM — likely the same, verify |
| 0.60–0.74 | LOW — possible abbreviation or specialisation; skip unless user asks |

Only carry HIGH and MEDIUM candidates into Step 3.

### 2d. Quick exit rule

If the notebook has fewer than 10 pages, skip the pair loop and report "notebook too small to have meaningful duplicates". If the notebook has more than 500 pages, process candidates in batches of 50 pairs — pause and report progress between batches.

## Step 3: Semantic Verdict

For each candidate pair (sorted by score descending):

1. Read both pages in full (full page read — justified because candidate pool is small).
2. Ask: are these pages covering the **same concept**, or are they distinct?

Assign one of three verdicts:

| Verdict | Meaning |
|---|---|
| `merge` | Same concept — different name, abbreviation, alias, or accidental duplicate. Safe to merge. |
| `keep-separate` | Related but distinct — e.g. "Server Actions" vs "Server Components" are related React features, not duplicates. |
| `needs-review` | Ambiguous — substantial overlap but also meaningful differences. Flag for the user to decide. |

Attach a short reason to each verdict (one sentence). This appears in the report and the log.

## Step 4: Audit Report

Always produce this report, even in merge/auto-merge mode (so the user sees what will happen):

```markdown
## Wiki Dedup Report

### High-Confidence Candidates (score ≥ 0.90): N pairs

| Score | Page A | Page B | Verdict | Reason |
|---|---|---|---|---|
| 0.95 | `concepts/rsc.md` | `concepts/react-server-components.md` | merge | "RSC" is the abbreviation; both pages cover identical material |
| 0.91 | `entities/vaswani-2017.md` | `references/attention-is-all-you-need.md` | keep-separate | One is a person stub, one is a paper reference |

### Medium-Confidence Candidates (score 0.75–0.89): N pairs

| Score | Page A | Page B | Verdict | Reason |
|---|---|---|---|---|
| 0.82 | `concepts/fine-tuning.md` | `concepts/finetuning.md` | merge | Same concept, hyphenation variant |

### Needs Human Review: N pairs

| Score | Page A | Page B | Reason |
|---|---|---|---|
| 0.78 | `concepts/agents.md` | `concepts/autonomous-agents.md` | Substantial overlap but "agents" may intentionally be broader |

### Summary
- Pages scanned: N
- Candidate pairs found: M
- Recommended merges: X
- Keep separate: Y
- Needs review: Z
```

In **Audit mode**, stop here and ask: "Run `--merge` to interactively merge the recommended pairs, or `--auto` to merge all high-confidence ones automatically?"

## Step 5: Merge

For each `merge` verdict pair (in merge or auto-merge mode):

In **merge mode**: show the pair and verdict, then ask: "Merge `[Page A]` into `[Page B]`? (yes/skip/review)". Skip on anything other than yes.

In **auto-merge mode**: only process HIGH-confidence (`score ≥ 0.90`) merges without prompting.

### 5a: Pick the canonical page

Apply these tiebreakers in order until one wins:

1. **More incoming wikilinks** — `siyuan-sisyphus search get_backlinks --id <secondary-doc-id> --mode both` and `--id <canonical-doc-id> --mode both`; higher count wins. This is server-maintained and far cheaper than scanning page bodies.
2. **Richer content** — longer page body (more lines) wins
3. **More sources** — larger `sources:` list wins
4. **Title length** — longer, more descriptive title wins (e.g. "React Server Components" beats "RSC")
5. **Alphabetical** — earlier title wins

The canonical page is the **survivor**. The other page becomes the **secondary** (to be merged in, then replaced with a redirect stub).

### 5b: Merge content into the canonical page

Read both pages. Update the canonical page:

- **`aliases:`** — add secondary page's title and all its aliases (no duplicates)
- **`tags:`** — merge both tag lists (deduplicate, cap at 5 domain tags + system tags)
- **`sources:`** — merge both source lists (deduplicate)
- **`relationships:`** — merge both relationship lists (deduplicate by target, prefer typed entries over untyped)
- **`base_confidence`** — recompute using the union of sources and the formula from `llm-wiki/SKILL.md`
- **`updated`** — set to now
- **`summary:`** — rewrite to cover the merged scope if the secondary page added new ground
- **Body content** — merge unique sections and bullets from the secondary page. Do not blindly append — integrate the content. Avoid duplicating claims already present in the canonical page. Use `^[inferred]` markers where synthesis is needed.
- **`provenance:`** — recompute after merging

### 5c: Write a redirect stub at the secondary page path

```markdown
---
title: <secondary page title>
redirects_to: "((<canonical-doc-id> \"<canonical title>\"))"
aliases: [<secondary aliases>]
category: <secondary category>
tags: []
created: <secondary original created>
updated: <ISO timestamp now>
---

This page has been merged into ((<canonical-doc-id> "<canonical page title>")).
```

The `redirects_to:` field tells any skill reading this page to follow the redirect rather than treat it as content.

### 5d: Rewrite wikilinks notebook-wide

Get the precise list of pages to edit from the backlink index, not from a body grep:

```
siyuan-sisyphus search get_backlinks --id <secondary-doc-id> --mode both --json
```

For each backlink source page, edit one file at a time. **Use `fs replace` for targeted string substitution** — multi-line markdown bodies must not go through `block update` (it truncates):

```
siyuan-sisyphus fs replace \
  --path "/<SIYUAN_NOTEBOOK_NAME>/<source-hpath>" \
  --old "[[<secondary-slug>]]" \
  --new "((<canonical-doc-id> \"<canonical title>\"))"
```

Repeat for any aliased legacy `[[<secondary-slug>|display text]]` and, if any pages contain bracket-link form `[text](../path/to/secondary)`, replace with `((<canonical-doc-id> "display text"))`. Per §15 the canonical form is the block reference. Legacy `[[wikilink]]` and `[text](path)` forms appear only in pages that pre-date the SiYuan calibration; they were never functional graph edges, but rewriting them keeps the body consistent.

**Safety rules:**
- `fs replace` will fail loudly if the `--old` string isn't found exactly once; use that as the dry-run signal. If it's needed in a code block too, use a longer surrounding context in `--old` to disambiguate.
- Never rewrite inside the redirect stub itself (that's the one place the old slug should remain legible).
- Never use destructive shell ops — only `fs replace` / `fs write --overwrite`.
- After each file, re-run `get_backlinks --id <secondary-doc-id> --mode both` and confirm the count decremented as expected.

### 5e: Update tracking files

**`/<SIYUAN_NOTEBOOK_NAME>/index`** — Remove the secondary page's entry. Update the canonical page's entry with the merged summary.

**`/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest`** — For the secondary page's source entries: add `"merged_into": "<canonical node_id>"` to each. For the canonical page: merge in the secondary's `pages_created` and `pages_updated` lists.

**`/<SIYUAN_NOTEBOOK_NAME>/hot`** — Update Recent Activity: "Merged N duplicate pairs; canonical pages updated."

### 5f: Final check

After all merges, run `siyuan-sisyphus search get_backlinks --id <secondary-doc-id> --mode both` one more time. The only remaining backlinks should be the redirect stub itself. If any non-stub references survive, report them — the rewrite step may have missed a non-standard link format (e.g. relative path link with unusual depth, or `((<doc-id>))` block reference syntax that points at a sub-block of the secondary page).

## Step 6: Log

Append one line to the cached `/log` doc id:

```
siyuan-sisyphus block append \
  --parent-id <log-doc-id> \
  --data-type markdown \
  --data "- [<ISO-8601>] DEDUP mode=audit|merge|auto-merge pages_scanned=N pairs_found=M merged=X kept_separate=Y needs_review=Z wikilinks_rewritten=W"
```

## Redirect Stub Handling

Other skills should handle redirect stubs as follows:

- **Downstream readers** — skip pages with `redirects_to:` in frontmatter; they are not content nodes
- **`wiki-query`** — if a search hits a redirect stub, follow `redirects_to:` and read the canonical page instead
- **`wiki-lint`** — validate that every `redirects_to:` wikilink resolves to an existing, non-stub page (a redirect chain — stub pointing to stub — is an error)
- **`cross-linker`** — treat redirect stubs as non-targets; never add a new `[[wikilink]]` pointing at a stub page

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

## Tips

- **Audit first, always.** Even in auto-merge mode, the audit report is shown. Read it before trusting the results.
- **Check `needs-review` last.** These are the hard cases — don't batch them with obvious merges.
- **Abbreviations are the most common case.** "GPT" / "GPT-4" / "GPT4", "RSC" / "React Server Components", "LLM" / "Large Language Models" — these score high on substring containment and are almost always safe to merge.
- **Different versions are not duplicates.** "GPT-3" and "GPT-4" are related but distinct. "fine-tuning" and "fine-tuning-llms" may be distinct (technique vs. specific application).
- **Run `cross-linker` after dedup.** The redirect stubs leave the graph in a slightly inconsistent state. Cross-linker will tighten it up.
