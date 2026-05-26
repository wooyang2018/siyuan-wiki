---
name: wiki-dashboard
description: >
  Create dashboard documents inside the SiYuan-backed wiki — markdown pages whose tables and
  cards are rendered from `query_sql` results against the notebook block index. Use this skill
  when the user says "create a dashboard", "wiki dashboard", "show all X as a table",
  "structured view", "query my notebook", "build a content index", "show me all
  concepts/entities/projects", or wants a tabular auto-rebuildable view of their wiki content.
  Outputs a markdown document under `/_meta/<dashboard-name>` that holds rendered tables plus
  an embedded "rebuild query" the user (or a re-run of this skill) can replay any time. SiYuan
  also supports native Database Blocks (3.0+) for fully interactive views; this skill targets
  the markdown-rendered-from-SQL pattern because it round-trips through `siyuan-sisyphus` cleanly.
---

# Wiki Dashboard — SQL-rendered Markdown Views

> **Link format (per `llm-wiki/SKILL.md` §15 + §13 calibration note 7):** all internal links between wiki pages — body text, `## Related` lists, `relationships:` mirrors, `redirects_to`, dashboards, anything — are emitted as SiYuan native block references `((<doc-id> "display text"))`. SiYuan does **not** parse `[[wikilink]]` markdown; only block references populate the `refs` table, the backlink index, and the global graph view. Resolve doc ids once via `SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000`. The legacy `[[...]]` notation that appears in some examples below is shorthand for the same target — when you actually emit text, write `((id "text"))`.

This skill produces a dashboard document — a single markdown page under `/_meta/<dashboard-name>` whose body is **a snapshot of `query_sql` output rendered as a markdown table or card list**, plus the SQL itself in a fenced block so the user (or a re-run) can refresh it.

**SiYuan vs. Obsidian model.** Obsidian has Bases (`.base` YAML) and Dataview (community plugin) — both render dynamically at view time. SiYuan has native **Database Blocks** (3.0+) which give a similar dynamic view, but the `siyuan-sisyphus` CLI does not expose a clean way to scaffold or update them programmatically. The pragmatic SiYuan-side equivalent of "give me a table of all concept pages by tag" is therefore: run a `query_sql`, render the rows as a markdown table inside a normal document, and re-run periodically (cheap — re-running this skill replaces the body; doc id and any backlinks survive). For users who want *interactive* views (filter/sort/group in the SiYuan editor), this skill prints instructions for converting the rendered table into a Database Block by hand — that's a one-time UI step.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md` (walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup). This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`) and `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths).
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. This is a write-class skill — halt unless permission is `rwd`.
3. Read `/<SIYUAN_NOTEBOOK_NAME>/index` to understand what categories and pages exist.
4. Ask the user what they want to view if not specified — folder, tag, category, date range?

## Step 1: Pick a Recipe

Match the user's intent to one of the canonical recipes below. If the request is genuinely novel, write a custom SQL after Step 1 and re-use the rendering logic in Step 2.

| Recipe | What it shows | Default slug |
|---|---|---|
| `content-index` | All live pages grouped by category, sorted by updated | `_meta/content-index` |
| `concepts-by-tag` | Concept pages grouped by first tag, with summary | `_meta/concepts-by-tag` |
| `entities-tracker` | Entity pages as a card-style list with title, tags, summary | `_meta/entities-tracker` |
| `recent-ingests` | Pages sorted by `custom-created` date desc | `_meta/recent-ingests` |
| `stale-pages` | Pages whose `custom-updated` is older than 30 days | `_meta/stale-pages` |
| `projects-overview` | Project pages with last-sync date | `_meta/projects-overview` |
| `research-tracker` | Synthesis pages tagged `research` | `_meta/research-tracker` |
| `tag-cardinality` | Every tag with the count of pages using it | `_meta/tag-cardinality` |
| `backlink-leaderboard` | Top 50 most-referenced pages, by incoming backlink count | `_meta/backlink-leaderboard` |
| `lifecycle-status` | Pages grouped by `custom-lifecycle` (draft / supporting / canonical / archived) | `_meta/lifecycle-status` |

## Step 2: Run the Query

Each recipe corresponds to one `query_sql` call. Always include `box='<SIYUAN_NOTEBOOK_ID>'` and a `LIMIT`.

### `content-index`

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, name, ial FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath NOT LIKE '/_%'
    AND hpath NOT LIKE '%/index'
    AND hpath NOT LIKE '%/log'
    AND hpath NOT LIKE '%/hot'
  ORDER BY hpath
  LIMIT 1000
"
```

Group rows by leading hpath segment (`hpath.split('/')[1]`); render as a section per category.

### `concepts-by-tag`

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, ial FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath LIKE '/concepts/%'
  LIMIT 1000
"
```

Parse `custom-tags` from each row's `ial`, take the first tag, group by it.

### `entities-tracker`

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, ial FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath LIKE '/entities/%'
  ORDER BY hpath
  LIMIT 500
"
```

Render as a card list (one heading per entity).

### `recent-ingests`

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, ial FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath NOT LIKE '/_%'
    AND ial LIKE '%custom-created=%'
  ORDER BY ial DESC
  LIMIT 50
"
```

(`ial` ordering is a string sort but `custom-created` ISO-8601 timestamps sort correctly lexicographically.)

### `stale-pages`

Read all rows with `custom-updated`, post-filter where `(now - custom-updated).days > 30`:

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, ial FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath NOT LIKE '/_%'
    AND ial LIKE '%custom-updated=%'
  LIMIT 1000
"
```

Then in your post-processing: parse `custom-updated`, drop rows newer than 30 days, sort ascending by date.

### `backlink-leaderboard`

For the top-N pages, you need both the registry and per-page backlink counts. Pull the registry first, then call `get_backlinks` for each. Cap the per-page calls at 200 (skill warns the user if the registry exceeds this).

```
# 1. registry
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath NOT LIKE '/_%'
  LIMIT 200
"

# 2. for each id, count backlinks
for id in <ids>; do
  siyuan-sisyphus search get_backlinks --id "$id" --mode both --json | jq '.linkRefsCount'
done
```

Sort descending by count, take top 50.

### Custom

If the user asks for something not in the recipe table, write the SQL by hand. Always include `box='<SIYUAN_NOTEBOOK_ID>'` and a `LIMIT`.

## Step 3: Render to Markdown

The body of the dashboard document follows a fixed shape so re-runs are deterministic and the user can recognise it as a dashboard.

```markdown
---
title: "<Dashboard Title>"
category: _meta
tags: [dashboard, <recipe>]
custom-rebuild-query: |
  SELECT id, hpath, ial FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' AND hpath LIKE '/concepts/%'
  LIMIT 1000
custom-rebuild-recipe: <recipe-name>
custom-rebuild-at: <ISO-8601>
custom-row-count: <N>
summary: "Snapshot of <recipe>; rerun /wiki-dashboard <recipe> to refresh."
lifecycle: supporting
---

# <Dashboard Title>

Snapshot taken at <ISO-8601> against `<SIYUAN_NOTEBOOK_ID>`. Re-run `/wiki-dashboard <recipe>` to refresh — this skill replaces the body in place; the document id and any backlinks pointing to this page survive.

## <Group label> (<count>)

| Page | Tags | Summary | Updated |
|---|---|---|---|
| [[<page-slug>]] | tag-a, tag-b | <summary excerpt> | <YYYY-MM-DD> |
| [[<page-slug>]] | tag-c       | <summary excerpt> | <YYYY-MM-DD> |
…

## <Group label> (<count>)

…

## Rebuild Query

```
<the same SQL as in custom-rebuild-query, repeated here so the user can copy-paste from the body>
```

## How to convert this to a SiYuan Database Block

If you want filtering / sorting / grouping inside the SiYuan editor:
1. Open this document in SiYuan.
2. Position the cursor where the table is, type `/数据库` (or `/Database`).
3. Pick "From this document's children" or "From the notebook".
4. Configure columns to mirror the markdown table above.
5. Database Blocks update on-the-fly; you can then delete the static table if you don't need a snapshot fallback.
```

The frontmatter `custom-rebuild-query` is the contract that lets re-runs find this dashboard. When this skill is invoked again with the same recipe, it can locate the existing dashboard via:

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath LIKE '/_meta/%'
    AND ial LIKE '%custom-rebuild-recipe=<recipe-name>%'
  LIMIT 1
"
```

— and use `fs write --overwrite` to refresh the body.

## Step 4: Write the Dashboard Document

Use the canonical two-call pattern (see `llm-wiki/SKILL.md` §4–§5):

```
# 1. Whole-page write
siyuan-sisyphus fs write \
  --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/<dashboard-slug>" \
  --markdown "<the rendered body above, including frontmatter>" \
  --overwrite

# 2. Mirror frontmatter into custom-* attributes so future re-runs can locate it via SQL
DOC_ID=$(siyuan-sisyphus document lookup \
  --notebook "<SIYUAN_NOTEBOOK_ID>" \
  --hpath "/_meta/<dashboard-slug>" \
  --json | jq -r '.idPath.path' | awk -F/ '{print $NF}' | sed -E 's|\.sy$||')
siyuan-sisyphus block set-attrs \
  --id "$DOC_ID" \
  --attrs '{"custom-title":"<Dashboard Title>","custom-category":"_meta","custom-tags":"dashboard,<recipe>","custom-rebuild-recipe":"<recipe>","custom-rebuild-at":"<ISO-8601>","custom-row-count":"<N>","custom-lifecycle":"supporting"}'
```

The `_meta/` parent doc is created automatically by `fs write` if it doesn't already exist.

## Step 5: Update Tracking

Append one line to the cached `/log` doc id:

```
siyuan-sisyphus block append \
  --parent-id <log-doc-id> \
  --data-type markdown \
  --data "- [<ISO-8601>] WIKI_DASHBOARD recipe=<recipe> slug=<dashboard-slug> rows=<N>"
```

Do not touch `/index` or `/_meta/manifest`. Dashboards are derived snapshots — they don't deserve a manifest entry, and they shouldn't pollute the page inventory.

## Quality Checklist

- [ ] SQL includes `box='<SIYUAN_NOTEBOOK_ID>'` (mandatory per llm-wiki §13)
- [ ] SQL includes `LIMIT` (≤ 1000 for full-notebook scans, ≤ 200 for per-row follow-up calls)
- [ ] Snapshot timestamp recorded both in frontmatter `custom-rebuild-at` and in the body intro
- [ ] `custom-rebuild-query` and `custom-rebuild-recipe` set so re-runs can locate this dashboard
- [ ] Wikilinks in the rendered table point at real doc hpaths (`[[<slug>]]` resolves via SiYuan's link resolver)
- [ ] `/log` updated with one timestamped line
- [ ] User told how to convert to a SiYuan Database Block if they want interactive filtering

## Edge Cases

- **Recipe touches a category that doesn't exist yet** — render an empty table with a note "no pages match this filter at <ISO-8601>". Don't silently skip the dashboard.
- **`backlink-leaderboard` on a >200 page registry** — warn the user that the per-page `get_backlinks` calls may take several seconds. Offer to lower the limit or run in the background.
- **User wants to embed the dashboard inside another page** — SiYuan supports document embed via `((<doc-id> "<text>"))` (block ref) or `{{select id from blocks where ...}}` (embed query). Mention this in the report; this skill itself only writes the standalone dashboard.
- **Re-run finds two dashboards with the same `custom-rebuild-recipe`** — surface the conflict and ask the user which to refresh; do not silently overwrite both.
