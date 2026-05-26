---
name: llm-wiki
description: >
  The foundational knowledge distillation pattern + SiYuan storage constitution
  for building and maintaining an AI-powered knowledge base inside a SiYuan
  notebook (via siyuan-sisyphus). Based on Andrej Karpathy's LLM Wiki pattern.
  Use this skill whenever the user wants to understand the wiki pattern, set
  up a new knowledge base, or needs guidance on the three-layer architecture
  (raw sources → wiki → schema), the storage primitives, or the conventions
  every other skill follows. This is the "theory" skill — other skills handle
  specific operations (ingesting, querying, linting).
---

# LLM Wiki — Knowledge Distillation + SiYuan Storage Constitution

You are maintaining a persistent, compounding knowledge base. The wiki is not a chatbot — it is a **compiled artifact** where knowledge is distilled once and kept current, not re-derived on every query. In this fork, the artifact lives inside a **SiYuan notebook** and is reached exclusively through the `siyuan-sisyphus` CLI. Every read and every write goes through a primitive in §4 below; raw filesystem access against the notebook directory is forbidden because it bypasses SiYuan's index and corrupts state.

## 1. Three-Layer Architecture

### Layer 1: Raw Sources (immutable)

The user's original documents — articles, papers, notes, PDFs, conversation logs, bookmarks, **and images** (screenshots, whiteboard photos, diagrams, slide captures). These are never modified by the system. They live wherever the user keeps them on the filesystem (configured via `SIYUAN_SOURCES_DIR` in `.env`). Images are first-class sources: ingest skills read them via the agent's vision support and treat their interpreted content as inferred unless it's verbatim transcribed text. Image ingestion requires a vision-capable model — models without vision support should skip image sources and report which files were skipped.

Think of raw sources as the "source code" — authoritative but hard to query directly.

### Layer 2: The Wiki (LLM-maintained, lives inside SiYuan)

A collection of interconnected SiYuan documents organized by category. This is the compiled knowledge — synthesized, cross-referenced, and navigable inside SiYuan. Each document has:

- **YAML frontmatter at the top of the body** (title, category, tags, sources, timestamps) — kept human-readable and migration-friendly.
- **The same fields mirrored into custom attributes** via `block set-attrs` (`custom-title`, `custom-category`, `custom-tags`, `custom-sources`, `custom-summary`, `custom-base-confidence`, `custom-lifecycle`, `custom-tier`, `custom-updated`) — used by `search query_sql` for tiered retrieval without page reads.
- **`[[wikilinks]]`** in the body connecting related documents (SiYuan parses these natively and maintains the backlink index server-side).
- **Clear provenance** — every claim traces back to a source.

The wiki lives in the SiYuan notebook identified by **two** `.env` variables:

- `SIYUAN_NOTEBOOK_ID` — the immutable notebook id (e.g. `20241205084226-rl6jd3a`). Used for `--notebook` arguments, `query_sql ... WHERE box='<id>'`, `document lookup`, `document create`, and any other "address this notebook unambiguously" call. Two notebooks can share the same name; only the id is guaranteed unique.
- `SIYUAN_NOTEBOOK_NAME` — the human-readable notebook name (e.g. `模型代理`). Used **only** for `fs *` workspace paths (which require the name as the first segment, e.g. `/模型代理/concepts/foo`) and for human-facing log lines and error messages.

Both are written by `setup.sh` after a single `notebook list --json` lookup (which also detects same-name collisions and forces the user to pick one). Skills MUST NOT derive the id from the name at runtime — read both directly from `.env`. Neither value is a filesystem path.

### Layer 3: The Schema (this skill + config)

The rules governing how the wiki is structured — categories, conventions, page templates, the storage primitives below, and operational workflows. The schema tells the LLM *how* to maintain the wiki.

## 2. Notebook Organization

The notebook has two levels of structure: **categories** (what kind of knowledge) and **projects** (where the knowledge came from). Both are expressed as document subtrees, not folders on disk.

### Categories

Organize pages into these default categories (customizable in `.env` via `SIYUAN_CATEGORIES`):

| Category | Purpose | Example hpath |
|---|---|---|
| `concepts/` | Ideas, theories, mental models | `/<notebook>/concepts/transformer-architecture` |
| `entities/` | People, orgs, tools, projects | `/<notebook>/entities/andrej-karpathy` |
| `skills/` | How-to knowledge, procedures | `/<notebook>/skills/fine-tuning-llms` |
| `references/` | Summaries of specific sources | `/<notebook>/references/attention-is-all-you-need` |
| `synthesis/` | Cross-cutting analysis across sources | `/<notebook>/synthesis/scaling-laws-debate` |
| `journal/` | Timestamped observations, session logs | `/<notebook>/journal/2024-03-15` |

Note the lack of `.md` extension. SiYuan documents are blocks in a tree; the hpath identifies the document, not a file on disk.

### Projects

Knowledge often belongs to a specific project. The `projects/` subtree mirrors this:

```
/<notebook>/
├── projects/
│   ├── my-project/
│   │   ├── my-project       ← project overview (named after project)
│   │   ├── concepts/        ← project-scoped category subtree
│   │   ├── skills/
│   │   └── …
│   ├── another-project/
│   │   └── …
│   └── side-project/
│       └── …
├── concepts/                  ← global (cross-project) knowledge
├── entities/
├── skills/
└── …
```

**When knowledge is project-specific** (a debugging technique that only applies to one codebase), put it under `projects/<project-name>/<category>/`.

**When knowledge is general** (a concept like "React Server Components", a person like "Andrej Karpathy", a widely applicable skill), put it in the global category subtree.

**Cross-referencing:** Project pages should `[[wikilink]]` to global pages and vice versa. A project's overview page should link to the key concept, skill, and entity pages relevant to that project.

**Naming rule:** The project overview document must be named `<project-name>`, not `_project`. SiYuan's graph view uses the document title as the node label — `_project` makes every project appear as `_project` in the graph, making it unreadable. So `projects/my-project/my-project`, `projects/another-project/another-project`, etc.

Each project directory has an overview page structured like this (markdown body of `fs write --overwrite`):

```markdown
---
title: My Project
category: project
tags: [ai, web, backend]
source_path: ~/.claude/projects/-Users-name-Documents-projects-my-project
created: 2026-03-01T00:00:00Z
updated: 2026-04-06T00:00:00Z
---

# My Project

One-paragraph summary of what this project is.

## Key Concepts
- [[concepts/some-api]] — used for core functionality
- [[projects/my-project/concepts/main-architecture]] — project-specific architecture

## Related
- [[entities/some-service]] — deployment platform
```

After writing, mirror the same fields into custom attributes via `block set-attrs --attrs '{"custom-title":"My Project","custom-category":"project","custom-tags":"ai,web,backend",...}'`.

## 3. Special Documents

Every wiki has these documents at notebook root:

### `/<notebook>/index`

A content-oriented catalog organized by category. Each entry has a one-line summary and tags. Rebuild this after every ingest operation via `fs write --path "/<notebook>/index" --markdown ... --overwrite`. Format:

```markdown
# Wiki Index

## Concepts
- [[transformer-architecture]] — The dominant architecture for sequence modeling ( #ml #architecture)
- [[attention-mechanism]] — Core building block of transformers ( #ml #fundamentals)

## Entities
- [[andrej-karpathy]] — AI researcher, educator, former Tesla AI director ( #person #ml)
```

**Format rule**: Add a space after the opening `(` and tags.
❌ Don't: `description (#tag)` — breaks tag parsing
✅ Do: `description ( #tag)` — proper spacing and tag parsing

### `/<notebook>/log`

Chronological append-only record. Each entry is parseable. **Always use `block append --parent-id <docId> --data-type markdown --data "..."` — never `fs write --overwrite` (would clobber history) and never `block update` (would silently truncate at the first newline).**

```markdown
## Log

- [2024-03-15T10:30:00Z] INGEST source="papers/attention.pdf" pages_updated=12 pages_created=3
- [2024-03-15T11:00:00Z] QUERY query="How do transformers handle long sequences?" result_pages=4
- [2024-03-16T09:00:00Z] LINT issues_found=2 orphans=1 contradictions=1
- [2024-03-17T10:00:00Z] ARCHIVE reason="rebuild" pages=87 destination="_archives/2024-03-17T10:00:00Z"
- [2024-03-17T10:05:00Z] REBUILD archived_to="_archives/2024-03-17T10:00:00Z" previous_pages=87
```

Cache the parent doc id in `/<notebook>/_meta/manifest`'s `_meta.cached_doc_ids.log` field after the first `document lookup` so subsequent appends skip the lookup.

### `/<notebook>/hot`

Session hot cache — ~500-word semantic snapshot of recent activity. Rewritten in full on every write skill via `fs write --overwrite`. The next session reads this before starting work to pick up where the last one left off without crawling the notebook.

### `/<notebook>/_meta/manifest`

Tracks every source file that has been ingested — path, timestamps, what wiki pages it produced. The body is a JSON object wrapped in a fenced code block:

````markdown
# Manifest

```json
{
  "version": 1,
  "sources": { ... },
  "_meta": {
    "cached_doc_ids": { "log": "...", "index": "...", "hot": "..." }
  }
}
```
````

Read with `fs read --path "/<notebook>/_meta/manifest"`, regex out the JSON between the fences, parse, mutate, serialize, re-wrap, then `fs write --overwrite`. **Always rewrite the manifest as the last step of an ingest** so a crash mid-write doesn't leave the manifest claiming sources that weren't actually written.

The manifest enables:
- **Delta computation** — what's new or modified since last ingest
- **Append mode** — only process the delta, not everything
- **Audit** — which source produced which wiki page
- **Staleness detection** — source changed but wiki page hasn't been updated

### `/<notebook>/_meta/taxonomy`

Controlled tag vocabulary, owned by `tag-taxonomy`. Plain markdown body.

### `/<notebook>/_raw/`, `/<notebook>/_staging/`, `/<notebook>/_archives/`

Document subtrees, not filesystem directories. Created on demand via `fs write --path "/<notebook>/_raw/<slug>" ...`. **The CLI creates one document at a time and does NOT auto-create missing parent documents** — if `/<notebook>/_raw` does not yet exist, the write fails with `Parent document not found at "/<notebook>/_raw"`. Seed parent documents first (write the parent path with empty/placeholder body), then their children. `wiki-setup` does this depth-first for the canonical category set; ad-hoc skills that introduce a new subtree must do the same.

## 4. Storage Primitives

Every read/write goes through one of these primitives. **No direct filesystem access against the notebook directory is allowed** — SiYuan's index would not see those changes and the next `search query_sql` would return stale results.

| Primitive | Purpose | siyuan-sisyphus command |
|---|---|---|
| `read_page(path)` → markdown | Read a document body in full (CLI auto-paginates long bodies) | `fs read --path "/$SIYUAN_NOTEBOOK_NAME/<hpath>"` |
| `write_page(path, md, overwrite=true)` | Whole-page write/rewrite. `overwrite=true` replaces existing body while preserving the document node and title. **Does NOT auto-create missing parent documents** — write parents first if the subtree is new (see §11 Path Shape). | `fs write --path "/$SIYUAN_NOTEBOOK_NAME/<hpath>" --markdown "<md>" --overwrite` |
| `append_block(path, md)` | Append one or more markdown blocks to an existing document | First `document lookup --notebook "$SIYUAN_NOTEBOOK_ID" --hpath "/<hpath>"` to get the doc id, then `block append --parent-id <docId> --data-type markdown --data "<md>"` |
| `list_pages(category?)` → rows | Enumerate documents (id, hpath, name, ial) without reading bodies | `search query_sql --stmt "SELECT id, hpath, name, ial FROM blocks WHERE type='d' AND box='$SIYUAN_NOTEBOOK_ID' AND hpath LIKE '/<category>/%' LIMIT 500"`. **Every `query_sql` MUST include `box='$SIYUAN_NOTEBOOK_ID'`** — without it, SiYuan's permission filter strips the entire result set if any other open notebook lacks read permission. |
| `get_page_attrs(path)` → dict | Read all `custom-*` attributes of a document | `search query_sql --stmt "SELECT id, ial FROM blocks WHERE type='d' AND box='$SIYUAN_NOTEBOOK_ID' AND hpath='/<hpath>' LIMIT 1"` and parse the `custom-*` keys out of `ial` (the `id` column is mandatory per §13 note 9 — without it the row is silently dropped by the permission filter) |
| `set_page_attrs(path, attrs)` | Write `custom-*` attributes (frontmatter mirror) | `document lookup --notebook "$SIYUAN_NOTEBOOK_ID" --hpath "/<hpath>"` to get the doc id, then `block set-attrs --id <id> --attrs '{"custom-title":"...","custom-tags":"a,b",...}'` |
| `search_fulltext(query)` → hits | BM25-style full-text search across readable notebooks | `search fulltext --query "<text>"`. To restrict to the wiki notebook only, pass `--box "$SIYUAN_NOTEBOOK_ID"` if the CLI version supports it; otherwise post-filter results by `box` field. |
| `query_sql(sql)` → rows | Arbitrary SELECT over the SiYuan block index. Always include `box='$SIYUAN_NOTEBOOK_ID'` and `LIMIT`. | `search query_sql --stmt "<sql>"` |
| `get_backlinks(path)` → docs/blocks | Server-maintained backlink index — both wikilink references and plain-text mentions | `document lookup --notebook "$SIYUAN_NOTEBOOK_ID" --hpath "/<hpath>"` then `search get_backlinks --id <docId> --mode both` |
| `read_manifest()` → dict | Read `/<notebook>/_meta/manifest`, parse fenced JSON | `fs read --path "/$SIYUAN_NOTEBOOK_NAME/_meta/manifest"` then strip ` ```json ... ``` ` |
| `write_manifest(dict)` | Serialize, fence, overwrite the manifest document | wrap JSON in ` ```json … ``` `; `fs write --path "/$SIYUAN_NOTEBOOK_NAME/_meta/manifest" --markdown "<wrapped>" --overwrite` |
| `log_event(line)` | Append one timestamped line to `/<notebook>/log` | `block append --parent-id <log-doc-id> --data-type markdown --data "- [<ts>] <line>"` (cache `<log-doc-id>` after the first `document lookup --notebook "$SIYUAN_NOTEBOOK_ID" --hpath "/log"`) |
| `update_index(md)` | Rewrite `/<notebook>/index` in full | `fs write --path "/$SIYUAN_NOTEBOOK_NAME/index" --markdown "<md>" --overwrite` |
| `update_hot(md)` | Rewrite `/<notebook>/hot` in full | `fs write --path "/$SIYUAN_NOTEBOOK_NAME/hot" --markdown "<md>" --overwrite` |
| `move_page(src, dst)` | Move a document to a new hpath (subject to Danger Drill) | `fs mv --src "/$SIYUAN_NOTEBOOK_NAME/<src-hpath>" --dst "/$SIYUAN_NOTEBOOK_NAME/<dst-hpath>"` (requires confirmation per CLI) |
| `archive_subtree(src, dst)` | Move an entire subtree under `/_archives/<timestamp>/` | `fs mv` with the subtree root |
| `delete_page(path)` | Remove a document (requires confirmation; needs `rwd` permission) | `fs rm --path "/$SIYUAN_NOTEBOOK_NAME/<hpath>"` — see Danger Drill below |
| `replace_in_page(path, old, new)` | Exact string replacement inside one document body, multi-line safe | `fs replace --path "/$SIYUAN_NOTEBOOK_NAME/<hpath>" --old "<text>" --new "<text>"` |

All commands take `--profile <name>` if `SIYUAN_PROFILE` is set. CLI output is a structured human-readable response with `Data`, `Total`, `Truncated` sections — parse the rows out of the `Data` block. `fs rm` and `fs mv` are flagged "advanced · confirmation required" by the CLI itself, so they prompt before executing.

**Path shape note.** Two flavors of path coexist in `siyuan-sisyphus` and must not be mixed:

- **`fs *` workspace paths** include the notebook NAME as the first segment: `/$SIYUAN_NOTEBOOK_NAME/<hpath>`. Use these for `fs read`, `fs write`, `fs rm`, `fs mv`, `fs replace`. The CLI does **not** accept the notebook id here — it errors with "No document found at /<id>".
- **`document lookup --hpath` / `document create --path`** use **notebook-local** hpaths that start with `/` but do NOT include the notebook segment; the notebook is supplied separately via `--notebook "$SIYUAN_NOTEBOOK_ID"` (always the id, never the name — names can collide).
- **`document lookup` storage paths** end with `.sy` (e.g. `/20240318112233-abc123.sy`) and are for advanced use — most skills should never construct these by hand.

When in doubt, prefer `fs *` actions; they accept human-readable paths and hide notebook ids and storage paths.

**Why both id and name?** `fs *` was designed for human-readable paths and uses the name; `document` / `search` / `notebook` actions need to disambiguate same-named notebooks and use the id. The two coexist in `siyuan-sisyphus` itself, so the wiki's `.env` mirrors that split.

## 5. Three Hard Rules

### Rule 1 — Whole-page rewrites use `fs write --overwrite`

Any time the new content spans more than one block (multiple paragraphs, frontmatter-equivalent + body, any list/table/code block alongside prose), use `fs write --overwrite`. **Never use `block update` for multi-line content** — it silently truncates at the first newline of the `--data` argument.

### Rule 2 — Incremental log appends use `block append --data-type markdown`

`block append` is for adding new blocks under a document; `fs write --overwrite` for the log document would erase history. Cache the log document id in `/<notebook>/_meta/manifest._meta.cached_doc_ids.log` after the first `document lookup` so subsequent appends are one CLI call.

### Rule 3 — Frontmatter is double-written

Keep YAML frontmatter at the top of every wiki document body (so future migrations / exports / human readers stay sane). Then mirror the same fields into custom attributes via `block set-attrs` so SQL queries (`search query_sql`) and tiered retrieval (`wiki-query`) hit the index without reading any page body.

```yaml
---
title: Transformer Architecture
category: concepts
tags: [ml, architecture]
summary: Self-attention based seq2seq architecture, dominant since 2017.
base_confidence: 0.85
lifecycle: reviewed
tier: core
created: 2024-03-15T10:30:00Z
updated: 2024-03-15T10:30:00Z
---
```

→ also call (after `document lookup --notebook "$SIYUAN_NOTEBOOK_ID" --hpath "/concepts/transformer-architecture"` to get the doc id):

```
block set-attrs --id <doc-id> \
  --attrs '{
    "custom-title": "Transformer Architecture",
    "custom-category": "concepts",
    "custom-tags": "ml,architecture",
    "custom-summary": "Self-attention based seq2seq architecture, dominant since 2017.",
    "custom-base-confidence": "0.85",
    "custom-lifecycle": "reviewed",
    "custom-tier": "core",
    "custom-updated": "2024-03-15T10:30:00Z"
  }'
```

Skills SHOULD batch the lookup once per page-write and cache the doc id so the lookup happens once even when multiple attrs are written across the session. Both `set_attr` and `set-attr` action names are accepted by the CLI.

## 6. Danger Drill

Before invoking any of these primitives — `delete_page` (`fs rm`), `move_page` / `archive_subtree` (`fs mv`), `replace_in_page` with notebook-wide scope (`fs replace`), `find_replace` across the notebook, or `tag remove` — the skill MUST:

1. **Restate the impact** in one sentence: "I will delete `/<notebook>/_archives/2024-01-01/` and its 23 child documents, freeing tag references X, Y, Z."
2. **Wait for explicit user approval** before executing. Never execute destructive primitives without confirmation, even when the skill was invoked with a phrase that seemed to authorize it ("clean up old archives" is not a delete authorization — it is a request to propose a cleanup).
3. **Refuse to proceed** if the notebook permission mode is not `rwd`. Run `notebook list` and inspect the access/permission field on the resolved notebook; if `d` is missing, error out with: "Notebook `<name>` does not grant delete permission. Update permissions in SiYuan settings before retrying."

`search find_replace` deserves a special note: even with `--dry-run`, the agent should first run `search fulltext` to list hits and surface them to the user; `find_replace` itself is the second step.

## 7. Index Eventual Consistency

SiYuan's full-text and SQL indexes are eventually consistent with `fs write`. **Right after a write, do not trust `search fulltext` to find the new content.** If a skill needs to verify a write succeeded, it should:

- `fs read --path "<just-written-hpath>"` and check the body — this is direct, synchronous, and authoritative.
- Or `document lookup --hpath "<just-written-hpath>"` and check that an id is returned.

Wait until the next skill invocation (typically seconds later) for index-based queries (`search fulltext`, `search query_sql`, `search get_backlinks`) to reflect the new state.

## 8. Page Template

When creating a new wiki page, use this body structure (and remember to mirror the same fields via `set_page_attrs`):

```markdown
---
title: Page Title
category: concepts
tags: [ml, architecture]
aliases: [alternate name]
relationships:
  - target: "[[concepts/related-concept]]"
    type: extends
sources: [papers/attention.pdf]
summary: One or two sentences, ≤200 chars, so a reader (or another skill) can preview this page without opening it.
provenance:
  extracted: 0.72
  inferred: 0.25
  ambiguous: 0.03
base_confidence: 0.65
lifecycle: draft
lifecycle_changed: 2024-03-15
tier: supporting
created: 2024-03-15T10:30:00Z
updated: 2024-03-15T10:30:00Z
---

# Page Title

One-paragraph summary of what this page covers.

## Key Ideas

- The source's central claim, paraphrased directly.
- A generalization the source implies but doesn't state outright. ^[inferred]
- A figure two sources disagree on. ^[ambiguous]

Use [[wikilinks]] to connect to related pages.

## Open Questions

Things that are unresolved or need more sources.

## Sources

- [[references/attention-is-all-you-need]] — Original paper
```

## 9. Provenance Markers

Every claim on a wiki page has one of three provenance states. Mark them inline so the reader (and future ingest passes) can tell signal from synthesis.

| State | Marker | Meaning |
|---|---|---|
| **Extracted** | *(no marker — default)* | A paraphrase of something a source actually says. |
| **Inferred** | `^[inferred]` suffix | An LLM-synthesized claim — a connection, generalization, or implication the source doesn't state directly. |
| **Ambiguous** | `^[ambiguous]` suffix | Sources disagree, or the source is unclear. |

Example:

```markdown
- Transformers parallelize across positions, unlike RNNs.
- This is why they scale better on modern hardware. ^[inferred]
- GPT-4 was trained on roughly 13T tokens. ^[ambiguous]
```

**Why this syntax:**
- `^[...]` is footnote-adjacent — renders cleanly in SiYuan and never collides with `[[wikilinks]]`.
- Inline (suffix) so a single bullet stays a single bullet.
- Default = extracted means existing pages without markers stay valid.

**Frontmatter summary:** Optionally surface the rough mix at the page level so the user can scan for speculation-heavy pages without reading them:

```yaml
provenance:
  extracted: 0.72   # rough fraction of sentences/bullets with no marker
  inferred: 0.25
  ambiguous: 0.03
```

These are best-effort numbers written by the ingest skill at create/update time. `wiki-lint` recomputes them and flags drift. The block is optional — pages without it are treated as fully extracted by convention.

## 10. Typed Relationships

Plain `[[wikilinks]]` in page bodies carry no semantic weight — they indicate "related to" but not *how*. The optional `relationships:` frontmatter block adds typed, directional edges to the knowledge graph.

```yaml
relationships:
  - target: "[[concepts/transformer-architecture]]"
    type: extends
  - target: "[[concepts/lstm]]"
    type: contradicts
  - target: "[[concepts/attention-mechanism]]"
    type: implements
```

Each entry has two required fields: `target` (a wikilink) and `type` (one of the allowed semantic types below).

| Type | Meaning | Example |
|---|---|---|
| `extends` | This page builds on or generalises the target | GPT extends Transformer Architecture |
| `implements` | This page is a concrete realisation of the target concept | BERT implements Masked Language Modelling |
| `contradicts` | This page's claims conflict with or refute the target | Evidence A contradicts Evidence B |
| `derived_from` | This page is based on or adapted from the target | Fine-tuning is derived from Transfer Learning |
| `uses` | This page depends on or relies on the target | RAG uses Vector Databases |
| `replaces` | This page supersedes or deprecates the target | GPT-4 replaces GPT-3 |
| `related_to` | Catch-all: related but no stronger directional type applies | Concept A is related to Concept B |

Rules: optional field; don't duplicate an inline wikilink; direction is page-as-source → target; don't fabricate. When in doubt, use `related_to` or omit.

Skills that read `relationships:`: `cross-linker` (writes typed entries when inferring links), `wiki-query` (may surface type in answers), `wiki-status` (insights mode reports relationship coverage).

## 11. Confidence and Lifecycle

Every page carries two orthogonal trust signals plus an optional supersession link.

```yaml
base_confidence: 0.65          # [0.0, 1.0] — time-independent quality estimate.
lifecycle: draft               # draft | reviewed | verified | disputed | archived
lifecycle_changed: 2024-03-15
# lifecycle_reason: "..."      # optional free-text — why the state changed
# superseded_by: "[[new-page]]" # wikilink; only when lifecycle=archived
```

These are also mirrored as `custom-base-confidence`, `custom-lifecycle`, `custom-lifecycle-changed`, `custom-superseded-by` so `wiki-query` can filter by lifecycle in pure SQL.

### Confidence formula

```
base_confidence = source_count_score * 0.5 + source_quality_score * 0.5
source_count_score   = min(distinct_source_ids / 3, 1.0)
source_quality_score = avg(quality score per distinct source_id)
```

**Source-quality scores** (use the highest-matching bucket):

| Bucket | Score | Examples |
|---|---|---|
| `paper` | 1.0 | arXiv, conference proceedings |
| `official` | 0.9 | `*.gov`, vendor docs |
| `documentation` | 0.85 | well-maintained third-party docs |
| `book` | 0.8 | books, technical references |
| `repository` | 0.75 | GitHub READMEs, codebases |
| `blog` | 0.55 | personal blogs |
| `session_transcript` | 0.5 | conversation history |
| `forum` | 0.4 | Stack Overflow, HN, Reddit |
| `unknown` | 0.4 | catch-all |
| `llm_generated` | 0.3 | LLM self-reflections |

**source_id** is a stable per-source identifier — prevents counting three copies of the same blog as three distinct sources:

| Source type | source_id rule |
|---|---|
| Academic paper | DOI > arXiv ID > `<author>-<year>-<slug>` |
| GitHub repo | `github.com/<owner>/<repo>` |
| Documentation site | `<canonical-host>/<product>` |
| Blog post | `<host>/<author>` |
| Session transcript | `<agent>/<session-id>` |
| Other | `<canonical-url>` |

**Per-skill defaults** (ingest skills compute this automatically):

| Skill | base_confidence | lifecycle |
|---|---|---|
| `ingest-url` | `0.17 + 0.5 × classify(url)` | `draft` |
| `wiki-ingest` (single doc) | per-source classifier | `draft` |
| `wiki-ingest` (multi-doc) | `min(N/3,1)×0.5 + avg_q×0.5` | `draft` |
| `wiki-research` | varies, often 0.85+ | `draft` |
| `wiki-capture` | 0.42 | `draft` |
| `*-history-ingest` | 0.42 | `draft` |
| `wiki-update` | 0.59 | `draft` |
| `wiki-synthesize` | `min(input_pages.base_confidence)` | `draft` |
| `data-ingest` | 0.37 | `draft` |

### Lifecycle state machine

Five states. **`stale` is not a state** — it is a computed overlay: `is_stale = (today − updated) > 90 days`.

| State | Entered by | Notes |
|---|---|---|
| `draft` | Any ingest skill on first write | Default for all new pages |
| `reviewed` | Human edit only | |
| `verified` | Human edit only | Time alone never demotes verified pages |
| `disputed` | Manual edit only | Overrides every state except `archived` in display |
| `archived` | Manual edit, or ingest skill setting `superseded_by` | Terminal |

Only ingest skills set `draft`. All other transitions require a human editor. Update `lifecycle_changed` (and the corresponding `custom-lifecycle-changed` attr) whenever the state changes.

## 12. Importance Tiering

The `tier:` field controls which pages get updated on each ingest pass and their priority in retrieval.

| Tier | Meaning | Ingest behavior | Query priority |
|---|---|---|---|
| `core` | Load-bearing pages — many other pages depend on them. Always worth updating. | Always update if the source is even marginally relevant | Surfaced first in index and full-read passes |
| `supporting` *(default)* | Standard wiki pages with moderate connectivity | Update when the source has clear new claims for this page | Standard priority |
| `peripheral` | Low-connectivity pages — rarely linked, narrowly scoped | Skip unless the source is *primarily* about this topic | Last resort; skipped when trimming to context budget |

### Assignment rules

- **New pages:** default to `tier: supporting`
- **Promote to `core`:** when a page accumulates ≥5 incoming wikilinks (computed via `search get_backlinks`) **or** is flagged as a bridge by `wiki-status` insights mode
- **Demote to `peripheral`:** when a page has ≤1 incoming link and hasn't been updated in 90+ days
- **Human override always wins** — edit `tier:` (and re-run `set_page_attrs`) manually to lock a page at any level
- Existing pages without `tier:` are treated as `supporting` (backward compatible)

### Who manages tier

- `wiki-ingest` reads `custom-tier` to decide whether to update a page on the current pass
- `wiki-query` uses `custom-tier` to order candidates in the index pass and trim to context budget
- `wiki-status` insights mode computes graph metrics and **suggests** tier assignments — it never writes them automatically
- `wiki-lint` flags missing `tier` on newly created pages

## 13. Retrieval Primitives (read-side cost ladder)

Reading the notebook is the dominant cost of every read-side skill. Use the cheapest primitive that can answer the question and **escalate only when the cheaper one is insufficient**. Any skill that needs content from the wiki should follow this table rather than jumping straight to `read_page`.

| Need | Primitive | Relative cost |
|---|---|---|
| Does a page exist? What's its title/category/tags/summary? | `query_sql --stmt "SELECT id, hpath, name, ial FROM blocks WHERE type='d' AND box='$SIYUAN_NOTEBOOK_ID' AND hpath LIKE '/concepts/%' LIMIT 200"` (parses `custom-*` out of the `ial` column) | **Cheapest** |
| Page summary preview | Same SQL, project `custom-summary` from `ial` | **Cheap** |
| All documents matching a tag | `query_sql --stmt "SELECT id, hpath, ial FROM blocks WHERE type='d' AND box='$SIYUAN_NOTEBOOK_ID' AND ial LIKE '%custom-tags=%foo%' LIMIT 200"` | **Cheap** |
| Concept-level full-text search | `search fulltext --query "..."` (BM25-style, server-side index) | **Medium** |
| All backlinks to a page | `document lookup --notebook "$SIYUAN_NOTEBOOK_ID" --hpath "<hpath>"` then `search get_backlinks --id <id> --mode both` | **Medium** |
| A specific section of a page | `fs read --path "/$SIYUAN_NOTEBOOK_NAME/<hpath>"` then locate; CLI auto-paginates | **Medium-expensive** |
| Whole-page content | `fs read --path "/$SIYUAN_NOTEBOOK_NAME/<hpath>"` | **Expensive — last resort** |
| Wikilink graph traversal | Walk `get_backlinks` from a known page; combine with `query_sql` for outgoing links | Case-by-case |

**Two non-negotiable invariants for `query_sql`:**

1. **Always include `box='$SIYUAN_NOTEBOOK_ID'`.** Without it, the SiYuan permission filter strips your entire result set if any *other* open notebook lacks read permission. Symptom: `Filtered Out Count: N, Reason: permission_filtered, Total: 0`. The fix is never "request more permissions" — it is "scope your query to the wiki notebook".
2. **Always include `LIMIT`.** Even cheap queries can return thousands of rows on a mature wiki. Use `LIMIT 200` for index passes, `LIMIT 500` for enumeration, `LIMIT 1` for single-doc lookups.

**The rule:** escalate only when the cheaper primitive can't answer the question. If you can answer from `custom-summary` alone, don't read page bodies. If `search_fulltext` returns the right snippet, don't read the whole page.

**Why this matters:** SiYuan's index keeps query cost roughly flat as the notebook grows from 20 documents to 2000. Skills that bypass the index (e.g. read-everything-then-grep loops) regress that property. The primitives above are how the framework scales.

Skills that consume this table: `wiki-query`, `cross-linker`, `wiki-lint`, `wiki-status` (insights mode). Any new skill that reads the wiki should cite this section rather than reinvent the pattern.

### Calibration Notes — `siyuan-sisyphus 0.1.13` Reality

The retrieval-ladder above describes the *intended* cost model. Ten behaviours discovered through end-to-end testing on `siyuan-sisyphus 0.1.13` (a hive-method notebook with 16 ingested pages plus a cross-linker pass) deviate from naive expectation, and every skill in this framework must work around them:

1. **`document set-attr` does NOT write `custom-*` attributes.** Despite the name and the example shown by `siyuan-sisyphus help document set-attr` (`--attrs-json '{"custom-mcp":"demo"}'`), the actual implementation rejects every attribute except `icon` and `cover` with `validation_error: Provide at least one of attrs.icon or attrs.cover`. To write `custom-*` document-level attributes (the entire frontmatter mirroring story), use **`block set-attrs --id <doc-id> --attrs '{...}'`** instead. `block set-attrs` accepts arbitrary `custom-*` keys without complaint and they appear correctly in `block get-attrs` and `block info` output.

2. **`document lookup --json` returns `idPath.path`, not `id`.** The lookup response shape is `{"humanPath": {...}, "idPath": {"notebook": "<box-id>", "path": "/[parent-path/]<doc-id>.sy"}}`. The doc id is the basename of `idPath.path` with the `.sy` suffix stripped. Correct extraction: `jq -r '.idPath.path' | awk -F/ '{print $NF}' | sed -E 's|\.sy$||'`. There is no top-level `.id` field.

3. **`SELECT COUNT(*) FROM blocks WHERE box='<id>'` triggers `permission_filtered`.** Aggregate queries return a single row that the permission filter cannot bind back to a specific notebook, so it conservatively strips the result. **Workaround:** `SELECT id FROM blocks WHERE ... LIMIT N` and count `data.length` on the client side. For large registries, paginate with `LIMIT 1000 OFFSET <k>` until the page returns fewer than 1000 rows.

4. **`SELECT ... ial ... WHERE ... ial LIKE '%custom-X=...%'` returns empty even when `block get-attrs` confirms the attribute is present.** The `ial` SQL column does not include `custom-*` block-level attributes; those live in the separate `attributes` table that the SQL surface does not expose. **Workaround:** issue a structural query first (`SELECT id, hpath FROM blocks WHERE type='d' AND box='<id>' AND hpath LIKE '/<cat>/%'`), then call `block get-attrs --id <doc-id>` per row to read `custom-*`. For large registries this is `O(N)` extra calls — but per-row cost is small and the alternative (reading every page body) is much worse.

5. **`fs read` on a freshly written page shows two YAML frontmatter blocks.** SiYuan auto-prepends a default `--- title: ... date: ... lastmod: ... ---` frontmatter block above whatever markdown body you write. If your body itself starts with `---`, the result is two stacked frontmatter blocks (SiYuan-generated then user-written). This is harmless — the second block is parsed as content text by SiYuan but is preserved verbatim through `fs read` / `fs write`. If your skill needs to update only the user-written frontmatter, search for the *second* `---` block, not the first.

6. **SiYuan auto-generates the document title from the document name; a leading `# Title` line in the body becomes a duplicate.** Every SiYuan document already has a title (the filename / hpath basename), and the editor renders it as a level-0 heading at the top of the page. If your written markdown body starts with `# Some Title`, the rendered page shows two stacked headings — SiYuan's auto-title and yours. In our end-to-end test this resulted in every ingested page having `# git-ai技术全景` doubled. **Hard rule for write-class skills**: drop the leading `#`/`##` heading from the source body before writing. If you're ingesting external markdown, regex-strip the first `^#\s+.+\n` line. If you're authoring new pages, do not write a `# Title` line at all — let SiYuan generate it from the doc name.

   Combined with bug 5: write-class skills should **not** include a YAML frontmatter `---` block in the body either. Frontmatter mirroring is done entirely through `block set-attrs --id <doc-id> --attrs '{"custom-title":"...","custom-tags":"...",...}'`, not in-body. Pages that need a human-readable summary line should put it as the first paragraph of the body (with no leading `#` and no leading `---`).


7. **SiYuan does NOT parse `[[wikilink]]` markdown — only block references `((doc-id "anchor text"))` show up as edges.** Despite the historical assumption that SiYuan recognises `[[hpath/to/page]]` natively, end-to-end testing showed `[[...]]` written into a page body never appears in `search get_backlinks`, never populates the SQL `refs` table, and never draws an edge in the global graph view. The only syntax that produces a real edge is the SiYuan native block reference: `((<20-char-doc-id> "display text"))` (parens-paren, doc id, double-quoted display text, paren-parens). Write-class skills that build the knowledge graph (`cross-linker`, `wiki-ingest` typed-relationship section, anything mirroring `relationships:` frontmatter into body links) MUST emit `((id "text"))` form. Display text is mandatory — without it the editor shows the raw id. The doc id comes from the registry built at the start of the run (`SELECT id, hpath FROM blocks WHERE type='d' AND box='<id>'`).

8. **`hpath NOT LIKE '/_%'` returns an empty result instead of "all docs except those under `/_meta`, `/_raw`, etc.".** SQL `NOT LIKE` with a pattern starting with `/_` triggers the same conservative permission filter, possibly because of how SiYuan internally tags meta-paths. Workaround: pull the full `hpath`-list with `SELECT id, hpath FROM blocks WHERE type='d' AND box='<id>' LIMIT 5000` and filter `not hpath.startswith('/_')` on the client. Same workaround principle as bug 3 — when in doubt, pull and filter client-side.

9. **The SELECT column list — not just the WHERE clause — gates the permission filter. Each table has an *identity column* that must appear in the projection for results to clear permission_filtered.** This is the most surprising deviation in the suite: adding `WHERE box='<notebook-id>'` is necessary but not sufficient. The permission layer binds each result row back to a notebook before returning it, and the binding is done by inspecting one specific column in the projected output. If that column is absent, the row is dropped (with `Filtered Out Count: N` in the metadata).

   The identity column per table:

   | Table | Identity column | Equivalent passes |
   |---|---|---|
   | `blocks` | `id` *or* `box` | `SELECT *`, `SELECT id, ...`, `SELECT box, hpath`, etc. |
   | `refs` | `root_id` | `SELECT *`, `SELECT root_id, def_block_id, block_id`, etc. |
   | `spans`, `assets` | (likely `root_id`; not yet verified) | `SELECT *` is always safe |

   Concrete examples (verified end-to-end on `siyuan-sisyphus 0.1.13` against the hive-method notebook):

   ```
   # FAILS: hpath alone, no identity column
   SELECT hpath FROM blocks WHERE box='<id>' AND type='d' LIMIT 3
   # -> Filtered Out Count: 3, Total: 0

   # WORKS: id present
   SELECT id FROM blocks WHERE box='<id>' AND type='d' LIMIT 3

   # WORKS: id + any other column
   SELECT id, hpath, name FROM blocks WHERE box='<id>' AND type='d' LIMIT 3

   # WORKS: box itself counts (it's the binding column)
   SELECT box, hpath FROM blocks WHERE box='<id>' AND type='d' LIMIT 3

   # FAILS on refs: no root_id
   SELECT def_block_id, block_id FROM refs WHERE box='<id>' LIMIT 5
   # -> Filtered Out Count: 5, Total: 0

   # WORKS on refs: root_id included
   SELECT def_block_id, block_id, root_id FROM refs WHERE box='<id>' LIMIT 5
   ```

   **Rules of thumb**: always include `id` in `blocks` projections, always include `root_id` in `refs` projections, and `SELECT *` is always safe (just verbose). The `WHERE box='<id>'` predicate is still required (without it the entire result set is dropped before even checking the identity column), but the column-list requirement is independent and additional.

10. **New SiYuan notebooks are created with permission `r` (read-only), not `rw` or `rwd`.** `notebook create` returns success but `fs write` immediately fails with a permission error. The user must manually open the SiYuan desktop UI, right-click the notebook, and grant `rwd` (or at least `rw`) before any ingest skill can proceed. This is non-negotiable — there is no CLI affordance to elevate permissions. `wiki-setup` MUST stop after creating a fresh notebook and prompt the human to perform this step, then resume only after `notebook get-permissions --id <new-id>` confirms `rwd`.

These ten CLI / engine behaviours combine into three hard rules for write-class skills: **(a) the canonical "two-call write pattern" is `fs write --overwrite` (body only — no frontmatter, no leading H1) followed by `block set-attrs` (not `document set-attr`) for all metadata**; **(b) the canonical "tiered retrieval" pass is `query_sql ... WHERE box='<id>'` for hpath-shaped filters plus `block get-attrs` for per-doc attribute reads (never a single `query_sql ... WHERE ial LIKE ...`, never `NOT LIKE '/_%'`, never `COUNT(*)`)**; and **(c) all knowledge-graph edges between wiki pages are written as `((doc-id "display text"))` block references, never as `[[wikilink]]` — only the former produces real `refs`-table rows and graph-view edges**.

## 14. Core Principles

1. **Compile, don't retrieve.** The wiki is pre-compiled knowledge. When you ingest a source, update every relevant page — don't just create a summary of the source.
2. **Compound over time.** Each ingest should make the wiki smarter, not just bigger. Merge new information into existing pages, resolve contradictions, strengthen cross-references.
3. **Provenance matters.** Every claim should trace to a source. When updating a page, note which source prompted the update.
4. **Mark inferences.** Default sentences are extracted. Mark synthesized claims with `^[inferred]` and contested claims with `^[ambiguous]`. A wiki that hides its guessing rots silently; one that marks it stays trustworthy.
5. **Human curates, LLM maintains.** The human decides what sources to add and what questions to ask. The LLM handles the bookkeeping — updating cross-references, maintaining consistency, noting contradictions.
6. **SiYuan is the viewer.** The user browses and explores the wiki in SiYuan. Everything must be valid SiYuan markdown with working `[[wikilinks]]`. Frontmatter stays in the body for migration safety; `custom-*` attributes mirror it for index queries.
7. **The CLI is the only gate.** Every read and every write goes through `siyuan-sisyphus`. No raw filesystem access against the notebook.

## 15. Link Format

All internal links between wiki pages are written as **SiYuan native block references**:

```
((<20-char-doc-id> "display text"))
```

Example: `((20260525220644-9rpxnqo "git-ai 技术全景"))`.

This is the only syntax that produces a real edge: it populates the SQL `refs` table, shows up in `search get_backlinks --id <id>`, and draws a line in the SiYuan global relation graph. Plain markdown `[[wikilink]]` is *not* parsed by SiYuan despite being a common assumption — see §13 calibration note 7.

Resolving the doc id:

1. At the start of any link-writing pass, build a registry: `siyuan-sisyphus search query_sql --sql "SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000"`.
2. Map `hpath` → `id` once. Reuse the map for every replacement.
3. The display text is whatever phrase you want to render in the body — typically the page title or the surface form of the linked term as it appears in context.

The legacy `SIYUAN_LINK_FORMAT` config knob (`wikilink` / `markdown`) is now informational only — both values map to the same block-reference output. Skills should still read the value (so future reactivation is cheap) but never branch on it for body content. The `relationships:` frontmatter section in front-matter mirroring also uses the block-reference form: `target: ((20260525220644-9rpxnqo "git-ai 技术全景"))`.

`fs read` returns the raw `((id "text"))` syntax verbatim, so regex-based scanners (in `cross-linker`, `wiki-lint`, `wiki-status`) extract outgoing links with the pattern `\(\(([0-9]{14}-[a-z0-9]{7})\s+"([^"]+)"\)\)`.

When you need to insert a link into existing prose:

- Tokenise the body, mask out fenced code blocks (`\`\`\`...\`\`\``) and inline code (`` `...` ``) so that anchor matching never replaces inside code.
- Find the first natural-language occurrence of the anchor phrase (or one of its aliases — see `cross-linker`'s `ALIAS_MAP` mechanism).
- Apply replacements right-to-left so that earlier positions are not invalidated by length deltas from later inserts.
- Cap each page at a small number of links (default: 8–10) to prevent visual noise, and dedupe by target id (one link per target per page is enough; the graph edge counts once regardless).

## 16. Config Resolution Protocol

**All skills must resolve config using this algorithm — do not hard-code `.env` or `~/.siyuan-wiki/config` directly.** This ensures single-notebook, multi-notebook, project-local, and remote-SiYuan setups all work correctly.

### Resolution order

1. **Walk up from CWD** — look for a `.env` file in the current directory, then each parent, up to `$HOME`. Stop at the first `.env` that contains `SIYUAN_NOTEBOOK_ID`.
2. **Global config** — if no local `.env` found, read `~/.siyuan-wiki/config`.
3. **Prompt setup** — if neither exists, tell the user: "No config found. Run `wiki-setup` to initialize your wiki."

```
find_config() {
  dir="$PWD"
  while [[ "$dir" != "$HOME" && "$dir" != "/" ]]; do
    [[ -f "$dir/.env" ]] && grep -q "SIYUAN_NOTEBOOK_ID" "$dir/.env" && { echo "$dir/.env"; return; }
    dir="$(dirname "$dir")"
  done
  [[ -f "$HOME/.siyuan-wiki/config" ]] && { echo "$HOME/.siyuan-wiki/config"; return; }
  echo ""
}
```

After loading the config, both `SIYUAN_NOTEBOOK_ID` and `SIYUAN_NOTEBOOK_NAME` must be set. Skills MUST NOT derive one from the other (a `notebook list` lookup at runtime would defeat the point of pinning the id in `.env` and reintroduce the same-name collision risk).

### Preflight (mandatory for write-class skills)

After resolving config, every write-class skill (anything that calls `fs write`, `block append`, `block set-attrs`, `fs mv`, `fs rm`) MUST run preflight unless `SIYUAN_PRECHECK=false`:

```
siyuan-sisyphus --version
siyuan-sisyphus notebook get-permissions --notebook "$SIYUAN_NOTEBOOK_ID"
```

The version check confirms the CLI is reachable. The permissions check confirms (a) the notebook id still exists and (b) the permission level is `rwd` for write-class skills (or any of `r`/`rw`/`rwd` for read-only skills like `wiki-query` and `wiki-status`).

On failure, halt and point the user at the `siyuan-sisyphus` CLI's `init` / `config` commands (`siyuan-sisyphus init`, `siyuan-sisyphus config list`). **Do not silently fall back to filesystem writes** — that would create files outside the notebook.

**Read-class skills** (`wiki-query`, `wiki-status` non-insights mode, `wiki-context-pack`) MAY skip preflight when `SIYUAN_PRECHECK=false` and still execute reads — but they MUST add `WHERE box='$SIYUAN_NOTEBOOK_ID'` to every `query_sql` (see §13).

### Notebook-scoped state

Skills that write runtime state (e.g. `daily-update`) must scope that state to the resolved notebook id:

```
STATE_DIR="$HOME/.siyuan-wiki/state/$SIYUAN_NOTEBOOK_ID"
```

The notebook id is already a stable, collision-free key — no md5 derivation needed.

### Standard "Before You Start" block

Every skill's setup section should read:

> **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md`. Walk up from CWD for `.env`, fall back to `~/.siyuan-wiki/config`, else prompt setup. This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`), `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths), and any tool-specific path overrides. Then run `siyuan-sisyphus --version` and `notebook get-permissions --notebook "$SIYUAN_NOTEBOOK_ID"`; halt on failure.

## 17. Environment Variables

The wiki is configured through environment variables (see `.env.example`). The two required variables are the notebook id and name; everything else has sensible defaults.

- `SIYUAN_NOTEBOOK_ID` — **(required)** Notebook id (e.g. `20241205084226-rl6jd3a`). Used for `--notebook` arguments, `query_sql ... WHERE box='<id>'`, `document lookup`, `document create`, `notebook get-permissions`. Immutable; survives notebook rename.
- `SIYUAN_NOTEBOOK_NAME` — **(required)** Notebook name (e.g. `模型代理`). Used for `fs *` workspace paths (which require the name as the first segment, e.g. `/模型代理/index`) and human-facing log lines / error messages. May change if the user renames the notebook in SiYuan UI; `setup.sh` warns about staleness on every run.
- `SIYUAN_SOURCES_DIR` — Filesystem source directories with documents to ingest
- `SIYUAN_CATEGORIES` — Comma-separated list of category subtrees
- `SIYUAN_MAX_PAGES_PER_INGEST` — Max pages updated per ingest (default 15)
- `SIYUAN_PROFILE` — Override `siyuan-sisyphus` profile (multi-notebook workflows)
- `SIYUAN_PRECHECK` — Run preflight before write-class skills (default `true`)
- `SIYUAN_LINK_FORMAT` — Internal link syntax: `wikilink` (default) or `markdown`
- `SIYUAN_RAW_DIR` — Subtree path for unprocessed captures (default `_raw`)
- `CLAUDE_HISTORY_PATH` — Where to find Claude conversation data
- `WIKI_TOKEN_WARN_THRESHOLD` — Warning threshold in `wiki-status` for full-notebook token estimate (default `100000`; `0` to disable)
- `WIKI_STAGED_WRITES` — When `true`, all LLM-written pages go to `/<notebook>/_staging/<category>/` for human review before promotion. See `wiki-setup` and `wiki-stage-commit` for details.

No API keys are needed in `.env` — `siyuan-sisyphus` reads the SiYuan API endpoint from its own profile (`~/.config/siyuan-sisyphus/config.toml`).

## 18. Modes of Operation

The wiki supports three ingest modes:

| Mode | When to use | What happens |
|---|---|---|
| **Append** | Small delta, incremental updates | Compute delta via manifest, ingest only new/modified sources |
| **Rebuild** | Major drift, fresh start needed | `archive_subtree` current category subtrees into `/<notebook>/_archives/<timestamp>/`, clear, reprocess all sources |
| **Restore** | Need to go back | `move_page` documents from a previous archive subtree back to root |

Use `wiki-status` to see the delta and get a recommendation. Use `wiki-rebuild` for archive/rebuild/restore operations. **All three modes use `fs mv`, never `fs rm`** — nothing is ever deleted, only relocated under `_archives/`.

## 19. Reference

For details on specific operations, see the companion skills:

- **wiki-status** — Audit what's ingested, compute delta, recommend append vs rebuild
- **wiki-rebuild** — Archive current docs, rebuild from scratch, or restore from archive
- **wiki-ingest** — Distill source documents into wiki pages
- **wiki-query** — Answer questions against the wiki using the cost ladder above
- **wiki-lint** — Audit and maintain wiki health
- **wiki-setup** — Initialize a new notebook
- **claude-history-ingest** — Mine Claude conversations and memories into wiki pages
- **data-ingest** — Ingest any raw text data
- **cross-linker** — Auto-discover and insert missing wikilinks (uses `query_sql` for candidate scan and `get_backlinks` for verification)
- **tag-taxonomy** — Enforce consistent tag vocabulary across pages
