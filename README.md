# siyuan-wiki

A knowledge management system inspired by [a gist](https://gist.github.com/karpathy/442a6bf555914893e9891c11519de94f) published by Andrej Karpathy about maintaining a personal knowledge base with LLMs — the "LLM Wiki" pattern.

Instead of asking an LLM the same questions over and over (or doing RAG every time), you compile knowledge once into interconnected pages and keep them current. In this fork, **[SiYuan](https://github.com/siyuan-note/siyuan)** is the viewer and the LLM is the maintainer.

This is a fork of [obsidian-wiki](https://github.com/Ar9av/obsidian-wiki) with the storage backend swapped from filesystem-based Obsidian vault to SiYuan's block tree (via the [`siyuan-sisyphus`](https://github.com/) CLI). The skill workflow is identical; the writes go into a SiYuan notebook. See `AGENTS.md` for the storage constitution and `siyuan-wiki-migration-plan.md` for the migration history.

The whole thing is a set of markdown skill files that any AI coding agent (Claude Code, Cursor, Windsurf, Pi, Codex, Gemini CLI, Hermes, OpenClaw, OpenCode, Aider, Factory Droid, Trae, Kiro, GitHub Copilot, …) can read and execute. You point it at a SiYuan notebook and tell it what to do.

## Prerequisites

- **A running [SiYuan](https://b3log.org/siyuan/) instance** (desktop or server) with the API enabled and a target notebook with `rwd` permissions.
- **`siyuan-sisyphus` CLI** installed and configured. Verify with:
  ```bash
  siyuan-sisyphus --version
  siyuan-sisyphus notebook list --json
  ```
  The second command must return a JSON list of notebooks. If it errors, fix your `siyuan-sisyphus` profile before continuing — none of the skills work until preflight passes.

## Quick Start

### Install via git clone

```bash
git clone <this-fork-url> siyuan-wiki
cd siyuan-wiki
bash setup.sh
```

`setup.sh` runs the SiYuan preflight, asks for your notebook name, writes the config to `~/.siyuan-wiki/config`, symlinks skills into all your agents, and installs `wiki-update` globally so you can use it from any project.

`SIYUAN_NOTEBOOK_ID` and `SIYUAN_NOTEBOOK_NAME` together identify the wiki notebook. The id is immutable and disambiguates same-named notebooks; the name only feeds `fs *` workspace paths and human-readable output. `setup.sh` discovers both via `siyuan-sisyphus notebook list --json` after asking you for the name. If the notebook does not exist yet, `wiki-setup` will offer to create it.

Open the project in your agent and say **"set up my wiki"**. That's it.

## Agent Compatibility

Works with **any AI coding agent** that can read files and shell out to a CLI — Claude Code, Cursor, Windsurf, Pi, Codex, Gemini CLI, Hermes, OpenClaw, OpenCode, Aider, Factory Droid, Trae, Kiro, GitHub Copilot, and more. `setup.sh` handles skill discovery for each one automatically.

<details>
<summary><b>Supported agents and manual setup instructions</b></summary>

| Agent | Bootstrap | Skills Directory | Slash Commands |
|---|---|---|---|
| **[Claude Code](https://claude.ai/code)** | `CLAUDE.md` | `.claude/skills/` + `~/.claude/skills/` | ✅ `/wiki-ingest`, `/wiki-status`, etc. |
| **[Cursor](https://cursor.com)** | `.cursor/rules/siyuan-wiki.mdc` | `.cursor/skills/` | ✅ `/wiki-ingest`, `/wiki-status`, etc. |
| **[Windsurf](https://windsurf.com)** | `.windsurf/rules/siyuan-wiki.md` | `.windsurf/skills/` | ✅ via Cascade |
| **[Codex (OpenAI)](https://openai.com/codex)** | `AGENTS.md` | `~/.codex/skills/` | `$wiki-ingest` (Codex uses `$`) |
| **[Gemini CLI](https://github.com/google-gemini/gemini-cli)** | `GEMINI.md` | `~/.gemini/skills/` | ✅ `/wiki-ingest`, `/wiki-query`, etc. |
| **[Google Antigravity](https://antigravity.google)** | `.agent/rules/` + `.agent/workflows/` | `.agents/skills/` | ✅ via workflows registry |
| **[Kiro IDE/CLI](https://kiro.dev)** | `.kiro/steering/siyuan-wiki.md` | `.kiro/skills/` + `~/.kiro/skills/` | ✅ `/wiki-ingest`, `/wiki-status`, etc. |
| **[Hermes](https://hermes-agent.nousresearch.com)** | `.hermes.md` | `~/.hermes/skills/` | ✅ `/wiki-history-ingest hermes`, etc. |
| **[OpenClaw](https://openclaw.ai)** | `AGENTS.md` | `~/.openclaw/skills/` + `~/.agents/skills/` | ✅ `/wiki-ingest`, `/wiki-history-ingest openclaw`, etc. |
| **[OpenCode](https://opencode.ai)** | `AGENTS.md` | `~/.agents/skills/` | ✅ `/wiki-ingest`, `/wiki-query`, etc. |
| **[Aider](https://aider.chat)** | `AGENTS.md` | `~/.agents/skills/` | Describe intent in chat |
| **[Factory Droid](https://factory.ai)** | `AGENTS.md` | `~/.agents/skills/` | ✅ `/wiki-ingest`, `/wiki-query`, etc. |
| **[Trae](https://trae.ai)** / **Trae CN** | `AGENTS.md` | `~/.trae/skills/` / `~/.trae-cn/skills/` | ✅ via Agent tool |
| **GitHub Copilot (VS Code)** | `.github/copilot-instructions.md` | — | Describe intent in chat |
| **GitHub Copilot (CLI)** | — | `~/.copilot/skills/` | ✅ `/wiki-ingest`, `/wiki-query`, etc. |
| **[Kilocode](https://kilo.ai/)** | `AGENTS.md` / `CLAUDE.md` | `.agents/skills/` + `.claude/skills/` | ✅ `/wiki-ingest`, `/wiki-status`, etc. |
| **[Pi](https://pi.dev)** | `AGENTS.md` | `.pi/skills/` + `~/.pi/agent/skills/` | ✅ `/wiki-ingest`, `/wiki-history-ingest pi`, etc. |

> Each agent has its own convention for discovering skills. `setup.sh` symlinks the canonical `.skills/` directory into each agent's expected location. You write skills once, every agent can use them.

</details>

## How it works

Every ingest runs through four stages:

**1. Ingest.** The agent reads source material directly off the filesystem. It handles whatever you throw at it: markdown files, PDFs, JSONL conversation exports, plain text logs, chat exports, meeting transcripts, and images (vision-capable model required). No preprocessing pipeline.

**2. Extract.** From the raw source, the agent pulls out concepts, entities, claims, relationships, and open questions. A conversation about debugging a React hook yields a "stale closure" pattern. A research paper yields the key idea and its caveats. Each page also gets a 1–2 sentence `summary` that's mirrored into the document's `custom-summary` attribute — later queries use this for tiered retrieval without opening the page body.

**3. Resolve.** New knowledge gets merged against what's already in the wiki. If a concept page exists, the agent updates it via `siyuan-sisyphus fs write --overwrite`. If it's genuinely new, a page gets created. Sources are tracked in custom attributes so every claim stays attributable.

**4. Schema.** The wiki schema isn't fixed upfront. It emerges from your sources and evolves as you add more. The agent maintains coherence: categories stay consistent, wikilinks point to real documents, the index reflects what's actually there.

A hidden manifest document at `/<notebook>/_meta/manifest` (JSON wrapped in a fenced code block) tracks every source that's been ingested — path, timestamps, which wiki pages it produced. On the next ingest, the agent reads the manifest, computes the delta, and only processes what's new or changed.

## Storage backend (vs. obsidian-wiki)

Every read/write goes through `siyuan-sisyphus`. Concept mapping:

| obsidian-wiki | siyuan-wiki |
|---|---|
| `$VAULT` filesystem path | notebook by name |
| `concepts/foo.md` file | `/<notebook>/concepts/foo` document |
| YAML frontmatter | `custom-*` document attributes (mirrored from YAML body) |
| Grep `\[\[X\]\]` for backlinks | `search get_backlinks --id <docId> --json` |
| `Glob "*.md"` for page list | `search query_sql "SELECT id, hpath, ial FROM blocks WHERE type='d' AND box='<notebook>'"` |
| `index.md` / `log.md` / `hot.md` files | fixed-path documents `/<notebook>/index`, `/log`, `/hot` |
| `.manifest.json` file | hidden document `/<notebook>/_meta/manifest`, body wrapped in ` ```json ... ``` ` |
| `.obsidian/graph.json` | not applicable (SiYuan has its own graph view) |
| QMD semantic search | native `search fulltext` + `search query_sql` |

Three hard rules:

- Whole-page rewrites use `fs write --overwrite`. Never use `block update` for multi-line content (it silently truncates at the first newline).
- Incremental log appends use `block append --data-type markdown`. Cache parent doc ids in `_meta/manifest` to skip repeated `document lookup` calls.
- Frontmatter is double-written: YAML at the top of the document body (for migrations / human reads) **and** mirrored into `custom-*` attributes (for SQL/index queries).

Before any destructive primitive (`fs rm`, `fs mv`, `find_replace`, `tag remove`), the skill must restate the impact and obtain user approval. Notebooks without `d` permission make destructive primitives error out rather than silently skip.

See `AGENTS.md` for the full primitive table and `.skills/llm-wiki/SKILL.md` for skill-by-skill rewrite notes.

## What we kept from Karpathy's pattern (and added on top)

- **Delta tracking.** A manifest tracks every source file ingested: path, timestamps, which wiki pages it produced. When you come back later, it computes the delta and only processes what's new or changed. You're not re-ingesting your entire document library every time.

- **Project-based organization.** Knowledge gets filed under `projects/<name>/` when project-specific, globally when not. Both are cross-referenced with `[[wikilinks]]` (SiYuan parses these natively).

- **Archive and rebuild.** When the wiki drifts too far from sources, archive the whole thing (timestamped snapshot inside `/_archives/`, nothing lost) and rebuild from scratch. Or restore any previous archive via `fs mv`.

- **Multi-agent ingest.** Documents, PDFs, Claude Code history (`~/.claude`), Codex sessions (`~/.codex/`), Hermes memories (`~/.hermes/`), OpenClaw `MEMORY.md` and sessions (`~/.openclaw/`), Pi sessions (`~/.pi/agent/sessions/`), Windsurf data (`~/.windsurf`), ChatGPT exports, Slack logs, meeting transcripts, raw text. Dedicated skills for each plus a catch-all ingest skill for arbitrary text exports.

- **Cross-agent targeted search.** `/wiki-claude`, `/wiki-codex`, `/wiki-hermes`, `/wiki-openclaw`, `/wiki-copilot`, `/wiki-pi` — query-driven ingest from a specific agent's raw history. Different from bulk ingest: this is topic-first, not session-first. Pair with `/memory-bridge diff` to see what each tool uniquely contributed to a topic.

- **Audit and lint.** Find orphaned pages, broken wikilinks, stale content, contradictions, missing custom attributes. See a dashboard of what's been ingested vs what's pending.

- **Automated cross-linking.** After ingesting new pages, the cross-linker scans the notebook for unlinked mentions and weaves them in with `[[wikilinks]]`. Uses `search query_sql` to find candidate pages by title/aliases — no Glob over the filesystem.

- **Tag taxonomy.** A controlled vocabulary stored in `/<notebook>/_meta/taxonomy`, with a skill that audits and normalizes tags across the entire notebook.

- **Provenance tracking.** Every claim is tagged: extracted (default), `^[inferred]` (LLM synthesis), or `^[ambiguous]` (sources disagree). A `provenance` block in the body and `custom-provenance` attribute summarize the mix per page; `wiki-lint` flags pages drifting into mostly speculation.

- **Multimodal sources.** Screenshots, whiteboard photos, slide captures, and diagrams ingest the same way as text — the agent transcribes any visible text verbatim and tags interpreted content as inferred. Requires a vision-capable model.

- **Tiered retrieval.** `wiki-query` reads `custom-title`, `custom-tags`, and `custom-summary` from the index first via `search query_sql`, and only opens page bodies when the cheap pass can't answer. SiYuan's index makes this O(log n) regardless of notebook size.

- **`_raw/` staging subtree.** Drop rough notes into `/<notebook>/_raw/` via `fs write`. The next `wiki-ingest` run promotes them to proper wiki pages and removes the originals. Configured via `SIYUAN_RAW_DIR` (defaults to `_raw`).

- **Native SiYuan search.** `search fulltext` (BM25-style) and `search query_sql` over the block tree replace QMD entirely. No external indexer to install or maintain.

## Skills

Everything lives in `.skills/`. Each skill is a markdown file the agent reads when triggered:

| Skill                   | What it does                                      | Slash Command            |
| ----------------------- | ------------------------------------------------- | ------------------------ |
| `wiki-setup`            | Initialize notebook structure                     | `/wiki-setup`            |
| `wiki-ingest`           | Distill documents into wiki pages                 | `/wiki-ingest`           |
| `wiki-history-ingest`   | Unified history router (`claude`, `codex`, `hermes`, `pi`) | `/wiki-history-ingest <claude\|codex\|hermes\|pi>` |
| `claude-history-ingest` | Mine `~/.claude` conversations and memories      | `/claude-history-ingest` |
| `codex-history-ingest`  | Mine `~/.codex` sessions and rollout logs        | `/codex-history-ingest`  |
| `hermes-history-ingest` | Mine `~/.hermes` memories and sessions           | `/hermes-history-ingest` |
| `openclaw-history-ingest` | Mine `~/.openclaw` MEMORY.md and sessions      | `/openclaw-history-ingest` |
| `copilot-history-ingest` | Mine `~/.copilot` CLI session history           | `/copilot-history-ingest` |
| `pi-history-ingest`     | Mine `~/.pi/agent/sessions` JSONL history        | `/pi-history-ingest`     |
| `data-ingest`           | Ingest any text — chat exports, logs, transcripts | `/data-ingest`           |
| `ingest-url`            | Fetch and ingest a URL directly into the wiki    | `/ingest-url <url>`      |
| `wiki-status`           | Show what's ingested, what's pending, the delta  | `/wiki-status`           |
| `wiki-rebuild`          | Archive, rebuild from scratch, or restore        | `/wiki-rebuild`          |
| `wiki-query`            | Answer questions from the wiki                   | `/wiki-query`            |
| `wiki-lint`             | Find broken links, orphans, contradictions       | `/wiki-lint`             |
| `cross-linker`          | Auto-discover and insert missing wikilinks       | `/cross-linker`          |
| `tag-taxonomy`          | Enforce consistent tag vocabulary across pages   | `/tag-taxonomy`          |
| `llm-wiki`              | Storage protocol + page templates                | `/llm-wiki`              |
| `wiki-update`           | Sync current project's knowledge into the wiki   | `/wiki-update`           |
| `wiki-capture`          | Save the current conversation as a wiki note     | `/wiki-capture`          |
| `wiki-context-pack`     | Token-bounded slice of wiki for downstream consumption | `/wiki-context-pack` |
| `wiki-research`         | Autonomous multi-round web research, self-filed  | `/wiki-research [topic]` |
| `wiki-dashboard`        | SQL-rendered markdown dashboards under `/_meta/` | `/wiki-dashboard`        |
| `wiki-dedup`            | Detect and merge duplicate pages                 | `/wiki-dedup`            |
| `wiki-stage-commit`     | Review and promote pages from `/_staging/`       | `/wiki-stage-commit`     |
| `wiki-synthesize`       | Discover and fill synthesis gaps across concepts | `/wiki-synthesize`       |
| `wiki-digest`           | Weekly / monthly journal digest                  | `/wiki-digest [period]`  |
| `wiki-agent`            | Query-driven ingest from a specific agent's history | `/wiki-claude [topic]`, `/wiki-codex [topic]`, etc. |
| `wiki-switch`           | Manage multiple notebook profiles                | `/wiki-switch [name]`    |
| `memory-bridge`         | Browse and diff knowledge by which AI tool wrote it | `/memory-bridge`      |
| `daily-update`          | Daily maintenance cycle — freshness, index, hot cache | `/daily-update`     |
| `graph-colorize`        | Tint SiYuan documents by tag/category/visibility via `custom-color` attrs | `/graph-colorize` |
| `impl-validator`        | Validate an implementation against its stated goal | `/impl-validator`      |
| `skill-creator`         | Create or modify skills in this framework        | `/skill-creator`         |
| `wiki-dedup`            | Find and merge duplicate pages                   | `/wiki-dedup`            |
| `wiki-digest`           | Weekly/monthly digest of new knowledge           | `/wiki-digest`           |
| `wiki-switch`           | Switch between multiple notebook configs         | `/wiki-switch`           |
| `skill-creator`         | Create new skills                                | `/skill-creator`         |

> **Note:** Slash commands (`/skill-name`) work in Claude Code, Cursor, and Windsurf. In other agents, just describe what you want and the agent will find the right skill.

## Project Structure

```
siyuan-wiki/
├── .skills/                          # ← Canonical skill definitions (source of truth)
│   ├── wiki-setup/SKILL.md
│   ├── wiki-ingest/SKILL.md
│   ├── … (33 skills total)
│   └── llm-wiki/SKILL.md
│
├── CLAUDE.md                         # Bootstrap → Claude Code / Kilocode (→ AGENTS.md)
├── GEMINI.md                         # Bootstrap → Gemini CLI (→ AGENTS.md)
├── AGENTS.md                         # Bootstrap → Codex, OpenCode, Aider, Droid, Trae, Hermes, OpenClaw, Kilocode + storage constitution
├── .hermes.md                        # Bootstrap → Hermes (symlink → AGENTS.md)
├── .cursor/rules/siyuan-wiki.mdc     # Always-on → Cursor (alwaysApply: true)
├── .windsurf/rules/siyuan-wiki.md    # Always-on → Windsurf
├── .kiro/steering/siyuan-wiki.md     # Always-on → Kiro (inclusion: always)
├── .agent/rules/siyuan-wiki.md       # Always-on → Google Antigravity
├── .agent/workflows/siyuan-wiki.md   # Slash-command registry → Google Antigravity
├── .github/copilot-instructions.md   # Always-on → GitHub Copilot (VS Code Chat)
│
├── .claude/skills/   → symlinks to .skills/*  (created by setup.sh)
├── .cursor/skills/   → symlinks to .skills/*  (created by setup.sh)
├── .windsurf/skills/ → symlinks to .skills/*  (created by setup.sh)
├── .agents/skills/   → symlinks to .skills/*  (created by setup.sh)
├── .pi/skills/       → symlinks to .skills/*  (created by setup.sh)
├── .kiro/skills/     → symlinks to .skills/*  (created by setup.sh)
│
├── ~/.claude/skills/              → portable skills (wiki-update, wiki-query)
├── ~/.gemini/skills/              → global symlinks — Gemini CLI
├── ~/.codex/skills/               → global symlinks — Codex
├── ~/.hermes/skills/              → global symlinks — Hermes
├── ~/.openclaw/skills/            → global symlinks — OpenClaw (managed)
├── ~/.copilot/skills/             → global symlinks — GitHub Copilot CLI
├── ~/.trae/skills/                → global symlinks — Trae
├── ~/.trae-cn/skills/             → global symlinks — Trae CN
├── ~/.kiro/skills/                → global symlinks — Kiro CLI
├── ~/.pi/agent/skills/            → global symlinks — Pi
├── ~/.agents/skills/              → global symlinks — OpenCode, Aider, Droid, generic
│
├── setup.sh                          # One-command agent setup (with SiYuan preflight)
├── .env.example                      # Configuration template
├── README.md                         # You are here
├── SETUP.md                          # Detailed setup guide
└── AGENTS.md                         # Storage constitution + skill routing
```

## Using from other projects

The whole point is that your wiki should stay up to date as you work across different codebases. You don't want to come back to the siyuan-wiki repo every time. So `setup.sh` installs two global skills that work from any project: `wiki-update` and `wiki-query`.

When you run `bash setup.sh`, it:

1. Runs the SiYuan preflight (`siyuan-sisyphus --version` + `notebook list`).
2. Writes a config to `~/.siyuan-wiki/config` with your notebook name and the repo location. This is how the skills know where to read and write.
3. Symlinks `wiki-update` and `wiki-query` into `~/.claude/skills/` so they're available everywhere in Claude Code.
4. Symlinks all skills into every agent's global discovery path:
   - `~/.gemini/skills/` — Gemini CLI (canonical)
   - `~/.gemini/antigravity/skills/` — Google Antigravity (legacy)
   - `~/.codex/skills/` — Codex
   - `~/.hermes/skills/` — Hermes
   - `~/.openclaw/skills/` — OpenClaw (managed)
   - `~/.copilot/skills/` — GitHub Copilot CLI
   - `~/.trae/skills/` + `~/.trae-cn/skills/` — Trae / Trae CN
   - `~/.kiro/skills/` — Kiro CLI
   - `~/.pi/agent/skills/` — Pi
   - `~/.agents/skills/` — OpenCode, Aider, Factory Droid, and other AGENTS.md-aware agents

After that, you're in some project, say `~/projects/my-cool-app`, working with Claude or Pi. Two commands:

```bash
# You're working on some project
cd ~/projects/my-cool-app
claude

# Write to the wiki: distill what you've learned
> /wiki-update

# Read from the wiki: pull context about anything you've captured before
> /wiki-query what do I know about rate limiting?
```

`/wiki-update` reads your project, figures out what's worth keeping, and distills it into your SiYuan notebook at `/<notebook>/projects/<project-name>`. Architecture decisions, patterns, key concepts, trade-offs you evaluated. It doesn't copy code or dump file listings — it distills the stuff you'd forget in 3 months. Next time you run it from the same project, it checks `last_commit_synced` in the manifest and only processes the delta via `git log`.

`/wiki-query` goes the other direction. The agent runs `search query_sql` against the index for a cheap pass, then `fs read` for full body when needed, and gives you a synthesized answer with `[[wikilink]]` citations.

Both skills follow the same Karpathy pattern. If a concept page already exists, it merges via `fs write --overwrite`. Everything gets cross-linked with `[[wikilinks]]`, tracked in the manifest document, and logged to `/<notebook>/log` via `block append`.

## Contributing

This is a fork. The skills work but there's a lot of room to improve them — better cross-referencing, smarter deduplication, deeper use of SiYuan attribute views, new ingest sources. PRs are welcome.

### Adding a new skill

1. Create a folder in `.skills/your-skill-name/`.
2. Add a `SKILL.md` with YAML frontmatter (`name`, `description`) and markdown instructions. **Every read/write must go through a `siyuan-sisyphus` primitive** — see `AGENTS.md` for the primitive table and the three hard rules.
3. Run `bash setup.sh` to symlink into all agent directories.
4. Test with your agent by saying something that matches the description.

See `.skills/skill-creator/SKILL.md` for the full guide on writing effective skills.
