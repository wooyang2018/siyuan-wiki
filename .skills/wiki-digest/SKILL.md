---
name: wiki-digest
description: >
  Generate a periodic knowledge digest — a human-readable newsletter-style summary of what was
  learned, updated, and connected in your wiki over a specified period (day/week/month). Use when
  the user says "what did I learn this week", "give me a digest", "weekly summary", "knowledge
  report", "what's new in my wiki", "/wiki-digest [period]", "summarize my recent learning", or
  wants a readable overview of recent wiki activity. Distinct from wiki-status (which reports
  ingestion delta of sources) — wiki-digest summarizes *knowledge*, not sources.
---

# Wiki Digest — Knowledge Newsletter Generator

> **Link format (per `llm-wiki/SKILL.md` §15 + §13 calibration note 7):** all internal links between wiki pages — body text, `## Related` lists, `relationships:` mirrors, `redirects_to`, dashboards, anything — are emitted as SiYuan native block references `((<doc-id> "display text"))`. SiYuan does **not** parse `[[wikilink]]` markdown; only block references populate the `refs` table, the backlink index, and the global graph view. Resolve doc ids once via `SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000`. The legacy `[[...]]` notation that appears in some examples below is shorthand for the same target — when you actually emit text, write `((id "text"))`.

You are generating a human-readable digest of recent wiki activity: what was learned, what was updated, what themes are emerging, and what's worth reviewing. This skill summarizes *knowledge*, not sources — think of it as a weekly review session, not an ingestion status report.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md` (walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup). This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`), `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths), and `SIYUAN_LINK_FORMAT` (default `wikilink`) for output formatting.
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. This is a read-class skill — any of `r` / `rw` / `rwd` is acceptable.
3. Read `/<SIYUAN_NOTEBOOK_NAME>/_meta/taxonomy` (or the relevant input document) and `/<SIYUAN_NOTEBOOK_NAME>/index` (`fs read`) for context on the notebook's current scope.


## Step 1: Collect Pages Active in the Period

A single SQL query against the notebook block index pulls every live document with `custom-created` and `custom-updated` (parsed from the `ial` column) — no per-page reads needed:

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, ial FROM blocks
  WHERE type='d'
    AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath NOT LIKE '/_meta/%'
    AND hpath NOT LIKE '/_archives/%'
    AND hpath NOT LIKE '/_raw/%'
    AND hpath NOT LIKE '/_staging/%'
    AND hpath NOT LIKE '%/index'
    AND hpath NOT LIKE '%/log'
    AND hpath NOT LIKE '%/hot'
    AND hpath NOT LIKE '%/_insights'
    AND hpath NOT LIKE '/journal/digest-%'
  LIMIT 5000
"
```

Parse `custom-created` and `custom-updated` from each row's `ial`. Classify:
- **New pages**: `custom-created` is within the period
- **Updated pages**: `custom-updated` is within the period but `custom-created` is before it
- **Unchanged**: neither date falls in the period → skip

If fewer than 5 pages were active, note it and offer to widen: *"Only 3 pages were active in the last 7 days — want a monthly digest instead?"* Stop here unless the user says to continue.

For each active page, collect: `title`, `category`, `tags`, `summary` (frontmatter field), `lifecycle`, any `^[ambiguous]` or `^[inferred]` markers in the body.

## Step 2: Identify Themes

From all active pages' tags, tally theme frequency:

```
For each tag across new + updated pages:
  count how many active pages carry it
Sort descending, take top 5
```

Also read `/<SIYUAN_NOTEBOOK_NAME>/_meta/taxonomy.md` (if it exists). Flag any tag from step 1 that **does not appear** in the taxonomy — these are new vocabulary words that emerged this period.

Note which categories grew most (concepts/, entities/, skills/, synthesis/, references/, etc.).

## Step 3: Find Notable New Connections

Scan new and updated pages for cross-category wikilinks — links that bridge different knowledge layers. These are the most intellectually interesting outputs of the period.

For each active page, extract all `[[wikilink]]` targets. Classify each link by the target's category prefix. Flag links that cross categories (e.g., a `concepts/` page linking to an `entities/` page, or a `synthesis/` page bridging two topics).

Rank candidates by interestingness:
- **+3** if the link is across two categories that rarely connect (use `_insights.md` bridge data if available)
- **+2** if the target page is a top-10 hub (per `_insights.md` anchors)
- **+2** if the link appears in a `synthesis/` page (deliberate cross-cutting)
- **+1** if the source page is marked `^[inferred]` (synthesized connection, not directly stated)

Take the top 3–5 connections. Write each as a plain-English sentence: not just "A → B" but *why* the connection is interesting.

## Step 4: Surface Open Threads

Scan active pages and `_raw/` for unresolved work:

- **Drafts**: pages with `lifecycle: draft` or `lifecycle: stub`
- **Ambiguous claims**: count `^[ambiguous]` markers across all active pages (don't list every one — just the count and which pages have the most)
- **Unstaged notes**: count files in `/<SIYUAN_NOTEBOOK_NAME>/_raw/` (anything here hasn't been promoted)
- **Taxonomy gaps**: tags from Step 2 that aren't in `_meta/taxonomy.md`

## Step 5: Choose Recommended Re-reads

From the *existing* (pre-period) pages, identify 2–3 worth revisiting given this week's new context.

Heuristic: find pre-period pages that share the most tags with the active pages from Step 1. These are foundational pages whose topic was extended this period — the new pages build on them but the user may not have revisited the foundation.

Also include any pre-period page that now has 2+ new incoming links from active pages (it just became more connected — a sign it's load-bearing).

Write each recommendation with a concrete reason: *"[[concepts/attention-mechanism]] — your foundational page; three new papers ingested this week all extend it"*, not just the page title.

## Step 6: Generate the Digest

Produce a structured, scannable markdown report. The Headlines section is the most important — it should feel like the opening of a good newsletter, synthesizing actual insight rather than listing page names.

Apply the link format from `llm-wiki/SKILL.md` (Link Format section) using `SIYUAN_LINK_FORMAT`. Default is `[[wikilink]]`.

```markdown
# Wiki Digest — [Period Label]
> [N new pages · M updated pages · period: YYYY-MM-DD to YYYY-MM-DD]

## Headlines

- [Concrete insight #1 — synthesize the actual knowledge, not just "learned about X"]
- [Concrete insight #2]
- [Concrete insight #3]

## New Knowledge

### New pages ([count])
| Page | Category | Summary |
|---|---|---|
| [[concepts/foo]] | concept | One-sentence summary from frontmatter |
| [[entities/bar]] | entity | One-sentence summary |

### Notable updates ([count])
| Page | What changed |
|---|---|
| [[skills/react-hooks]] | Added patterns for useCallback with async effects |

*(If no updates, omit this subsection.)*

## Emerging Themes

- **#[tag]** ([N pages]) — [One sentence on why this topic was active]
- **#[tag]** ([N pages]) — [...]
- **#[NEW TAG]** ([N pages]) ⭐ *New vocabulary — not yet in taxonomy*

Most active category: **[category/]** ([N pages added or updated])

## Key Connections Made

- [[concepts/A]] → [[entities/B]] — [Plain-English reason this connection is interesting]
- [[synthesis/X]] created — bridges [[concepts/Y]] and [[concepts/Z]] for the first time
- *(up to 5 connections)*

## Open Threads

- **Drafts to compile** ([count]): [[concepts/foo]], [[concepts/bar]] — still in draft lifecycle
- **Ambiguous claims**: [N] `^[ambiguous]` markers across [M] pages — run `/wiki-synthesize` to resolve
- **Unstaged notes**: [N] files in `_raw/` — run `/wiki-ingest _raw/` to promote them
- **Taxonomy gaps**: Tags `#newtag1`, `#newtag2` used but not in taxonomy — run `/tag-taxonomy`

*(Omit any subsection where count is 0.)*

## Recommended Re-reads

- [[concepts/X]] — [Specific reason: "3 new papers this week all extend this concept"]
- [[synthesis/Y]] — [Specific reason: "2 new pages created this week reference it"]
- [[skills/Z]] — [Specific reason: "now has 4 new incoming links — it's become a hub"]

---
*Generated by wiki-digest · [TIMESTAMP] · [N pages scanned in <SIYUAN_NOTEBOOK_NAME>]*
```

**Visibility**: If a page is tagged `visibility/pii`, exclude it from all tables and connection lists (but count it in the totals, noted as "+ N private"). If the user explicitly says "include private pages" or "full digest", include them normally.

## Step 7: Output & Optionally Save

**Default (chat output):** Print the digest directly. At the end, ask:
*"Want me to save this as `journal/digest-YYYY-MM-DD.md`?"*

**If user prefixed with "save" or "write"** (e.g., `/wiki-digest save` or "generate and save my weekly digest"):
- Write to `/<SIYUAN_NOTEBOOK_NAME>/journal/digest-YYYY-MM-DD.md` (weekly/monthly) or `journal/digest-YYYY-MM-DD-daily.md` (daily)
- Add frontmatter:
  ```yaml
  ---
  title: "Wiki Digest — [Period Label]"
  category: journal
  tags: [digest, meta/review]
  sources: []
  created: TIMESTAMP
  updated: TIMESTAMP
  summary: "Weekly knowledge digest: [N new, M updated pages]. Top themes: [tag1], [tag2]."
  ---
  ```
- Update `/<SIYUAN_NOTEBOOK_NAME>/index` with the new entry under Journal
- Do **not** add to `/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest` (digests aren't source ingestions)

Either way, append to `/<SIYUAN_NOTEBOOK_NAME>/log`:
```
- [TIMESTAMP] DIGEST period="7d" new_pages=N updated_pages=M themes=T connections=C saved=false
```

## Edge Cases

| Situation | Handling |
|---|---|
| Fewer than 5 active pages | Offer to widen the period; proceed only if user confirms |
| Empty notebook (no pages at all) | Tell the user to run an ingest first; stop |
| No `_meta/taxonomy.md` | Skip taxonomy gap check; omit that line from Open Threads |
| No `_insights.md` | Skip hub-based scoring in Step 3; still produce connections section |
| All pages are `visibility/pii` | Report "N private pages active this period" with no details; offer full mode |
| Period spans a wiki rebuild | Note it in the digest: "Wiki was rebuilt during this period — page dates reflect post-rebuild state" |

## Notes

- **Headlines are the payoff.** Don't list page titles — synthesize the actual learning. If someone learned about attention mechanisms this week, the headline should capture the insight, not just say "added 3 transformer pages".
- **Be concrete about re-reads.** "This page is relevant" is useless. "3 of this week's papers all cite the same claim in this page" is actionable.
- **This skill only reads.** The only writes are the optional journal page, and the `/<SIYUAN_NOTEBOOK_NAME>/log` append. It does not modify existing wiki pages.
- **Don't duplicate wiki-status.** If the user asks "what needs ingesting" or "what's the delta", route to `wiki-status`. This skill answers "what did I learn", not "what's pending".
