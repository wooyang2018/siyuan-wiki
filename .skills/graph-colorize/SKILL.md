---
name: graph-colorize
description: >
  Color-code SiYuan documents in the wiki by category, tag, or visibility — so the SiYuan
  graph view, doc tree, and reference panels visually distinguish them. Use this skill when
  the user says "color my graph", "colorize the wiki", "color the graph by tag", "color by
  category", "highlight visibility in graph", "make the graph colorful", "distinguish tags
  in graph", or wants visual cues attached to wiki documents. Writes `custom-color` and
  optionally `custom-icon` document attributes through `siyuan-sisyphus block set-attrs`;
  SiYuan's graph view, file tree, and link panels read those attributes to tint nodes.
---

# Graph Colorize — Tint SiYuan Documents by Tag, Category, or Visibility

You are batch-writing `custom-color` (and optionally `custom-icon`) attributes onto wiki documents so SiYuan's UI surfaces — graph view, file tree, backlink panel, breadcrumb — visually distinguish them.

**SiYuan vs. Obsidian model:** Obsidian centralizes color rules in `<vault>/.obsidian/graph.json` (a single `colorGroups` array of `{query, color}` matched at render time). SiYuan does it the other way around: each document carries its own `custom-color` (and `custom-icon`) attribute and the graph engine reads those at render time. There is no central color-rules file to edit; instead, this skill computes a color per document and writes it via `block set-attrs`. The trade-off is extra writes (one per document) but full flexibility — SiYuan's graph rules can mix multiple sources cleanly. This skill is, by definition, write-class.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md` (walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup). This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`) and `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths).
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. This is a write-class skill — halt unless permission is `rwd`.
3. **Restate impact before running.** A typical run touches every document under the wiki notebook. On a 500-doc notebook that's 500 `block set-attrs` calls. Tell the user the rough count (estimate from `query_sql ... LIMIT 1` count if they ask) and confirm before proceeding.

## Step 1: Pick a Mode

Infer the mode from the user's phrasing. If ambiguous, default to **by-tag**.

| User intent | Mode |
|---|---|
| "color by tag", "color my graph", "make it colorful" (default) | `by-tag` |
| "color by folder", "color by category", "color by directory" | `by-category` |
| "highlight visibility", "show internal/pii in graph", "visibility colors" | `by-visibility` |
| User provides explicit mapping (`tag:#foo = red`, or JSON blob) | `custom` |
| "combine tag and visibility" / "both" | `combined` (visibility overrides tag where both apply) |
| "clear colors", "remove all colors", "reset" | `clear` |

## Step 2: Build the Document Registry

Pull every live document and its tags / category in one query:

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, ial FROM blocks
  WHERE type='d'
    AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath NOT LIKE '/_%'
    AND hpath NOT LIKE '%/index'
    AND hpath NOT LIKE '%/log'
    AND hpath NOT LIKE '%/hot'
  LIMIT 5000
"
```

Parse each row's `ial` for `custom-tags` (split on `,`), `custom-category` (or derive from leading `hpath` segment), `custom-redirects-to` (skip if non-empty — those are merged stubs and shouldn't get colored). Build:

```
docs = [
  {id, hpath, tags: [...], category, color_existing, icon_existing},
  ...
]
```

## Step 3: Pick Colors

### Palette (10 distinct, colorblind-friendly hex strings)

SiYuan's `custom-color` accepts CSS hex strings (no rgb-int packing needed). Use this fixed order so re-runs are deterministic:

| # | Hex | Role |
|---|---|---|
| 0 | `#4E79A7` | blue |
| 1 | `#F28E2B` | orange |
| 2 | `#E15759` | red |
| 3 | `#76B7B2` | teal |
| 4 | `#59A14F` | green |
| 5 | `#EDC948` | yellow |
| 6 | `#B07AA1` | purple |
| 7 | `#FF9DA7` | pink |
| 8 | `#9C755F` | brown |
| 9 | `#BAB0AC` | gray |

### Mode: `by-tag`

1. From the registry, count usage per tag across all docs (excluding `visibility/*` — those are reserved for `by-visibility` / `combined`).
2. Take the top 10 tags by count (fewer if there are <10 unique tags).
3. Assign palette colors in order: tag at rank `i` → palette index `i`.
4. For each document, find the **highest-ranked** tag it has and emit `(doc_id, palette[that_rank_index])`. Ties broken alphabetically. Documents with no top-10 tag get **no color** (left untinted, or the existing color preserved).

### Mode: `by-category`

Use the seven canonical top-level categories in this fixed order so colors are stable across notebooks:

| Category | Color index | Hex |
|---|---|---|
| `concepts` | 0 | `#4E79A7` blue |
| `entities` | 1 | `#F28E2B` orange |
| `skills` | 2 | `#E15759` red |
| `references` | 3 | `#76B7B2` teal |
| `synthesis` | 4 | `#59A14F` green |
| `projects` | 5 | `#EDC948` yellow |
| `journal` | 6 | `#B07AA1` purple |

For each document, derive `category` from the leading hpath segment and emit the corresponding color. Documents in other top-level categories get palette index 9 (gray).

Optionally also write `custom-icon` per category for extra visual signal:

| Category | Icon (Unicode emoji or SiYuan icon name) |
|---|---|
| `concepts` | `1f9e0` (brain) |
| `entities` | `1f3db` (organisation) |
| `skills` | `1f6e0` (hammer & wrench) |
| `references` | `1f4d6` (book) |
| `synthesis` | `1f9e9` (puzzle piece) |
| `projects` | `1f680` (rocket) |
| `journal` | `1f4d3` (notebook) |

(Skip `custom-icon` writes if the user only asked for colors.)

### Mode: `by-visibility`

Three rules, applied in priority order (first match wins):

1. `visibility/pii` → `#E15759` red
2. `visibility/internal` → `#F28E2B` orange
3. `visibility/public` → `#59A14F` green

Documents with no `visibility/` tag get **no color set** — leave existing `custom-color` (if any) untouched and skip those `set-attr` calls.

### Mode: `combined`

Apply `by-visibility` first; for each doc that did not match a visibility rule, fall back to `by-tag`.

### Mode: `custom`

If the user gave explicit mappings (`tag:#foo = red`, or a JSON blob), honor them literally. Match docs whose tags or category satisfy the rule. The user-supplied hex goes straight into `custom-color`.

### Mode: `clear`

Build a list of every doc whose `ial` already contains `custom-color` and write the empty string `""` to remove it. Confirm impact count before executing.

## Step 4: Apply Colors via `block set-attrs`

For each `(doc_id, hex_color)` pair (and `icon` if applicable):

```
siyuan-sisyphus block set-attrs \
  --id "<doc_id>" \
  --attrs '{"custom-color":"<hex>","custom-icon":"<icon-or-empty>"}'
```

**Idempotency**: skip writes where `custom-color` already equals the target hex (and icon matches if you're writing one). Use the `color_existing` you parsed from the registry.

**Batching**: write in batches of 50 with a brief progress line every 50:

```
[graph-colorize] applied 50/312 (concepts: 38, entities: 12)
```

**Error handling**: if a single `set-attr` call fails (e.g. doc was deleted between the query and the write), log it and continue — do not abort the batch.

## Step 5: Report and Log

Print a summary:

```
Graph colorize complete
  Mode:           by-tag
  Documents:      312 scanned, 287 colored, 25 unchanged (no matching tag)
  Top tags used:  research(54), tooling(31), pattern(28), …
  Skipped:        12 redirect stubs, 4 system docs (/index, /log, /hot, /_meta/manifest)
  Errors:         0

The colors will appear in SiYuan's graph view, file tree, and backlink panel after the
next refresh (the SiYuan UI may need 2-3 seconds to pick up attribute changes; press F5
in the graph panel if they don't appear immediately).
```

Append one timestamped line to the cached `/log` doc id (look it up via `document lookup --notebook "<SIYUAN_NOTEBOOK_ID>" --hpath "/log"` and cache):

```
siyuan-sisyphus block append \
  --parent-id <log-doc-id> \
  --data-type markdown \
  --data "- [<ISO-8601>] GRAPH_COLORIZE mode=<mode> docs_colored=N docs_skipped=M errors=K"
```

## Edge Cases

- **No tags in notebook** in `by-tag` mode → fall back to `by-category` and tell the user.
- **User wants to undo a recent run** → run `mode=clear` (which removes `custom-color` from every doc), or roll back per-doc by reading the previous color from a backup snapshot. Since SiYuan does not version `custom-*` attributes, **there is no automatic restore**: the only way to restore is to re-run an earlier mode. If the user cares about reversibility, advise running `mode=clear` first and confirming before applying a new scheme.
- **Notebook permission `rw` (no `d`)** — this skill does not delete documents, so `rw` is technically sufficient. But the standard write-class preflight requires `rwd`. To make the skill usable on `rw` notebooks, the user can pass `SIYUAN_PRECHECK=false` and accept the risk; otherwise `wiki-setup` should bump the notebook to `rwd`.
- **`custom-color` collides with an existing user-set color** — in `by-tag` / `by-category` / `by-visibility` modes, ask the user whether to overwrite per-document custom colors (default: yes) or preserve them (default if `--preserve-custom` flag is set).
- **Icon writes leave residue when switching modes** — if the user runs `by-category` (which writes `custom-icon`) then later switches to `by-tag` (which doesn't), the old icons remain. Either explicitly include `"custom-icon": ""` in the `by-tag` payload to clear, or leave them as-is so the user can mix-and-match. Default: leave as-is.

## Notes

- This is a metadata-only edit — no page bodies are touched.
- Re-running is safe: idempotent on doc-id + hex pairs that already match.
- The palette is intentionally identical to the upstream obsidian-wiki palette, so visualizations exported from either backend (filesystem-Obsidian or SiYuan) look consistent.
- SiYuan's graph view picks up `custom-color` automatically; no UI setting toggle needed. Some users may need to enable "show colors" in graph settings (top-right gear icon) — flag this in the report only if `custom-color` doesn't surface visually after the first run.
