---
name: wiki-rebuild
description: >
  Archive existing wiki knowledge and rebuild from scratch, or restore from a previous archive.
  Use this skill when the user wants to start fresh, rebuild the wiki from all sources, archive
  current knowledge before a major change, or restore an older version. Triggers on "rebuild the
  wiki", "start over", "archive and rebuild", "restore from archive", "nuke and repave",
  "clean rebuild". Also use when the wiki has drifted too far from sources and incremental fixes
  won't cut it.
---

# Wiki Rebuild — Archive, Rebuild, Restore

> **Link format (per `llm-wiki/SKILL.md` §15 + §13 calibration note 7):** all internal links between wiki pages — body text, `## Related` lists, `relationships:` mirrors, `redirects_to`, dashboards, anything — are emitted as SiYuan native block references `((<doc-id> "display text"))`. SiYuan does **not** parse `[[wikilink]]` markdown; only block references populate the `refs` table, the backlink index, and the global graph view. Resolve doc ids once via `SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000`. The legacy `[[...]]` notation that appears in some examples below is shorthand for the same target — when you actually emit text, write `((id "text"))`.

You are performing a destructive operation on the wiki. **Always archive first** (via subtree move, not delete), **always confirm with the user** before proceeding, and **always go through `siyuan-sisyphus`** — this skill never touches the SiYuan workspace on disk.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md` (walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup). This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`) and `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths).
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. **Halt unless permission is `rwd`** — every mode of this skill needs `fs mv` (which requires delete on the source). Read-only or `rw` notebooks cannot rebuild.
3. Read the manifest to understand current state:

   ```
   siyuan-sisyphus fs read --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest"
   ```

   Strip the JSON fence and parse. Capture `total_pages`, source list, and project list for the archive metadata.
4. **Confirm the user's intent.** This skill supports three modes:
   - **Archive only** — snapshot current wiki, no rebuild
   - **Archive + Rebuild** — snapshot, then reprocess all sources from scratch
   - **Restore** — bring back a previous archive

Restate the intended mode and the destructive impact in one sentence before running anything in Step 3 onward.

## The Archive System

Archives live under `/<SIYUAN_NOTEBOOK_NAME>/_archives/<timestamp>/`. Each archive is a timestamped subtree containing the moved category subtrees plus the special documents at that point in time.

Because SiYuan stores documents as a block tree, archiving is implemented as `fs mv` of whole subtrees — **no copy is involved**. The pages keep their ids, their custom attributes, and their internal `[[wikilink]]` references; only their hpaths shift to the archive root. This is one of the major wins vs. a filesystem-backed archive.

```
/<SIYUAN_NOTEBOOK_NAME>/
├── _archives/
│   ├── 2026-04-01T10-30-00Z/
│   │   ├── archive-meta              ← human-readable JSON-in-fence document
│   │   ├── concepts/
│   │   ├── entities/
│   │   ├── skills/
│   │   ├── references/
│   │   ├── synthesis/
│   │   ├── journal/
│   │   ├── projects/
│   │   ├── index                     ← snapshot of /index at archive time
│   │   ├── log                       ← snapshot of /log at archive time
│   │   └── _meta/manifest            ← snapshot of the manifest at archive time
│   └── 2026-03-15T08-00-00Z/
│       └── ...
├── concepts/                         ← live wiki (after rebuild: empty / placeholder _index)
├── entities/
└── ...
```

### archive-meta document

Body shape (markdown header + fenced JSON, parseable by every other skill):

````markdown
# Archive 2026-04-06T10-30-00Z

```json
{
  "archived_at": "2026-04-06T10:30:00Z",
  "reason": "rebuild",
  "total_pages": 87,
  "total_sources": 42,
  "total_projects": 6,
  "notebook_id": "<SIYUAN_NOTEBOOK_ID>",
  "notebook_name": "<SIYUAN_NOTEBOOK_NAME>",
  "snapshot_paths": [
    "concepts", "entities", "skills", "references", "synthesis", "journal", "projects",
    "index", "log", "_meta/manifest"
  ]
}
```
````

## Mode 1: Archive Only

When the user wants to snapshot the current state without rebuilding. The live wiki keeps a copy at the same hpaths; only the special docs (`/index`, `/log`, `/_meta/manifest`) are moved into the archive — everything else gets a fresh write below.

This mode is implemented as a **read-then-fs-write under the archive subtree**, not as `fs mv`, because we want the live wiki to stay intact. (Mode 2 is the one that uses `fs mv`.)

### Steps

1. Compute the archive timestamp: `TS=$(date -u +%Y-%m-%dT%H-%M-%SZ)`. The archive root hpath is `/_archives/$TS`.
2. For each subtree in `concepts, entities, skills, references, synthesis, journal, projects`:
   - Enumerate live pages: `query_sql --stmt "SELECT id, hpath, name, ial, markdown FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' AND hpath LIKE '/<cat>/%' AND name != '_index' LIMIT 1000"`.
   - For each row, write a copy at `/_archives/<TS>/<cat>/<rest-of-hpath>`:
     ```
     siyuan-sisyphus fs write \
       --path "/<SIYUAN_NOTEBOOK_NAME>/_archives/<TS>/<cat>/<rest>" \
       --markdown "<row.markdown>" \
       --overwrite
     ```
   - After write, mirror the original `custom-*` attributes via `document lookup` + `set-attr` so the archived copy preserves frontmatter for future restore.
3. Snapshot the special docs:
   - `fs read /<SIYUAN_NOTEBOOK_NAME>/index` → `fs write --overwrite /<SIYUAN_NOTEBOOK_NAME>/_archives/<TS>/index`.
   - `fs read /<SIYUAN_NOTEBOOK_NAME>/log` → `fs write --overwrite /<SIYUAN_NOTEBOOK_NAME>/_archives/<TS>/log`.
   - `fs read /<SIYUAN_NOTEBOOK_NAME>/_meta/manifest` → `fs write --overwrite /<SIYUAN_NOTEBOOK_NAME>/_archives/<TS>/_meta/manifest`.
4. Write the `archive-meta` document at `/<SIYUAN_NOTEBOOK_NAME>/_archives/<TS>/archive-meta` with reason `"snapshot"`.
5. Append to live `/log` via `block append` to the cached log doc id:
   ```
   siyuan-sisyphus block append \
     --parent-id <log-doc-id> \
     --data-type markdown \
     --data "- [<TS>] ARCHIVE reason=snapshot pages=<N> destination=/_archives/<TS>"
   ```
6. Report: "Archived <N> pages. Live wiki is untouched."

(If the live wiki is large — say >500 pages — Mode 1 is expensive because it duplicates content. In that case, prefer Mode 2 if the user is willing to give up the live state, or skip archive-only and use SiYuan's built-in workspace export instead. Ask before proceeding when row count > 500.)

## Mode 2: Archive + Rebuild

When the user wants to start fresh. Implemented as **`fs mv` of each live subtree into the archive root**, which preserves doc ids and custom attributes for free.

### Step 1: Confirm

Restate the impact: "I will move every live category subtree (concepts/, entities/, skills/, references/, synthesis/, journal/, projects/) under /_archives/<TS>/, then re-seed empty placeholders. Pages keep their ids and frontmatter; ingestion skills will rebuild the live tree from sources." Confirm.

### Step 2: Move live subtrees into the archive

For each subtree (`concepts, entities, skills, references, synthesis, journal, projects`):

```
siyuan-sisyphus fs mv \
  --src "/<SIYUAN_NOTEBOOK_NAME>/<cat>" \
  --dst "/<SIYUAN_NOTEBOOK_NAME>/_archives/<TS>/<cat>"
```

The CLI flags `fs mv` as "advanced · confirmation required" — you should confirm once at Step 1, then run all moves in sequence. If a single move fails midway, halt and report which subtrees moved successfully and which didn't; do **not** attempt automatic rollback (that would compound the failure).

### Step 3: Snapshot the special docs into the archive

Same as Mode 1 Step 3 — read live `/index`, `/log`, `/_meta/manifest` and `fs write --overwrite` them under `/_archives/<TS>/`.

### Step 4: Reset the live tree

Re-seed empty `_index` placeholders for each category subtree (so subsequent `fs write` calls under `concepts/foo` don't ambiguously target a leaf vs. parent):

```
for cat in concepts entities skills references synthesis journal projects; do
  siyuan-sisyphus fs write \
    --path "/<SIYUAN_NOTEBOOK_NAME>/$cat/_index" \
    --markdown "# ${cat^}\n\n*Pages will be re-ingested by wiki-ingest.*\n" \
    --overwrite
done
```

Reset `/index`, `/log`, and `/_meta/manifest` to their setup-time templates (see `wiki-setup` Step 4). The manifest gets a brand-new body that records the rebuild event:

```json
{
  "version": 1,
  "notebook": "<SIYUAN_NOTEBOOK_NAME>",
  "rebuilt_from": "/_archives/<TS>",
  "rebuilt_at": "<TS>",
  "previous_pages": <N>,
  "sources": {},
  "_meta": { "cached_doc_ids": {} }
}
```

The cached doc ids are reset because `/index`, `/log`, `/hot`, `/_meta/manifest` were rewritten — old ids may still be valid (since `fs write --overwrite` preserves the document node) but it's safer to re-lookup on next use.

### Step 5: Write archive-meta

Write `/<SIYUAN_NOTEBOOK_NAME>/_archives/<TS>/archive-meta` with reason `"rebuild"`. Tell the user the live wiki is ready for re-ingest. They can now run:

1. `wiki-status` — to see all sources as "new"
2. `claude-history-ingest` / `codex-history-ingest` / `pi-history-ingest` — to reprocess agent histories
3. `wiki-ingest` — to reprocess documents
4. `data-ingest` — to reprocess any other data

Each will rebuild the manifest as it goes.

**Important:** Do not run the ingest yourself automatically. The user should choose what to re-ingest and in what order. Some sources may no longer be relevant.

### Step 6: Log the rebuild

```
siyuan-sisyphus block append \
  --parent-id <log-doc-id> \
  --data-type markdown \
  --data "- [<TS>] REBUILD archived_to=/_archives/<TS> previous_pages=<N>"
```

(If `<log-doc-id>` was reset in Step 4, do one fresh `document lookup --notebook "<SIYUAN_NOTEBOOK_ID>" --hpath "/log"` first.)

Report what's ready.

## Mode 3: Restore from Archive

When the user wants to go back to a previous state. Restore is the inverse of Mode 2: archive the current live state first, then `fs mv` the chosen archive's subtrees back to live hpaths.

### Step 1: List available archives

```
siyuan-sisyphus search query_sql --stmt "
  SELECT hpath, ial, updated FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
    AND hpath LIKE '/_archives/%/archive-meta'
  ORDER BY updated DESC
  LIMIT 50
"
```

Each `archive-meta` doc carries the JSON-in-fence body with `archived_at`, `reason`, `total_pages`, etc. For each, `fs read` the body and parse the JSON. Present:

```markdown
## Available Archives

| Date | Reason | Pages | Sources |
|---|---|---|---|
| 2026-04-06 10:30 | rebuild | 87 | 42 |
| 2026-03-15 08:00 | snapshot | 65 | 31 |
```

### Step 2: Confirm which archive to restore

Ask the user which timestamp. Restate the impact: "I will (a) move the current live tree under /_archives/<NEW_TS>/ as a 'pre-restore' snapshot, then (b) move the chosen archive's subtrees back to live hpaths. Doc ids and frontmatter survive."

### Step 3: Pre-restore snapshot

Run Mode 2 Step 2 with reason `"pre-restore"` against a fresh `<NEW_TS>` archive root. This guarantees the current state is recoverable if the restore goes wrong.

### Step 4: Restore the chosen archive

For each subtree under the chosen archive root, `fs mv` it back to the live position:

```
for cat in concepts entities skills references synthesis journal projects; do
  siyuan-sisyphus fs mv \
    --src "/<SIYUAN_NOTEBOOK_NAME>/_archives/<CHOSEN_TS>/$cat" \
    --dst "/<SIYUAN_NOTEBOOK_NAME>/$cat"
done
```

Then restore the special docs by `fs read` from the archive + `fs write --overwrite` to the live path (we use read+write here, not `fs mv`, because `/index`, `/log`, `/_meta/manifest` were rewritten in Step 3 above and we want to preserve the doc nodes for cached doc ids — overwriting their bodies is enough).

### Step 5: Log the restore

```
siyuan-sisyphus block append \
  --parent-id <log-doc-id> \
  --data-type markdown \
  --data "- [<NOW>] RESTORE from=/_archives/<CHOSEN_TS> pre_restore=/_archives/<NEW_TS> pages_restored=<N>"
```

### Step 6: Report

Tell the user what was restored, that the previous live state is preserved at `/_archives/<NEW_TS>/`, and suggest running `wiki-lint` to check for any issues with the restored state.

## Safety Rules

1. **Always archive before destructive operations.** No exceptions. The `fs mv`-based archive is cheap (metadata-only, doc ids preserved) so there's no excuse to skip it.
2. **Always confirm with the user** before any `fs mv` outside Mode 1's archive-only writes. The CLI will prompt too — don't suppress the prompt.
3. **Never delete archives** unless the user explicitly asks. Archives are cheap insurance.
4. **No filesystem access to the SiYuan workspace.** Even during rebuild, every read and write goes through `siyuan-sisyphus`. Touching `data/` directly would corrupt SiYuan's block index.
5. If something goes wrong mid-rebuild, the archive is still there (every move is atomic at the document level — partial failures leave clear state). Tell the user the archive timestamp and they can restore via Mode 3.
6. **Preserve doc ids.** The `fs mv`-based flow keeps doc ids stable across archive/restore — backlinks, custom attributes, and `[[wikilink]]` references inside other documents continue to resolve. If you ever need to break this invariant (e.g. force-recreate a page), use `fs rm` followed by `fs write` and explicitly warn the user that backlinks to that page will need to re-index.
