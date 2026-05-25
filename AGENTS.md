# siyuan-wiki — Agent Context

A **skill-based framework** for building and maintaining a knowledge base inside a **SiYuan notebook**. This project is a fork of obsidian-wiki with the storage backend swapped from filesystem-based Obsidian vault to SiYuan API (via the `siyuan-sisyphus` CLI). No scripts or runtime dependencies beyond `siyuan-sisyphus` — everything else is markdown instructions that the agent executes directly.

## Storage Constitution (read this first)

Every wiki write/read in this fork goes through `siyuan-sisyphus` — never through `Read` / `Write` / `Glob` / `Grep` against filesystem paths inside a notebook. The two are not equivalent: SiYuan stores documents as a block tree backed by an embedded SQLite-backed index; raw filesystem access bypasses the index and corrupts state.

Concept mapping vs. the original Obsidian framework:

| obsidian-wiki concept | SiYuan equivalent | Primitive |
|---|---|---|
| `$VAULT` filesystem path | notebook by id (immutable) + name (display) | `notebook list --json` to discover both |
| Folder under vault (`concepts/`) | document subtree (`/concepts/<page>`) | `fs write --path "/$SIYUAN_NOTEBOOK_NAME/concepts/<slug>" --markdown ...` (parent doc `/concepts` must exist first; `fs write` does NOT auto-create missing parents) |
| Markdown page on disk | SiYuan document (one root block) | `fs write --overwrite` (whole file) / `block append` (incremental) |
| YAML frontmatter | document custom attributes (`custom-*`) | first `document lookup --notebook "$SIYUAN_NOTEBOOK_ID" --hpath "/<hpath>"` to get doc id, then `document set-attr --id <doc-id> --attrs-json '{"custom-title":"...","custom-tags":"a,b",...}'` |
| `[[wikilink]]` text | block reference OR plain `[[wikilink]]` text | SiYuan parses `[[wikilink]]` markdown natively when the link target document exists |
| Backlinks (Grep `\[\[X\]\]`) | server-maintained backlink index | `document lookup --notebook "$SIYUAN_NOTEBOOK_ID" --hpath "/<hpath>"` then `search get_backlinks --id <docId> --mode both` |
| `index.md` | fixed-path document `/<notebook>/index` | `fs write --overwrite` |
| `log.md` | fixed-path document `/<notebook>/log` | `block append --parent-id <docId> --data-type markdown` |
| `hot.md` | fixed-path document `/<notebook>/hot` | `fs write --overwrite` |
| `.manifest.json` | hidden document `/<notebook>/_meta/manifest`, body wrapped in ` ```json ... ``` ` fence | `fs read` → strip fence → JSON parse → mutate → JSON serialize → wrap → `fs write --overwrite` |
| `_raw/`, `_staging/`, `_archives/` | document subtrees with same names | `fs write --path "/$SIYUAN_NOTEBOOK_NAME/_raw/<slug>" ...` |
| QMD semantic search | native `search fulltext` + `search query_sql` (always with `WHERE box='$SIYUAN_NOTEBOOK_ID'`) | `search fulltext --query "..."` / `search query_sql --stmt "SELECT … WHERE box='$SIYUAN_NOTEBOOK_ID' … LIMIT 200"` |

## Write Protocol — three hard rules

1. **Whole-page rewrites use `fs write --overwrite`.** Any time the new content spans more than one block (i.e. has multiple paragraphs, a frontmatter-equivalent attr block plus body, or any list/table/code block alongside prose), use `fs write --overwrite`. Never use `block update` for multi-line content — it silently truncates at the first newline.
2. **Incremental log appends use `block append --data-type markdown`.** Cache the parent doc id in `_meta.cached_doc_ids` after the first `document lookup` so subsequent appends skip the lookup.
3. **Frontmatter is double-written.** Keep YAML frontmatter at the top of the document body (so future migrations / exports / human readers stay sane). Then mirror the same fields into custom attributes via `document lookup --notebook "$SIYUAN_NOTEBOOK_ID"` (to get the doc id) + `document set-attr --id <id> --attrs-json '{...}'` so SQL queries (`search query_sql ... WHERE box='$SIYUAN_NOTEBOOK_ID'`) and tiered retrieval (`wiki-query`) can hit the index without page reads.

## Danger Drill — restate before destructive ops

Before invoking `fs rm`, `fs mv`, `fs replace` (notebook-wide), `search find_replace`, or `tag remove`, the skill must restate the impact in one sentence and obtain user approval. The CLI itself flags `fs rm` and `fs mv` as "advanced · confirmation required" and prompts before executing. **Write-class skills require `rwd` permission on the target notebook**; check via `notebook get-permissions --notebook "$SIYUAN_NOTEBOOK_ID"`. Read-class skills (`wiki-query`, `wiki-status` non-insights mode, `wiki-context-pack`) accept any of `r` / `rw` / `rwd`.

## Configuration

Resolve config using the Config Resolution Protocol in `llm-wiki/SKILL.md`:

1. **Walk up from CWD** — look for a `.env` file in the current directory, then each parent, up to `$HOME`. Stop at the first `.env` that contains `SIYUAN_NOTEBOOK_ID`.
2. **Global config** — if no local `.env` is found, read `~/.siyuan-wiki/config`.
3. **Prompt setup** — if neither exists, tell the user to run `wiki-setup`.

The resolved config provides two notebook variables (both required, no fallback derivation):

- `SIYUAN_NOTEBOOK_ID` — used for `--notebook` arguments, `query_sql ... WHERE box='<id>'`, `document lookup`, `document create`, `notebook get-permissions`. Immutable id like `20241205084226-rl6jd3a`.
- `SIYUAN_NOTEBOOK_NAME` — used for `fs *` workspace paths only (which require the name as the first segment) and for human-facing log/error text.

It may also set `SIYUAN_WIKI_REPO` (points at where this repo is cloned), `SIYUAN_PROFILE`, `SIYUAN_PRECHECK`, and other optional variables.

**After reading config, run startup preflight unless `SIYUAN_PRECHECK=false`:**

```
siyuan-sisyphus --version
siyuan-sisyphus notebook get-permissions --notebook "$SIYUAN_NOTEBOOK_ID"
```

If either fails, halt. **Do not silently fall back to filesystem writes** — that would create files outside the notebook the user expects.

**After preflight, always read the document `/$SIYUAN_NOTEBOOK_NAME/AGENTS` if it exists.** It contains owner-specific conventions (domain vocabulary, ingest preferences, writing style, project scoping) that override framework defaults for all skills. Apply it for the duration of the session.

## Notebook Structure

```
$SIYUAN_NOTEBOOK_NAME (notebook root)
├── index                   # Master index document — every page listed
├── log                     # Chronological activity log (block appends)
├── hot                     # Session hot cache — ~500-word semantic snapshot
├── _meta/
│   ├── manifest            # Ingest tracking ledger (JSON in code fence)
│   └── taxonomy            # Controlled tag vocabulary
├── _insights               # Graph analysis output (hubs, bridges, dead ends)
├── _raw/                   # Staging subtree — drop rough notes here
├── concepts/               # Abstract ideas, patterns, mental models
├── entities/               # Concrete things — people, tools, libraries, companies
├── skills/                 # How-to knowledge, techniques, procedures
├── references/             # Factual lookups — specs, APIs, configs
├── synthesis/              # Cross-cutting analysis connecting multiple concepts
├── journal/                # Time-bound entries — daily logs, session notes
└── projects/
    └── <project-name>      # One document per project synced via wiki-update
```

Every wiki page has required custom attributes: `custom-title`, `custom-category`, `custom-tags`, `custom-sources`, `custom-created`, `custom-updated`. The same fields are also present as YAML frontmatter at the top of the document body. Pages connect via `[[wikilink]]` markdown (SiYuan parses these natively), or standard markdown links when `SIYUAN_LINK_FORMAT=markdown`.

## Skill Routing

Skills live in `.skills/<name>/SKILL.md`. Match the user's intent to the right skill:

| User says something like… | Skill |
|---|---|
| "set up my wiki" / "initialize" | `wiki-setup` |
| "/wiki-history-ingest claude\|codex\|hermes\|pi" | `wiki-history-ingest` |
| "/ingest-url <url>" / "add this URL" | `ingest-url` |
| "ingest" / "add this to the wiki" | `wiki-ingest` |
| "import my Claude history" | `claude-history-ingest` |
| "import my Codex history" | `codex-history-ingest` |
| "import my Hermes history" | `hermes-history-ingest` |
| "import my OpenClaw history" | `openclaw-history-ingest` |
| "import my Copilot history" | `copilot-history-ingest` |
| "import my Pi history" | `pi-history-ingest` |
| "process this export" / logs, transcripts | `data-ingest` |
| "what's the status" / "show the delta" | `wiki-status` |
| "wiki insights" / "hubs" | `wiki-status` (insights mode) |
| "what do I know about X" | `wiki-query` |
| "audit" / "lint" / "find broken links" | `wiki-lint` |
| "dedup my wiki" / "merge duplicates" | `wiki-dedup` |
| "rebuild" / "archive" / "restore" | `wiki-rebuild` |
| "link my pages" / "cross-reference" | `cross-linker` |
| "fix my tags" | `tag-taxonomy` |
| "update wiki" / "sync to wiki" | `wiki-update` |
| "save this" / "/wiki-capture" | `wiki-capture` |
| "/wiki-research [topic]" | `wiki-research` |
| "create a dashboard" / "table of all X" | `wiki-dashboard` (SQL-rendered markdown under `/_meta/`) |
| "synthesize my wiki" / "/wiki-synthesize" | `wiki-synthesize` |
| "color my graph" / "colorize" | `graph-colorize` |
| "switch wiki profile" / "change notebook" | `wiki-switch` |
| "weekly digest" / "monthly summary" | `wiki-digest` |
| "give me a context pack for X" | `wiki-context-pack` |
| "review staged pages" | `wiki-stage-commit` |
| "create a new skill" | `skill-creator` |
| "/wiki-claude\|wiki-codex\|wiki-hermes\|wiki-pi [topic]" | `wiki-agent` |
| "/memory-bridge" / "compare tool memories" | `memory-bridge` |
| "/daily-update" / "morning sync" | `daily-update` |
| "/impl-validator" | `impl-validator` |
| "/wiki-switch NAME" / "switch vault" | `wiki-switch` |
| "/wiki-digest" / "what did I learn this week" | `wiki-digest` |

The `graph-colorize` skill is **disabled in this fork** — it operated on `<vault>/.obsidian/graph.json`, which has no SiYuan equivalent. The skill file remains for reference but exits early with a "not applicable to SiYuan backend" message.

## Cross-Project Usage

The main use case: you're working in some other project and want to sync knowledge into your wiki or query it. Two global skills handle this — `wiki-update` and `wiki-query`. They work from any directory.

### wiki-update (write to wiki)

1. Resolve config to get `SIYUAN_NOTEBOOK_ID` + `SIYUAN_NOTEBOOK_NAME` and run preflight.
2. Scan the current project: README, source structure, git log, package metadata.
3. Distill what's worth remembering (architecture decisions, patterns, trade-offs — not code listings).
4. Call `fs write --path "/$SIYUAN_NOTEBOOK_NAME/projects/<project-name>" --markdown ... --overwrite`, then `document lookup --notebook "$SIYUAN_NOTEBOOK_ID"` + `document set-attr --id <id> --attrs-json '{...}'` to mirror frontmatter into custom attributes.
5. `block append` to the cached `/log` doc id, `fs write --overwrite` to `/$SIYUAN_NOTEBOOK_NAME/index` and `/$SIYUAN_NOTEBOOK_NAME/_meta/manifest`.

On repeat runs, it reads `last_commit_synced` from manifest custom attribute and only processes the delta via `git log <last_commit>..HEAD`.

### wiki-query (read from wiki)

1. Resolve config to get `SIYUAN_NOTEBOOK_ID` + `SIYUAN_NOTEBOOK_NAME` and run preflight (read-class — any of `r`/`rw`/`rwd` is fine).
2. Cheap pass: `search query_sql --stmt "SELECT id, hpath, ial FROM blocks WHERE type='d' AND box='$SIYUAN_NOTEBOOK_ID' AND ial LIKE '%custom-tags=%foo%' LIMIT 200"` — pulls titles/tags/summaries from the index without reading any page body. The `box=` clause is **mandatory** — without it, SiYuan's permission filter strips the entire result set if any other open notebook lacks read permission.
3. Only when the cheap pass cannot answer, `fs read --path "/$SIYUAN_NOTEBOOK_NAME/<hpath>"` for full body. The CLI auto-paginates long documents.
4. Backlinks/wikilink graph: `document lookup --notebook "$SIYUAN_NOTEBOOK_ID"` + `search get_backlinks --id <docId> --mode both` (replaces "Grep the entire vault for `\[\[X\]\]`").
5. Return a synthesized answer with `[[wikilink]]` citations.

## Visibility Tags (optional)

Pages can carry a `visibility/` tag to mark their intended reach. **This is entirely optional** — untagged pages behave exactly as they always have (visible everywhere). The system stays single-notebook, single source of truth.

| Tag | Meaning |
|---|---|
| *(no tag)* | Same as `visibility/public` — visible in all modes |
| `visibility/public` | Explicitly public — visible in all modes |
| `visibility/internal` | Team-only — excluded when querying in filtered mode |
| `visibility/pii` | Sensitive data — excluded when querying in filtered mode |

**Filtered mode** is opt-in, triggered by phrases like "public only", "user-facing answer", "no internal content", or "as a user would see it" in a query. Default mode shows everything.

`visibility/` tags are **system tags** — they don't count toward the 5-tag limit and are listed separately from domain/type tags in the taxonomy.

## Core Principles

- **Compile, don't retrieve.** The wiki is pre-compiled knowledge. Update existing pages — don't append or duplicate.
- **Track everything.** Update `/<notebook>/_meta/manifest` after ingesting; append to `/<notebook>/log` and rewrite `/<notebook>/index` and `/<notebook>/hot` after any write operation.
- **Connect with `[[wikilinks]]`.** Every page should link to related pages. SiYuan parses `[[wikilink]]` markdown natively.
- **Custom attributes are required.** Every wiki page sets `custom-title`, `custom-category`, `custom-tags`, `custom-sources`, `custom-created`, `custom-updated` (and matching YAML frontmatter in the body).
- **Single source of truth.** Visibility tags shape how content is surfaced — they don't duplicate or separate it.
- **Keep context warm.** `/<notebook>/hot` is a ~500-word semantic snapshot of recent activity. Every write skill rewrites it in full so the next session can pick up where the last one left off without crawling the notebook.
- **Index is eventually consistent.** Right after `fs write`, do not trust `search fulltext` to find the new content — read by path. Wait until the next skill invocation for index-based queries.

## Architecture Reference

For the full SiYuan storage protocol, primitives table, and skill-by-skill rewrite notes, read `.skills/llm-wiki/SKILL.md`. For the migration history (why this fork exists and how it differs from obsidian-wiki), read `siyuan-wiki-migration-plan.md` at the project root of the original migration workspace.
