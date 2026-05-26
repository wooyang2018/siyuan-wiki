---
name: wiki-update
description: >
  Sync the current project's knowledge into the SiYuan-backed siyuan-wiki. Use this skill from any
  project when the user says "update wiki", "sync to wiki", "save this to my wiki", or wants to
  distill what they've been working on into their knowledge base. This is the cross-project skill
  that lets you push knowledge from wherever you are into the notebook — without touching the
  filesystem inside the SiYuan workspace.
---

# Wiki Update — Sync Any Project to Your Wiki

> **Link format (per `llm-wiki/SKILL.md` §15 + §13 calibration note 7):** all internal links between wiki pages — body text, `## Related` lists, `relationships:` mirrors, `redirects_to`, dashboards, anything — are emitted as SiYuan native block references `((<doc-id> "display text"))`. SiYuan does **not** parse `[[wikilink]]` markdown; only block references populate the `refs` table, the backlink index, and the global graph view. Resolve doc ids once via `SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000`. The legacy `[[...]]` notation that appears in some examples below is shorthand for the same target — when you actually emit text, write `((id "text"))`.

You are distilling knowledge from the current project into the user's SiYuan-backed wiki. This skill works from any project directory, not just the siyuan-wiki repo. All wiki writes go through `siyuan-sisyphus`; never touch the SiYuan workspace directly on disk.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md` (walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup). This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`), `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths), `SIYUAN_WIKI_REPO` (path to the cloned siyuan-wiki repo, for reading skill-local references), and `SIYUAN_LINK_FORMAT` (`wikilink` default or `markdown`). Works from any project directory.
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. This is a write-class skill — halt unless permission is `rwd`. Do NOT silently fall back to filesystem writes.
3. Read the manifest to check if this project has been synced before:

   ```
   siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest"
   ```

   Strip the ` ```json … ``` ` fence and parse. If the document doesn't exist, treat this as a fresh notebook and prompt the user to run `wiki-setup` first.
4. Read the index to know what the wiki already contains:

   ```
   siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/index"
   ```

When writing internal links in Steps 4–5, apply the link format from `llm-wiki/SKILL.md` (Link Format section) using the `SIYUAN_LINK_FORMAT` value.

## Step 1: Understand the Project

Figure out what this project is by scanning the current working directory (filesystem reads are fine — sources still live on disk):

- `README.md`, `docs/`, any markdown files
- Source structure (frameworks, languages, key abstractions)
- `package.json`, `pyproject.toml`, `go.mod`, `Cargo.toml` or whatever defines the project
- Git log (focus on commit messages that signal decisions, not "fix typo" stuff)
- Agent memory files if they exist (`.claude/`, `.codex/`, `AGENTS.md` in the project)

Derive a clean project name from the directory name. Slug it: lowercase, dashes for spaces, no special characters. This is `<project-slug>` for the rest of the steps.

## Step 2: Compute the Delta

Look up this project in the manifest's `projects.<project-slug>` entry:

- **First time?** Full scan. Everything is new.
- **Synced before?** Look at `last_commit_synced`. Only consider what changed since then. Use `git log <last_commit>..HEAD --oneline` to see what's new.

If nothing meaningful changed since last sync, tell the user and stop without writing anything.

## Step 3: Decide What to Distill

This is the core question from Karpathy's pattern: **what would you want to know about this project if you came back in 3 months with zero context?**

Worth distilling:

- Architecture decisions and *why* they were made
- Patterns discovered while building (things you'd Google again otherwise)
- What tools, services, APIs the project depends on and how they're wired together
- Key abstractions, how they connect, what the mental model is
- Trade-offs that were evaluated, what was picked and why
- Things learned while building that aren't obvious from reading the code

Not worth distilling:

- File listings, boilerplate, config that's obvious
- Individual bug fixes with no broader lesson
- Dependency versions, lock file contents
- Implementation details the code already says clearly
- Routine changes anyone could read from the diff

The heuristic: **if reading the codebase answers the question, don't wiki it. If you'd have to re-derive the reasoning by reading git blame across 20 commits, wiki it.**

## Step 4: Distill into Wiki Pages

### Project-specific knowledge

Goes under `/<SIYUAN_NOTEBOOK_NAME>/projects/<project-slug>/`:

```
projects/<project-slug>/
├── <project-slug>          ← project overview document (named after the slug, no extension)
├── concepts/               ← project-specific ideas, architectures
├── skills/                 ← project-specific how-tos, patterns
└── references/             ← project-specific source summaries
```

The overview document should have:

- What the project is (one paragraph)
- Key concepts and how they connect
- Links to project-specific and global wiki pages

### Global knowledge

Things that aren't project-specific go in the global category subtrees:

| What you found | Where it goes |
|---|---|
| A general concept learned | `/<SIYUAN_NOTEBOOK_NAME>/concepts/<slug>` |
| A reusable pattern or technique | `/<SIYUAN_NOTEBOOK_NAME>/skills/<slug>` |
| A tool/service/person | `/<SIYUAN_NOTEBOOK_NAME>/entities/<slug>` |
| Cross-project analysis | `/<SIYUAN_NOTEBOOK_NAME>/synthesis/<slug>` |

### Page format

Every page is written via `fs write --overwrite` and has YAML frontmatter at the top of the body. The same fields are then mirrored into custom attributes (the SiYuan-side index for cheap retrieval).

```markdown
---
title: >-
    Page Title
category: concepts
tags: [tag1, tag2]
sources: [projects/<project-slug>]
summary: >-
    One or two sentences (≤200 chars) describing what this page covers.
provenance:
  extracted: 0.6
  inferred: 0.35
  ambiguous: 0.05
base_confidence: 0.59
lifecycle: draft
lifecycle_changed: <TIMESTAMP_DATE>
created: <TIMESTAMP>
updated: <TIMESTAMP>
---

# Page Title

- A fact the codebase or a doc actually states.
- A reason the design works this way. ^[inferred]

Use `((doc-id "display text"))` block references to connect to other pages (see §15).
```

Use folded scalar syntax (`title: >-`, `summary: >-`) to keep frontmatter parser-safe across punctuation (`:`, `#`, quotes) without escaping rules. Indent the value by two spaces under the folded marker.

**Write a `summary:` frontmatter field** on every new/updated page (1–2 sentences, ≤200 chars). For project sync, a good summary answers "what does this page tell me about the project I wouldn't guess from its title?" This field powers cheap retrieval by `wiki-query` via `query_sql`.

**Apply provenance markers** per `llm-wiki` (Provenance Markers section). For project sync specifically:

- **Extracted** — anything visible in the code, config, or a doc/commit message: file structure, dependencies, function signatures, what a file does.
- **Inferred** — *why* a decision was made, design rationale, trade-offs, "the team chose X because Y" — unless a commit message, doc, or ADR states it explicitly.
- **Ambiguous** — when the code and docs disagree, or when there's clearly an in-progress migration with two patterns living side by side.

Compute the rough fractions and write the `provenance:` block on every new/updated page.

### Write the page (two-call pattern)

```
siyuan-sisyphus fs write \
  --path "/<SIYUAN_NOTEBOOK_NAME>/projects/<project-slug>/<project-slug>" \
  --overwrite \
  --markdown "<full-body-with-frontmatter>"
```

Then mirror the YAML frontmatter into custom attributes (these populate the `ial` column that `query_sql` reads — without this step, the page is invisible to the cheap retrieval pass):

```
siyuan-sisyphus document lookup --notebook "<SIYUAN_NOTEBOOK_ID>" --hpath "/projects/<project-slug>/<project-slug>"
# → returns <doc-id>

siyuan-sisyphus block set-attrs --id <doc-id> --attrs '{
  "custom-title": "<title>",
  "custom-category": "projects",
  "custom-tags": "<tag1,tag2>",
  "custom-sources": "projects/<project-slug>",
  "custom-summary": "<summary>",
  "custom-base-confidence": "0.59",
  "custom-lifecycle": "draft",
  "custom-tier": "supporting",
  "custom-updated": "<TIMESTAMP>"
}'
```

The `document lookup → set-attr` pair is run once per page-write. Cache the doc id back into manifest's `_meta.cached_doc_ids` if you'll touch this page again in the same session.

### Updating vs creating

- Before creating a new page, check the index pass with `query_sql` (see Step 0 of `wiki-query`):

  ```
  siyuan-sisyphus search query_sql --stmt "
    SELECT id, hpath, ial FROM blocks
    WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
      AND hpath IN ('/concepts/<candidate-slug>', '/entities/<candidate-slug>', '/skills/<candidate-slug>')
    LIMIT 10
  "
  ```

- If a page already exists, **merge** new information into it. Don't create duplicates. Read the existing body via `fs read`, integrate the new findings, write the merged body via `fs write --overwrite`, update `updated` in both YAML and custom attrs, and add this project to `custom-sources`.
- If you're creating a new page, write it as above. **Parent documents must already exist** — `fs write` does NOT auto-create missing parents. The canonical category roots (`/concepts`, `/entities`, `/skills`, `/references`, `/synthesis`, `/journal`, `/projects`, `/_meta`) are seeded by `wiki-setup` so writes one level deep (e.g. `/projects/<project-slug>`) succeed. If your write goes deeper (e.g. `/projects/<project-slug>/notes/<sub-slug>`), seed the intermediate parent (`/projects/<project-slug>/notes`) first with a one-line placeholder body.

## Step 5: Cross-link

After creating/updating pages:

- Add `((doc-id "text"))` block references from new pages to existing related pages (per §13 note 7, `[[X]]` is NOT parsed by SiYuan).
- Add `((doc-id "text"))` block references from existing pages back to the new ones where relevant. Update each parent via `fs write --overwrite` with the merged body — `block update` truncates multi-line markdown.
- Link the project overview to all project-specific pages and relevant global pages.

You don't need to maintain a reciprocal-link store; SiYuan's backlink index is server-maintained and queryable via `search get_backlinks --id <doc-id> --mode both`.

## Step 6: Update Tracking

### Update the manifest

Read the manifest body, parse the JSON inside the fence, mutate the `projects.<project-slug>` entry, then write the whole document back:

```json
{
  "projects": {
    "<project-slug>": {
      "source_cwd": "/absolute/path/to/project",
      "last_synced": "<TIMESTAMP>",
      "last_commit_synced": "abc123f",
      "pages_in_notebook": [
        "projects/<project-slug>/<project-slug>",
        "concepts/<some-concept>"
      ]
    }
  }
}
```

```
siyuan-sisyphus fs write \
  --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest" \
  --overwrite \
  --markdown "$(printf '# Manifest\n\n```json\n%s\n```\n' "$JSON_BODY")"
```

Hold this write until pages, log, index, and hot have all succeeded — that way a mid-write crash doesn't leave the manifest claiming pages that aren't actually written.

### Update the index

```
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/index" --overwrite --markdown "<rebuilt-index>"
```

Add entries for any new pages created. Re-rendering the whole index from `query_sql` is cheap enough on every update — don't try to splice incrementally.

### Append to the log

Use the cached `log` doc id from manifest's `_meta.cached_doc_ids` (do one `document lookup --notebook "<SIYUAN_NOTEBOOK_ID>" --hpath "/log"` and cache it back if missing):

```
siyuan-sisyphus block append \
  --parent-id <log-doc-id> \
  --data-type markdown \
  --data "- [<TIMESTAMP>] WIKI_UPDATE project=<project-slug> pages_updated=X pages_created=Y source_cwd=/path/to/project"
```

### Update hot

Read `/<SIYUAN_NOTEBOOK_NAME>/hot` (create from the template in `wiki-ingest` if missing). Rewrite **Recent Activity** with what was just synced — last 3 operations max. Update **Active Threads** if this project is an ongoing focus. Update **Key Takeaways** with the most important architectural insight or decision surfaced during this sync. Update the `updated` timestamp in the body's YAML and via `block set-attrs`.

```
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/hot" --overwrite --markdown "<rebuilt-hot>"
```

Write conceptually: "Synced siyuan-wiki — added wiki-capture and wiki-research skills, core new capabilities are autonomous web research and conversation capture."

## Tips

- **Be aggressive about merging.** If the project uses React Server Components, don't create a new page if `/<SIYUAN_NOTEBOOK_NAME>/concepts/react-server-components` already exists. Update the existing one and add this project to `custom-sources`.
- **Consult the tag taxonomy.** Read `/<SIYUAN_NOTEBOOK_NAME>/_meta/taxonomy` if it exists, and use canonical tags.
- **Don't copy code.** Distill the *knowledge*, not the implementation. "This project uses a debounced search pattern with 300ms delay" is useful. Pasting the actual debounce function is not.
- **Project overview is the anchor.** The `<project-slug>` overview document is what you'd read to get oriented. Make it good.
- **Index is eventually consistent.** Right after `fs write`, do not trust `search fulltext` to find the new page — read by path. The `query_sql ial` lookup based on `custom-*` attributes catches up faster (custom attribute writes appear immediately) but only after the `block set-attrs` call returns.
