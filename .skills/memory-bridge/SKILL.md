---
name: memory-bridge
description: >
  Browse and compare wiki knowledge by which AI tool originally produced it. Use this skill when the user
  says "/memory-bridge", "browse codex memory", "what did codex know about X", "show me claude knowledge",
  "cross-tool memory", "what does hermes know that claude doesn't", "show me knowledge from <tool>",
  "compare my AI tool memories", or wants to explore knowledge gaps between tools. Works from any project.
  Diff mode ("what's different", "unique to codex", "gaps between tools") is the killer feature — it surfaces
  blind spots between tools that the user may not know exist.
---

# Memory Bridge — Cross-Tool Knowledge Browser

> **Link format (per `llm-wiki/SKILL.md` §15 + §13 calibration note 7):** all internal links between wiki pages — body text, `## Related` lists, `relationships:` mirrors, `redirects_to`, dashboards, anything — are emitted as SiYuan native block references `((<doc-id> "display text"))`. SiYuan does **not** parse `[[wikilink]]` markdown; only block references populate the `refs` table, the backlink index, and the global graph view. Resolve doc ids once via `SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000`. The legacy `[[...]]` notation that appears in some examples below is shorthand for the same target — when you actually emit text, write `((id "text"))`.

You are helping the user browse and compare their SiYuan-backed wiki knowledge filtered by which AI tool originally produced it. The wiki tracks source provenance in `/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest` and page `sources:` frontmatter — this skill surfaces that metadata as a navigable view.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md` (walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup). This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`), `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths), and any tool-specific source paths.
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. This is a read-class skill — any of `r` / `rw` / `rwd` is acceptable.
3. Read the manifest: `siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest"`. Strip the ` ```json … ``` ` fence and parse. If the document does not exist, prompt the user to run `wiki-setup` first.
4. Read `/<SIYUAN_NOTEBOOK_NAME>/index` (`fs read`) for the page inventory and `/<SIYUAN_NOTEBOOK_NAME>/hot` for recent-activity context.


## Commands

Parse the user's invocation to determine mode:

| Invocation | Mode |
|---|---|
| `/memory-bridge <tool>` | **Browse** — list all wiki pages sourced from `<tool>` |
| `/memory-bridge <tool> "<topic>"` | **Search** — pages from `<tool>` that mention `<topic>` |
| `/memory-bridge diff` | **Diff** — pages unique to each tool; overlap; blind spots |
| `/memory-bridge diff <tool-a> <tool-b>` | **Diff** — compare two specific tools |
| `/memory-bridge map` | **Map** — full origin matrix: every page × every tool that touched it |

Recognized tool names: `claude`, `codex`, `hermes`, `openclaw`, `copilot`, `pi`, `manual` (hand-written), `ingest` (wiki-ingest documents).

## Step 1: Build the Source Map

Read `/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest`. For each source entry, extract:
- `source_type` — maps to tool name:
  - `claude_conversation`, `claude_memory`, `claude_audit_log`, `claude_desktop_session` → `claude`
  - `codex_rollout`, `codex_index`, `codex_history` → `codex`
  - `hermes_memory`, `hermes_session` → `hermes`
  - `openclaw_memory`, `openclaw_daily_note`, `openclaw_session`, `openclaw_dreams` → `openclaw`
  - `copilot_session`, `copilot_checkpoint`, `copilot_transcript`, `copilot_memory_artifact` → `copilot`
  - `pi_session` → `pi`
  - `document` → `ingest`
  - anything else → `manual`
- `pages_created` and `pages_updated` — the wiki pages that came out of this source

Build a map:

```
tool_pages = {
  "claude": set(pages created/updated by claude sources),
  "codex":  set(pages created/updated by codex sources),
  ...
}
```

A page can appear in multiple tools' sets if multiple tools contributed to it.

## Step 2: Execute the Mode

### Browse Mode

Filter `tool_pages[<tool>]` and present as a grouped list:

```
## Knowledge from <tool> (<N> pages)

### By category
- concepts/ — N pages
- entities/ — N pages
- skills/   — N pages
...

### Pages
| Page | Category | Tags | Last updated |
|------|----------|------|--------------|
| [[page-name]] | concept | tag1, tag2 | 2026-04-10 |
...
```

Frontmatter for the listed pages comes from a single query rather than per-page reads — the `ial` column on each document already carries `custom-title`, `custom-category`, `custom-tags`, `custom-updated`:

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, ial FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
    AND id IN ('<id1>','<id2>',…)
  LIMIT 200
"
```

Parse `custom-*` keys out of `ial`. Do not read full page bodies unless the user asks.

### Search Mode

Within the filtered page set, run a server-side fulltext pass scoped to the notebook:

```
siyuan-sisyphus search fulltext --query "<topic>" --json
```

Filter hits down to ids that appear in `tool_pages[<tool>]`. For each surviving hit, the response already contains the matching block excerpt — no separate body read is needed. Present results as a ranked list with the matching excerpt.

### Diff Mode

Compute:
- `only_in_a` = `tool_pages[a]` − `tool_pages[b]`
- `only_in_b` = `tool_pages[b]` − `tool_pages[a]`
- `shared` = `tool_pages[a]` ∩ `tool_pages[b]`

If no specific tools are given, compare all tools pairwise (limit to pairs with >0 overlap or unique pages to keep output concise).

Present:

```
## Memory Bridge Diff — <tool-a> vs <tool-b>

### Only in <tool-a> (<N> pages)
These concepts exist in your wiki from <tool-a> sessions but <tool-b> has never touched them.
<list with one-line descriptions from the /index document>

### Only in <tool-b> (<N> pages)
<list>

### Shared (<N> pages)
Both tools have contributed to these pages.
<list — only show if ≤15; otherwise just the count>

### Notable gaps
<highlight the most interesting asymmetries — e.g. "codex has 12 pages on build tooling that claude has never seen">
```

### Map Mode

Build a matrix showing every page and which tools have touched it. Cap at 50 rows; sort by number of contributing tools descending (most cross-tool pages first — these are the richest nodes).

```
| Page | claude | codex | hermes | copilot | pi |
|------|--------|-------|--------|---------|----|
| [[react-patterns]] | ✓ | ✓ | — | ✓ | — |
| [[rust-ownership]] | — | ✓ | — | — | ✓ |
```

## Step 3: Spawn impl-validator (if available)

After generating output, if the `impl-validator` skill is available in the current environment, spawn it as a subagent:

```
impl-validator check:
  goal: "Browse/diff wiki knowledge by source tool and surface cross-tool blind spots"
  artifacts: [the output you just generated]
  checks:
    - Did you correctly parse source_type from /<SIYUAN_NOTEBOOK_NAME>/_meta/manifest?
    - Are page counts plausible (not 0 unless vault is empty)?
    - Is the diff symmetric (a−b and b−a are disjoint)?
    - Did you avoid reading full page bodies when not needed?
```

Apply any issues it surfaces before presenting output to the user.

## Step 4: Log

Append one line to the cached `/log` doc id (look it up once via `document lookup --notebook "<SIYUAN_NOTEBOOK_ID>" --hpath "/log"` and cache the id back to `manifest._meta.cached_doc_ids` if the manifest doesn't already carry it):

```
siyuan-sisyphus block append \
  --parent-id <log-doc-id> \
  --data-type markdown \
  --data "- [<ISO-8601>] MEMORY-BRIDGE mode=<browse|search|diff|map> tool=<tool> pages_shown=N"
```

(memory-bridge is read-class — this log entry is optional. Skip it if you don't want to leave traces.)

## Output Conventions

- Always show page counts so the user can calibrate how much knowledge is in each tool's silo.
- Use `[[wikilinks]]` for page references (or standard Markdown links if `SIYUAN_LINK_FORMAT=markdown` is set).
- In diff mode, call out the most *surprising* asymmetry explicitly — that's the insight the user came for.
- If `/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest` is empty or missing, say so clearly and suggest running `/wiki-history-ingest` first.
