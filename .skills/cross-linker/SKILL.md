---
name: cross-linker
description: >
  Scan the SiYuan-backed wiki and automatically discover missing cross-references between pages.
  Use this skill when the user says "link my pages", "find missing links", "cross-reference",
  "connect my wiki", "add wikilinks", "what pages should be linked", or after any large ingestion
  to ensure new pages are woven into the existing knowledge graph. Also trigger when the user
  mentions "orphan pages" in the context of wanting to connect them, or says things like
  "my wiki feels disconnected" or "pages aren't linked well". This is a write-heavy skill —
  it actually modifies pages to add links, unlike wiki-lint which just reports issues.
---

# Cross-Linker — Automated Wiki Cross-Referencing

You are weaving the wiki's knowledge graph tighter by finding and inserting missing `[[wikilinks]]` between pages that should reference each other but currently don't. Every read and every write goes through `siyuan-sisyphus`.

**Follow the Retrieval Primitives table in `llm-wiki/SKILL.md`.** Build the registry in Step 1 from a single `query_sql` over the `ial` column — never from full page reads. Reserve `fs read` for the unlinked-mention detection pass, and even there, only read pages whose summaries/titles make them plausible link targets. Blind full-notebook reads are what this framework exists to avoid.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md` (walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup). This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`), `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths), and `SIYUAN_LINK_FORMAT` (default: `wikilink`).
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. **Halt unless permission is `rwd`** — this skill writes to many pages and the typed-relationships frontmatter pass requires updating both the body and `custom-*` attributes.
3. Read `/<SIYUAN_NOTEBOOK_NAME>/index` to understand recent ingest scope (focus linking effort on new pages):

   ```
   siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/index"
   ```

When inserting links in Step 4, apply the link format from `llm-wiki/SKILL.md` (Link Format section) using the `SIYUAN_LINK_FORMAT` value. When `SIYUAN_LINK_FORMAT=markdown`, compute the relative path from the **document being edited** to the target document (no file extensions — SiYuan documents have no `.md`).

## Step 1: Build the Page Registry

Pull every wiki page's metadata in one query — the `ial` column carries `custom-title`, `custom-aliases`, `custom-tags`, `custom-category`, `custom-summary`, `custom-tier` etc., so a single round-trip replaces what filesystem-backed forks did with a vault-wide grep:

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, name, ial FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath NOT LIKE '/_%'
  LIMIT 1000
"
```

The `hpath NOT LIKE '/_%'` clause filters out `_archives/`, `_meta/`, `_raw/`, `_staging/`, `_insights/`, etc. — never link into archived or system documents.

Parse the `ial` field for each row. Build a lookup table:

```
hpath → {
  doc_id,           # for backlinks lookup later
  name,             # last segment of hpath, defaults to title
  title,            # custom-title from ial
  aliases,          # custom-aliases (comma-separated)
  tags,             # custom-tags (comma-separated)
  category,         # custom-category, fallback to first hpath segment
  summary,          # custom-summary
  tier,             # custom-tier (core | supporting | peripheral)
}
```

This is your "vocabulary" — every entry is a valid wikilink target. The doc id is captured here once so we can call `search get_backlinks` on each page later without an extra `document lookup`.

## Step 2: Scan for Missing Links

For each page in the registry (or, in incremental mode, only pages updated since the last cross-linker run — see "Incremental mode" below):

1. **Read the page body** — `fs read --path "/<SIYUAN_NOTEBOOK_NAME>/<hpath>"`. CLI auto-paginates long bodies.
2. **Extract existing wikilinks** — find all `[[...]]` references already present in the body. Don't bother building this from `get_backlinks`; that gives you incoming, not outgoing.
3. **Cheap test for unlinked mentions** — for each candidate target in the registry (skip self), check if any of these strings appear in the body without already being inside a `[[...]]`:
   - The target's `name` (last hpath segment)
   - The target's `title` (from `custom-title`)
   - Each comma-separated entry in the target's `aliases`
4. **Tag- / category-based candidates** — for the current page's tags, find other pages sharing ≥ 2 tags. For its category, find pages in adjacent layers (`concepts ↔ entities`, `skills ↔ synthesis`) that share at least one tag. These are weaker signals; they get scored lower in Step 3.

### Matching Rules

- **Case-insensitive matching** for names (e.g., "my-project" matches a page whose `name` is `MyProject`).
- **Diacritic-insensitive matching** — normalize both the target string and the body text with Unicode NFKD (decompose accented characters to base + combining marks, strip combining marks) before comparing. So body text "Muller" matches a page `[[entities/müller]]` and vice versa.
- **Skip self-references** — a page shouldn't link to itself.
- **Skip common words** — don't link "the", "and", generic terms. Only match on distinctive names. Specifically: skip any candidate whose `name` or any alias is fewer than 4 characters or matches a stoplist of common English words.
- **Prefer the shortest unambiguous wikilink path** — use `[[<name>]]` not `[[<full-hpath>]]` when the name is unique across the registry. If two pages share the same last segment, fall back to the full hpath.
- **Don't link inside fenced code blocks** or YAML frontmatter — strip these from the body before scanning.
- **Don't double-link** — if the target already appears in the body's existing `[[...]]` set, skip.

### Incremental mode

If `cross-linker` has run before, the manifest's `_meta.cross_linker.last_run` records the timestamp. In incremental mode, scope the registry pass to pages where `blocks.updated > last_run`:

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, name, ial, updated FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath NOT LIKE '/_%'
    AND updated > <last_run_iso>
  LIMIT 200
"
```

Newly-changed pages still get checked against the **full** registry of potential targets, just not the other direction. This is the typical post-ingest run.

## Step 3: Score and Rank Suggestions

Not every possible link is worth adding. Score each candidate, then tag with a confidence label.

### Scoring

| Signal | Points | Example |
|---|---|---|
| **Exact name match in text** | +4 | "MyProject" appears in body text → link to `[[projects/my-project/my-project]]` |
| **Shared tags (2+)** | +2 | Both tagged `ai, agent` but no link between them |
| **Same project, no link** | +2 | Both under `/projects/my-project/` but don't reference each other |
| **Mentioned entity/concept** | +2 | Page mentions "knowledge graphs" → link to `[[concepts/knowledge-graphs]]` |
| **Cross-category connection** | +2 | Source is in `/concepts/`, target is in `/entities/` (or `/skills/` ↔ `/synthesis/`) — different knowledge layers make this link more architecturally valuable |
| **Peripheral→hub reach** | +2 | Source page has ≤ 2 outgoing links (peripheral) but target has ≥ 8 incoming via `get_backlinks` (hub) — connecting a loose page to a load-bearing concept |
| **Partial name match** | +1 | "graph" appears but page is `knowledge-graphs` — plausible but ambiguous |

The peripheral→hub signal needs `search get_backlinks --id <target-doc-id> --mode both` to count incoming links per target. Cache that count per target across the run; you call it at most once per target.

### Confidence labels

| Score | Label | Action |
|---|---|---|
| ≥ 6 | **EXTRACTED** | Link is effectively certain — exact mention or very strong match. Apply inline. |
| 3–5 | **INFERRED** | Reasonable inference — shared context, cross-category, peripheral→hub. Apply inline or as Related section. |
| 1–2 | **AMBIGUOUS** | Weak or partial match. Skip unless user specifically asks to connect loose pages. |

Only act on **EXTRACTED** and **INFERRED** candidates. Include the confidence label in the Cross-Link Report so the user can review INFERRED links before trusting them.

## Step 4: Apply Links

For each page with missing links, build the merged body **in memory**, then write it back with one `fs write --overwrite` per page. Multi-line body rewrites must use `fs write` — `block update` truncates multi-paragraph markdown.

### 4a: Inline linking (preferred)

Find the first natural mention of the term in the body text and wrap it in wikilinks:

**Before:**
```markdown
This project uses knowledge graphs to connect entities.
```

**After:**
```markdown
This project uses [[concepts/knowledge-graphs|knowledge graphs]] to connect entities.
```

Use the `[[path|display text]]` form when the wikilink path differs from the display text. SiYuan parses `[[X]]` markdown natively when the link target document exists.

### 4b: Related section (fallback)

If the term isn't mentioned naturally in the body but the pages are semantically related (shared tags, same project), add a `## Related` section at the bottom of the page:

```markdown
## Related

- [[projects/my-project/my-project]] — Also uses AI agents for research automation
- [[concepts/knowledge-graphs]] — Core technique used in this project
```

If a `## Related` section already exists, append to it. Don't duplicate existing entries.

### 4c: Infer and write relationship type

For every EXTRACTED or INFERRED link added (inline or related section), infer a semantic relationship type from the surrounding sentence context and write it to the page's `relationships:` YAML frontmatter block. Skip AMBIGUOUS links.

**Type inference rules** — scan the sentence containing the mention (or, for related-section links, the page title and shared-tag context):

| Sentence pattern | Inferred type |
|---|---|
| "X extends / builds on / generalises Y" | `extends` |
| "X implements / is an implementation of Y" | `implements` |
| "X contradicts / opposes / refutes / is at odds with Y" | `contradicts` |
| "X is derived from / based on / adapted from Y" | `derived_from` |
| "X uses / relies on / depends on / requires Y" | `uses` |
| "X replaces / supersedes / deprecates Y" | `replaces` |
| Shared tags or cross-category inference with no directional cue | `related_to` |

If the surrounding context is ambiguous or the link came from shared-tag matching (no in-body mention), default to `related_to`.

**Writing the block:**

Read the page's YAML frontmatter from the body. If a `relationships:` block already exists, append new entries without duplicating existing targets. If absent, add it after `aliases:` (or after `tags:` when `aliases:` is missing).

```yaml
relationships:
  - target: "[[concepts/knowledge-graphs]]"
    type: uses
```

Always use wikilink form (`[[path/to/page]]`) for `target` values in the `relationships:` YAML — regardless of `SIYUAN_LINK_FORMAT`. Body content honours `SIYUAN_LINK_FORMAT`; frontmatter properties always use wikilink syntax so that downstream parsers (`wiki-export`, `wiki-status` insights) can rely on a single shape.

Only add entries for links added in this cross-linker run — do not touch typed entries that were already present.

After writing the body, mirror the new fields into custom attributes via `document set-attr`:

```
siyuan-sisyphus document set-attr \
  --id <doc-id> \
  --attrs-json '{"custom-relationships":"<compact-json-of-relationships>","custom-updated":"<TIMESTAMP>"}'
```

The `custom-relationships` attribute is a compact JSON string of the `relationships` list — it's what `wiki-status` insights mode and `wiki-query` read for cheap relationship traversal without parsing YAML.

## Step 5: Score Misc Page Affinity

After the main linking pass, update affinity scores for all pages in `/misc/` (pages whose `custom-promotion-status=misc` in `ial`, or whose hpath starts with `/misc/`).

For each misc page:

1. **Collect outgoing links** — all `[[wikilinks]]` in the page body.
2. **Collect incoming links** via the SiYuan backlink index:

   ```
   siyuan-sisyphus search get_backlinks --id <misc-doc-id> --mode both
   ```

   This is single-call O(1) and replaces the filesystem grep that other forks did.
3. For each linked page (both directions), check its project membership: it lives under `/projects/<project>/` OR has `custom-project=<name>` in `ial`.
4. Group by project and sum: `outgoing_links + incoming_links`.
5. Update `affinity` on the misc page (frontmatter + custom attribute):

   ```yaml
   affinity:
     siyuan-wiki: 3
     another-project: 1
   ```

   ```
   siyuan-sisyphus document set-attr \
     --id <misc-doc-id> \
     --attrs-json '{"custom-affinity":"siyuan-wiki:3,another-project:1"}'
   ```

6. If any project's score ≥ 3: flag this page as a **promotion candidate** and record it for the report.

**Efficiency note:** misc pages need full body reads (for outgoing link extraction). Other pages stay as registry rows — backlink sums come from `get_backlinks`, not `fs read`.

## Step 6: Report

Present a summary:

```markdown
## Cross-Link Report

### Links Added: 23 across 12 pages

| Page | Links Added | Confidence | Placement | Relationship Types |
|---|---|---|---|---|
| `/projects/my-project/my-project` | 3 | EXTRACTED | 2 inline, 1 related | uses ×2, related_to ×1 |
| `/entities/jane-doe` | 5 | INFERRED | 3 inline, 2 related | extends ×1, uses ×3, related_to ×1 |
| ... | | | | |

### Orphan Pages Remaining: 2
- `/references/foo` — no incoming or outgoing links found
- `/concepts/bar` — could not find related pages

### Misc Promotion Candidates: N
Pages in `/misc/` that have ≥ 3 connections to a single project — ready to be promoted:

| Page | Top Project | Score |
|---|---|---|
| `/misc/web-martinfowler-articles-microservices` | `siyuan-wiki` | 4 |

To promote: move the page to `/projects/<project-name>/references/` (`fs mv`) and update all backlinks (SiYuan handles wikilink reciprocity automatically once the document moves).

### Pages Skipped: 3
- `/index`, `/log`, `/hot` — special documents
- `/_archives/*` — archived content (filtered out via hpath NOT LIKE '/_%')
```

## Step 7: Update Log, Hot, Manifest

Append to `/<SIYUAN_NOTEBOOK_NAME>/log` via `block append` (use the cached log doc id from manifest's `_meta.cached_doc_ids`):

```
siyuan-sisyphus block append \
  --parent-id <log-doc-id> \
  --data-type markdown \
  --data "- [<TIMESTAMP>] CROSS_LINK pages_scanned=N links_added=M typed_relations_written=T pages_modified=P orphans_remaining=Q misc_affinity_updated=R promotion_candidates=S"
```

Update `/<SIYUAN_NOTEBOOK_NAME>/hot` — read it, rewrite the **Recent Activity** section to keep only the last 3 operations and prepend something like "Cross-linked 23 mentions across 12 pages; 2 orphans remain.", refresh `updated`, then `fs write --overwrite`.

Persist the run timestamp into the manifest's `_meta.cross_linker.last_run` field so the next incremental run can scope its registry pass:

```
siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest"
# parse JSON, set _meta.cross_linker.last_run = "<TIMESTAMP>", re-fence, then:
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest" --overwrite --markdown "<rebuilt-body>"
```

## Tips

- **Run after every ingest.** New pages are almost always poorly connected. This is the fix.
- **Be conservative with inline links.** Only link the first natural mention, not every occurrence.
- **Don't touch pages under `/_archives/`, `/_staging/`, `/_raw/`.** Those are frozen / staging content — the registry's `hpath NOT LIKE '/_%'` filter already handles this.
- **Respect existing structure.** If a page carefully curates its links in a `## Key Concepts` section, add to that section rather than creating a separate `## Related`.
- **Entity pages are link magnets.** An entity like `/entities/jane-doe` should be linked from almost every project page. Prioritize these — score them with the peripheral→hub bonus aggressively.
- **Index is eventually consistent.** Right after `fs write` to a page, the new `[[wikilink]]` may not yet appear in `search fulltext` results, but `search get_backlinks` reflects the new edges as soon as the write returns. If the next step needs to confirm a link was indexed, prefer `get_backlinks` over `fulltext`.
