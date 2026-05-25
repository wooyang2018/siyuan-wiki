# Setup

A skill-based framework for AI coding agents — Claude Code, Cursor, Windsurf, Pi, Gemini CLI, Google Antigravity, Codex, Hermes, OpenClaw, OpenCode, Aider, Factory Droid, Trae / Trae CN, Kiro, GitHub Copilot (CLI + VS Code Chat) — to build and maintain a knowledge base inside a **SiYuan notebook** using Karpathy's LLM Wiki pattern.

This project is a fork of [obsidian-wiki](https://github.com/Ar9av/obsidian-wiki). The skill workflow is identical; the storage backend is swapped from filesystem-based Obsidian vault to SiYuan's block tree (via the `siyuan-sisyphus` CLI). All path-shaped concepts (vault path, sources dir) become SiYuan-native concepts (notebook name, document hpaths). See `AGENTS.md` for the storage constitution and `.skills/llm-wiki/SKILL.md` for the primitive table.

> Running `bash setup.sh` wires up every supported agent: project-local skill symlinks (`.claude/skills/`, `.cursor/skills/`, `.windsurf/skills/`, `.agents/skills/`, `.kiro/skills/`), global symlinks (`~/.claude/skills/`, `~/.gemini/skills/`, `~/.codex/skills/`, `~/.hermes/skills/`, `~/.openclaw/skills/`, `~/.copilot/skills/`, `~/.trae/skills/`, `~/.trae-cn/skills/`, `~/.kiro/skills/`, `~/.agents/skills/`), and always-on rule files (`CLAUDE.md`, `GEMINI.md`, `AGENTS.md`, `.hermes.md`, `.cursor/rules/…`, `.windsurf/rules/…`, `.kiro/steering/…`, `.agent/rules/…`, `.agent/workflows/…`, `.github/copilot-instructions.md`). See the [Agent Compatibility table in README.md](README.md#agent-compatibility) for the full matrix.

## Prerequisites

1. **SiYuan note** running (desktop or self-hosted server) with API access enabled.
2. **`siyuan-sisyphus` CLI** installed and configured. The agent calls this binary for every read/write to the notebook. Install per its docs and verify:

   ```bash
   siyuan-sisyphus --version
   siyuan-sisyphus notebook list --json
   ```

   The second command must return a JSON list of your notebooks. If it errors, fix the profile in `~/.config/siyuan-sisyphus/config.toml` before continuing — none of the skills will work until preflight passes.

3. **A target notebook with `rwd` permissions** in SiYuan. Read-only or `rw` (no `d`) notebooks will block destructive primitives (`fs rm`, `fs mv`, etc.) used by `wiki-lint`, `cross-linker`, and `wiki-rebuild`. The skill will refuse to run rather than silently skip.

## Quick Start

### 1. Set your notebook name

```bash
cp .env.example .env
```

Open `.env` and set `SIYUAN_NOTEBOOK_NAME` to a SiYuan notebook **name** (not a filesystem path). You can leave `SIYUAN_NOTEBOOK_ID` empty for now — `setup.sh` will fill it in by looking up the name against `siyuan-sisyphus notebook list --json`.

```
SIYUAN_NOTEBOOK_ID=
SIYUAN_NOTEBOOK_NAME=my-knowledge-base
```

If the notebook does not yet exist, `wiki-setup` (run from inside an agent) will offer to create it and capture the id afterwards. If two of your notebooks share the same name, `setup.sh` will surface the ids and ask you to pick one.

### 2. Run setup.sh

```bash
bash setup.sh
```

It will:

- Run a preflight (`siyuan-sisyphus --version` + `notebook list --json`) and fail loudly if the CLI isn't ready.
- Prompt for the notebook name if `.env` doesn't have one.
- Resolve the name to a notebook id, detect duplicates, and write both `SIYUAN_NOTEBOOK_ID` and `SIYUAN_NOTEBOOK_NAME` back to `.env`.
- Run `notebook get-permissions` against the resolved id and report the access level (`r` / `rw` / `rwd`) so you know which skills will run.
- Write `~/.siyuan-wiki/config` (id + name + repo path) so skills work from any project.
- Symlink `.skills/*` into every supported agent's discovery path.
- Bootstrap `.hermes.md` → `AGENTS.md`.

### 3. Point an agent at the skills

Open this project in your coding agent and tell it what you want:

| What you say | Skill triggered |
|---|---|
| "Set up my wiki" | `wiki-setup` |
| "Ingest my documents from ~/research" | `wiki-ingest` |
| "/wiki-history-ingest claude" or "/wiki-history-ingest codex" | `wiki-history-ingest` |
| "Import my Claude history" | `claude-history-ingest` |
| "Import my Codex history" | `codex-history-ingest` |
| "Import my Pi history" | `pi-history-ingest` |
| "Process this ChatGPT export" | `data-ingest` |
| "What's the status of my wiki?" | `wiki-status` |
| "What do I know about X?" | `wiki-query` |
| "Audit my wiki" | `wiki-lint` |
| "Rebuild from scratch" | `wiki-rebuild` |

The agent reads the skills from `.skills/`, reads `.env` for the notebook name, runs preflight, and does the work via `siyuan-sisyphus`.

### 4. Open in SiYuan

Switch to your SiYuan client and open the notebook. Pages, `[[wikilinks]]`, and the graph view are all native SiYuan features. No filesystem inspection needed.

## What Can It Ingest?

Anything text-based:

| Source | Skill | What it reads |
|---|---|---|
| Markdown, PDFs, text files | `wiki-ingest` | Any document directory |
| Claude Code history | `claude-history-ingest` | `~/.claude/` — conversations, memories, sessions |
| Codex CLI history | `codex-history-ingest` | `~/.codex/` — sessions, rollouts, history index |
| Pi agent sessions | `pi-history-ingest` | `~/.pi/agent/sessions/` — tree-structured JSONL |
| ChatGPT exports | `data-ingest` | `conversations.json` from ChatGPT export |
| Slack / Discord logs | `data-ingest` | Channel export JSON files |
| Meeting transcripts | `data-ingest` | Any text transcript |
| Raw text dumps | `data-ingest` | Anything — CSV, logs, journals, notes |

## Tracking & Delta

The framework tracks everything it ingests in a hidden manifest document at `/<notebook>/_meta/manifest`. The body is a JSON object wrapped in a fenced code block; skills read it via `fs read`, parse out the JSON, mutate, then `fs write --overwrite`. This enables:

- **Status view** — "What's been ingested? What's new? What's changed?"
- **Delta ingestion** — Only process new/modified sources, skip what's already in the wiki
- **Provenance** — Which source produced which wiki page
- **Staleness detection** — Source changed but wiki page hasn't been updated

### Typical workflow

```
"What's the status?"     → wiki-status reads manifest + index, computes the delta
"Ingest the new stuff"   → wiki-ingest processes only the delta (append mode)
"What's the status now?" → wiki-status confirms everything is up to date
```

### When things drift too far

```
"Archive and rebuild"    → wiki-rebuild moves current docs into /_archives/<timestamp>/, clears, ready for fresh ingest
"Restore the old one"    → wiki-rebuild moves docs from /_archives/<timestamp>/ back to root
```

Archives live under the document subtree `/<notebook>/_archives/<timestamp>/` with full snapshots. Nothing is ever deleted — `fs mv` shuffles, never `fs rm`.

## Notebook Structure

```
<notebook>
├── concepts/           # Global knowledge — ideas, theories, mental models
├── entities/           # People, orgs, tools
├── skills/             # How-to knowledge, procedures
├── references/         # Source summaries
├── synthesis/          # Cross-cutting analysis
├── journal/            # Timestamped logs
├── projects/           # Per-project knowledge
│   ├── my-project/
│   │   ├── _project
│   │   ├── concepts/
│   │   └── skills/
│   └── another-project/
│       └── …
├── _archives/          # Snapshots for rebuild/restore
├── _raw/               # Staging area for unprocessed captures
├── _meta/
│   ├── manifest        # Ingest tracking ledger (JSON in fenced code block)
│   └── taxonomy        # Controlled tag vocabulary
├── index               # Auto-maintained catalog
├── log                 # Chronological operation log
└── hot                 # Session hot cache
```

Knowledge that's project-specific goes under `projects/<name>/`. Knowledge that's general goes in the global category subtrees. Both are cross-referenced with `[[wikilinks]]`.

## Optional Config

| Variable | What it does | Default |
|---|---|---|
| `SIYUAN_SOURCES_DIR` | Filesystem source directories with docs to ingest (comma-separated) | *(empty — point the agent at specific files)* |
| `SIYUAN_CATEGORIES` | Wiki page category subtrees | `concepts,entities,skills,references,synthesis,journal` |
| `SIYUAN_MAX_PAGES_PER_INGEST` | Max pages updated per ingest | `15` |
| `SIYUAN_PROFILE` | Override `siyuan-sisyphus` profile | *(default profile)* |
| `SIYUAN_PRECHECK` | Run preflight before write-class skills | `true` |
| `CLAUDE_HISTORY_PATH` | Where to find Claude data | *auto-discovers from `~/.claude`* |
| `CODEX_HISTORY_PATH` | Where to find Codex data | *defaults to `~/.codex`* |
| `PI_HISTORY_PATH` | Where to find Pi sessions | *defaults to `~/.pi/agent/sessions`* |
| `LINT_SCHEDULE` | Wiki health check frequency | `weekly` |

## Skills Reference

| Skill | Purpose |
|---|---|
| `llm-wiki` | Core pattern + SiYuan storage protocol — primitives, conventions, danger drill |
| `wiki-setup` | Initialize notebook structure, create index/log/hot/manifest, register categories |
| `wiki-ingest` | Distill source documents into wiki pages (append or full mode) |
| `wiki-history-ingest` | Unified history ingest router (`claude`, `codex`, `hermes`, `openclaw`, `copilot`, `pi`) |
| `data-ingest` | Ingest any raw text — chat exports, logs, transcripts, anything |
| `claude-history-ingest` | Mine `~/.claude` conversations and memories into wiki pages |
| `codex-history-ingest` | Mine `~/.codex` sessions and rollout logs into wiki pages |
| `pi-history-ingest` | Mine `~/.pi/agent/sessions` JSONL history into wiki pages |
| `wiki-status` | Audit: what's ingested, what's pending, delta, recommend action |
| `wiki-rebuild` | Archive current docs, rebuild from scratch, or restore from archive |
| `wiki-query` | Answer questions from the compiled wiki with citations |
| `wiki-lint` | Find orphans, broken links, stale content, contradictions |
| `wiki-update` | Sync current project's knowledge into the notebook (works from any project) |
| `skill-creator` | Create new skills to extend the framework |

## How It Works

No long-running scripts, no API keys baked in. The skills are markdown files that tell an AI agent *how* to operate on your SiYuan notebook via `siyuan-sisyphus`:

1. Agent reads `.env` (or `~/.siyuan-wiki/config`) for the notebook name.
2. Agent runs preflight: `siyuan-sisyphus --version` + `notebook list`.
3. Agent reads `/<notebook>/_meta/manifest` (the JSON-in-fence document) to know what's already been done.
4. Agent reads the relevant skill for instructions.
5. Agent uses `siyuan-sisyphus` primitives (`fs read`, `fs write --overwrite`, `block append`, `document set-attr`, `document lookup`, `search fulltext`, `search query_sql`, `search get_backlinks`) to do the work.
6. Agent rewrites `/_meta/manifest` to track what it did, appends a line to `/log`, rewrites `/index` and `/hot`.
7. Output: SiYuan documents with markdown body + custom attributes mirroring frontmatter, connected by `[[wikilinks]]`.

**The notebook is the artifact. The agent is the maintainer. SiYuan is the viewer.**

## Differences vs. obsidian-wiki

- **No `.obsidian/` config.** SiYuan does not have a vault config dir; nothing equivalent is created.
- **No QMD semantic search.** SiYuan exposes `search fulltext` (BM25-style) and `search query_sql` over the block index natively; both replace QMD with no extra setup.
- **`graph-colorize` re-modeled.** The original wrote `<vault>/.obsidian/graph.json` colorGroups; SiYuan has no centralized color-rules file. The fork's version writes `custom-color` (and optionally `custom-icon`) attributes onto each document via `document set-attr`; SiYuan's graph view, file tree, and backlink panel pick those up automatically.
- **`wiki-dashboard` re-modeled.** The original wrote Obsidian Bases (`.base` YAML) and Dataview query blocks; the fork's version writes a markdown dashboard document under `/_meta/<dashboard-slug>` whose body is a snapshot of `query_sql` output, with the rebuild SQL stored in `custom-rebuild-query` so re-runs can refresh in place. For interactive views, instructions for converting to a SiYuan Database Block (3.0+) are included.
- **Two skills retired.** `obsidian-wiki-ingest` (old fork-named alias for what `wiki-ingest` already does) and `wiki-export` (relied on `.obsidian/` and the Obsidian plugin export pipeline; SiYuan users export via the SiYuan UI's per-document or notebook-level export). Users running these skill names will see "skill not found" — pivot to `wiki-ingest` or the SiYuan UI.
- **Frontmatter is double-written.** Body still has YAML frontmatter (for migrations / human reads). The same fields also live in `custom-*` document attributes for SQL/index queries.

## Extending

Want a new workflow? Use the `skill-creator` skill:

> "Create a skill that generates weekly summaries from my journal entries"

It walks you through drafting, testing, and refining a new skill in `.skills/`. Make sure the skill follows the storage constitution in `AGENTS.md` — every read/write must go through a `siyuan-sisyphus` primitive.
