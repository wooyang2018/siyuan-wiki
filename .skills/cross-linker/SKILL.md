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

> **Link format (per `llm-wiki/SKILL.md` §15 + §13 calibration note 7):** all internal links between wiki pages — body text, `## Related` lists, `relationships:` mirrors, `redirects_to`, dashboards, anything — are emitted as SiYuan native block references `((<doc-id> "display text"))`. SiYuan does **not** parse `[[wikilink]]` markdown; only block references populate the `refs` table, the backlink index, and the global graph view. Resolve doc ids once via `SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000`. The legacy `[[...]]` notation that appears in some examples below is shorthand for the same target — when you actually emit text, write `((id "text"))`.

You are weaving the wiki's knowledge graph tighter by inserting **SiYuan native block references** between pages that should reference each other but currently don't. Every read and every write goes through `siyuan-sisyphus`.

**Critical syntax note (see `llm-wiki/SKILL.md` §13 calibration note 7 and §15 Link Format):** SiYuan does **not** parse `[[wikilink]]` markdown. The only syntax that produces a real graph edge — visible in `search get_backlinks`, in the `refs` SQL table, and in the SiYuan global graph view — is the block reference `((<doc-id> "display text"))`. This skill emits exclusively that form. Any earlier reference in this codebase to "[[wikilinks]]" is historical; treat it as a synonym for "block reference" and emit `((id "text"))`.

**Follow the Retrieval Primitives table in `llm-wiki/SKILL.md`.** Build the registry in Step 1 from a single `query_sql`. Reserve `fs read` for the unlinked-mention detection pass.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md`. This gives `SIYUAN_NOTEBOOK_ID` and `SIYUAN_NOTEBOOK_NAME`. `SIYUAN_LINK_FORMAT` is read for back-compat but does not change behaviour — all body links are block references.
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --id "<SIYUAN_NOTEBOOK_ID>"`. **Halt unless permission is `rwd`** — this skill writes to many pages.
3. Read `/<SIYUAN_NOTEBOOK_NAME>/index` to understand recent ingest scope:
   ```
   siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/index"
   ```

## Step 1: Build the Page Registry

Pull every wiki page's `(id, hpath, name)` triple in one query. This is your "vocabulary" — every entry is a valid block-reference target.

```
siyuan-sisyphus search query_sql --sql "
  SELECT id, hpath, name FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
  LIMIT 5000
"
```

**Do not** add `AND hpath NOT LIKE '/_%'` to the SQL: per `llm-wiki/SKILL.md` §13 calibration note 8, SiYuan's permission filter silently strips results when the predicate starts with `/_`. Pull the full list and filter `not hpath.startswith('/_')` on the client side. The same goes for `LIKE '%pattern%'` against the `ial` column — see §13 note 4.

For each row, attach metadata via `block get-attrs --id <doc-id>` for `custom-title`, `custom-aliases`, `custom-tags`, `custom-category`, `custom-tier`. These per-doc calls are O(N) but each one is cheap; cache the result for the rest of the run.

Build the lookup table:

```
hpath -> { doc_id, name, title, aliases, tags, category, tier }
```

### ALIAS_MAP — the manual override layer

Some link targets need surface forms that don't appear in `name` or `aliases` because they're long compound phrases or stylised renderings. For example, `/synthesis/git-ai技术全景` should also catch the body phrase "git+AI 技术全景"; `/references/Agent-记忆系统调研报告` should catch "记忆系统" alone. Maintain an in-memory `ALIAS_MAP` of `{phrase: hpath}` overrides; persist promising entries to `_meta/manifest._meta.cross_linker.alias_map` for the next run to seed.

ALIAS_MAP entries take precedence over name/title matching. Keep the map small (< 50 entries); when it grows beyond that, the underlying pages probably need their `custom-aliases` updated instead.

## Step 2: Scan for Missing Links

For each page in the registry (or, in incremental mode, only pages updated since the last cross-linker run):

1. **Read the page body** — `fs read --path "/<SIYUAN_NOTEBOOK_NAME>/<hpath>"`.
2. **Mask non-prose regions** before any matching:
   - Fenced code blocks (triple-backtick … triple-backtick)
   - Inline code (single-backtick … single-backtick)
   - Existing block references — regex `\(\(([0-9]{14}-[a-z0-9]{7})\s+"([^"]+)"\)\)` — replace with placeholder tokens
   - The auto-generated YAML frontmatter SiYuan stacks at the top of every page (per §13 note 5)
3. **Extract the set of existing outgoing references** from the unmasked block-ref regex — these doc ids must NOT be re-linked from this page (one link per target per page is enough; the graph edge counts once).
4. **Cheap test for unlinked mentions** — for each candidate target (skip self, skip already-linked), check if any of these strings appear in the masked body: `name`, `title`, each comma-separated entry in `aliases`, any phrase in `ALIAS_MAP` resolving to this hpath.
5. **Tag- / category-based candidates** — for the current page's tags, find other pages sharing ≥ 2 tags. For its category, find pages in adjacent layers (`concepts ↔ entities`, `skills ↔ synthesis`) sharing at least one tag. Weaker signals; lower score in Step 3.

### Matching Rules

- **Case-insensitive matching** for names.
- **Diacritic-insensitive matching** — Unicode NFKD normalize both sides, strip combining marks.
- **Skip self-references**.
- **Skip common words** — name or alias < 4 chars, or in a stoplist of common English / Chinese particles.
- **Don't double-link** — if the target already appears in the page's existing block-reference set, skip.
- **Apply replacements right-to-left** — sort all replacement positions descending by start offset and apply in that order, so earlier offsets are not invalidated by length deltas from later inserts.
- **Cap each page at 8–10 links** — beyond that the prose becomes link-noise. Pick the highest-scoring candidates from Step 3 and drop the rest.

### Incremental mode

If `cross-linker` has run before, the manifest's `_meta.cross_linker.last_run` records the timestamp. Scope the registry pass to pages where `blocks.updated > last_run` (filter `_*` prefixes client-side).

## Step 3: Score and Rank Suggestions

| Signal | Points | Example |
|---|---|---|
| **Exact name / title / alias match in text** | +4 | "git-ai技术全景" appears in body |
| **ALIAS_MAP override hit** | +4 | "记忆系统" maps to `/references/Agent-记忆系统调研报告` |
| **Shared tags (2+)** | +2 | Both tagged `ai, agent` but no link between them |
| **Same project, no link** | +2 | Both under `/projects/my-project/` but don't reference each other |
| **Cross-category connection** | +2 | Source in `/concepts/`, target in `/entities/` |
| **Peripheral→hub reach** | +2 | Source ≤ 2 outgoing, target ≥ 8 incoming via `get_backlinks` |
| **Partial name match** | +1 | "graph" appears but page is `knowledge-graphs` |

The peripheral→hub signal needs `search get_backlinks --id <target-doc-id> --mode both`. Cache that count per target across the run.

| Score | Label | Action |
|---|---|---|
| ≥ 6 | **EXTRACTED** | Apply inline. |
| 3–5 | **INFERRED** | Apply inline or as Related section. |
| 1–2 | **AMBIGUOUS** | Skip. |

## Step 4: Apply Links

Build the merged body **in memory**, then write it back with one `fs write --overwrite` per page. Multi-line body rewrites must use `fs write` — `block update` truncates multi-paragraph markdown.

### 4a: Inline linking (preferred)

Find the first natural mention of the term in the body text and wrap it in a block reference. Apply replacements right-to-left.

**Before:**
```markdown
This project uses knowledge graphs to connect entities.
```

**After:**
```markdown
This project uses ((20260525220651-4ptqo4v "knowledge graphs")) to connect entities.
```

The 14-digit-dash-7-char id comes from the registry built in Step 1. The display text is whatever phrase appeared in the body — preserve the user's wording.

### 4b: Related section (fallback)

If the term isn't mentioned naturally but the pages are semantically related, add a `## Related` section at the bottom:

```markdown
## Related

- ((20260525220644-9rpxnqo "git-ai 技术全景")) — Also covers AI-driven development workflows
- ((20260525220651-4ptqo4v "knowledge graphs")) — Core technique used here
```

If `## Related` already exists, append. Don't duplicate by doc id.

### 4c: Infer and write relationship type

For every EXTRACTED or INFERRED link, infer a semantic relationship type from the surrounding sentence and write it to `custom-relationships`. Skip AMBIGUOUS links.

| Sentence pattern | Inferred type |
|---|---|
| "X extends / builds on / generalises Y" | `extends` |
| "X implements / is an implementation of Y" | `implements` |
| "X contradicts / opposes / refutes Y" | `contradicts` |
| "X is derived from / based on Y" | `derived_from` |
| "X uses / relies on / depends on Y" | `uses` |
| "X replaces / supersedes / deprecates Y" | `replaces` |
| Shared tags or cross-category, no directional cue | `related_to` |

There is no in-body YAML frontmatter (per §13 notes 5+6 — SiYuan auto-generates frontmatter and a level-0 title; the body is content only). All metadata lives in `custom-*` block attributes:

```
siyuan-sisyphus block set-attrs \
  --id <doc-id> \
  --attrs '{"custom-relationships":"<compact-json>","custom-updated":"<TIMESTAMP>"}'
```

Compact JSON:

```json
[{"target":"20260525220651-4ptqo4v","title":"knowledge graphs","type":"uses"}]
```

Read existing `custom-relationships`, deserialize, append new entries, re-serialize, write back.

## Step 5: Score Misc Page Affinity

For each page in `/misc/` (or `custom-promotion-status=misc`):

1. Collect outgoing block references from the body.
2. Collect incoming via `search get_backlinks --id <misc-doc-id> --mode both`.
3. Group linked pages by project (under `/projects/<project>/` or `custom-project=<name>`).
4. Update `custom-affinity`:
   ```
   siyuan-sisyphus block set-attrs --id <misc-doc-id> \
     --attrs '{"custom-affinity":"siyuan-wiki:3,another-project:1"}'
   ```
5. Project score ≥ 3 → flag as **promotion candidate**.

## Step 6: Report

```markdown
## Cross-Link Report

### Links Added: 23 across 12 pages (cap=10 per page)

| Page | Links Added | Confidence | Placement | Relationship Types |
|---|---|---|---|---|
| `/synthesis/git-ai技术全景` | 4 | EXTRACTED | inline | uses ×3, related_to ×1 |
| `/references/git-svn知识全面介绍` | 3 | EXTRACTED | inline | derived_from ×1, uses ×2 |

### Edges in `refs` table: 40

### Orphan Pages Remaining: 2
### Misc Promotion Candidates: N
### Pages Skipped: 3 (special docs + `/_*` prefixes)
```

Verify edge count via the `refs` table directly (always with `box=` per §13 note 9):

```
siyuan-sisyphus search query_sql --sql "
  SELECT def_block_id, block_id, root_id FROM refs
  WHERE box='<SIYUAN_NOTEBOOK_ID>'
  LIMIT 1000
"
```

`COUNT(*)` is filtered (note 3), so pull rows and count client-side.

## Step 7: Update Log, Hot, Manifest

```
siyuan-sisyphus block append --parent-id <log-doc-id> --data-type markdown \
  --data "- [<TIMESTAMP>] CROSS_LINK pages_scanned=N links_added=M typed_relations_written=T pages_modified=P orphans_remaining=Q misc_affinity_updated=R promotion_candidates=S"
```

Update `/hot` (no `# H1`, no YAML frontmatter — see §13 notes 5+6). Persist run metadata to `_meta/manifest._meta.cross_linker.{last_run, alias_map}`.

## Tips

- **Run after every ingest.** New pages are almost always poorly connected.
- **Be conservative with inline links.** Only link the first natural mention.
- **Don't touch `/_archives/`, `/_staging/`, `/_raw/`, `/_meta/`.** Filter client-side after the full registry pull.
- **Respect existing structure.** If a page curates links in a `## Key Concepts` section, add to that section.
- **Entity pages are link magnets.** Aggressively score them with the peripheral→hub bonus.
- **Index is eventually consistent.** After `fs write`, prefer `search get_backlinks` and the `refs` table over `fulltext` for edge verification.
- **Empirical baseline (hive-method 16-doc run).** First pass produced 17 edges, second pass produced 23 edges, total `refs` table = 40 edges including the structural fan-out from `/index` (16) and `/hot` (14). A healthy small wiki should reach roughly `1.5 × num_docs` real edges (excluding `/index` and `/hot`); below `0.5 × num_docs` indicates the wiki is still mostly disconnected and needs more anchor entries in `ALIAS_MAP`.
