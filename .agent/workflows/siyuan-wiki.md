---
alwaysApply: true
description: SiYuan-backed Wiki skill-based framework — routing, conventions, and core rules.
---

# SiYuan-backed Wiki — Agent Context

This project is a **skill-based framework** for building and maintaining a SiYuan-hosted knowledge base. All wiki reads and writes go through the `siyuan-sisyphus` CLI; the wiki itself lives inside one named SiYuan notebook, never as a folder of `.md` files on disk.

## Quick Orientation

1. Read `~/.siyuan-wiki/config` (or `.env` in this repo) for `SIYUAN_NOTEBOOK_ID` (immutable id, used for `--notebook` and `query_sql ... WHERE box=`) and `SIYUAN_NOTEBOOK_NAME` (used for `fs *` workspace paths and human-readable display). Both are required.
2. Read `/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest` (`siyuan-sisyphus fs read`) to see what's already been ingested. Strip the ` ```json … ``` ` fence to parse.
3. Skills live in `.skills/` (also exposed under `.agents/skills/`, `.claude/skills/`, etc. via symlinks). Each subfolder has a `SKILL.md`.
4. Run preflight before any write-class skill: `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. Halt on failure.

## When to Use Skills

| User says something like… | Read this skill |
|---|---|
| "set up my wiki" / "initialize" | `wiki-setup` |
| "ingest" / "add this to the wiki" | `wiki-ingest` |
| "import my Claude history" | `claude-history-ingest` |
| "import my Codex history" | `codex-history-ingest` |
| "import my Hermes history" | `hermes-history-ingest` |
| "import my OpenClaw history" | `openclaw-history-ingest` |
| "import my Copilot history" | `copilot-history-ingest` |
| "import my Pi history" | `pi-history-ingest` |
| "find that conversation about X in <agent>" | `wiki-agent` (cross-tool query-driven ingest) |
| "process this export" / "ingest this data" | `data-ingest` |
| "ingest this URL" / "save this page" | `ingest-url` |
| "save this conversation" | `wiki-capture` |
| "research X" | `wiki-research` |
| "what's the status" / "show the delta" | `wiki-status` |
| "what do I know about X" | `wiki-query` |
| "give me a context pack for X" | `wiki-context-pack` |
| "weekly digest" / "monthly summary" | `wiki-digest` |
| "audit" / "lint" / "find broken links" | `wiki-lint` |
| "find duplicates" / "merge similar pages" | `wiki-dedup` |
| "synthesize" / "find connections between concepts" | `wiki-synthesize` |
| "rebuild" / "archive" / "restore" | `wiki-rebuild` |
| "review staged pages" | `wiki-stage-commit` |
| "link my pages" / "cross-reference" | `cross-linker` |
| "fix my tags" | `tag-taxonomy` |
| "color my graph" / "colorize" | `graph-colorize` |
| "create a dashboard" / "show all X as a table" | `wiki-dashboard` |
| "update wiki" / "sync to wiki" | `wiki-update` |
| "switch wiki profile" / "change notebook" | `wiki-switch` |
| "browse codex memory" / "compare AI tool memories" | `memory-bridge` |

## Core Rules

- **Compile, don't retrieve** — update existing pages, don't append or duplicate.
- **Track everything** — update `/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest`, `/<SIYUAN_NOTEBOOK_NAME>/index`, and `/<SIYUAN_NOTEBOOK_NAME>/log` after every operation.
- **Two-call write pattern** — every page write is `fs write --overwrite` (whole body, including YAML frontmatter) **plus** `document set-attr` (mirror frontmatter into `custom-*` attributes so the SQL index can hit it without reading bodies). Never use `block update` for multi-line content — it truncates.
- **Mandatory `box=` predicate** — every `query_sql` MUST include `WHERE box='<SIYUAN_NOTEBOOK_ID>'`. Without it, SiYuan's permission filter strips the result set if any other open notebook lacks read permission.
- **Connect with `[[wikilinks]]`** — every page should link to related pages. SiYuan parses `[[wikilink]]` markdown natively; backlinks are server-maintained and queryable via `search get_backlinks --id <docId> --mode both` instead of a vault-wide grep.
- **Frontmatter required** — every page needs `title`, `category`, `tags`, `sources`, `created`, `updated` in the YAML body **and** mirrored to custom attributes.

For full context, read `AGENTS.md` at the repo root.
