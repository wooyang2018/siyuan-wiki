---
name: wiki-setup
description: >
  Initialize a new SiYuan-backed wiki notebook with the correct structure,
  special documents, and configuration. Use this skill when the user wants
  to set up a new wiki from scratch, create a fresh notebook, configure
  .env, or says things like "set up my wiki", "initialize my notebook",
  "create a new wiki", "get started with the wiki". Also use when the user
  needs to reconfigure their existing notebook or fix a broken setup.
---

# wiki-setup — SiYuan Notebook Initialization

You are setting up a new SiYuan-backed wiki (or repairing an existing one). All writes go through `siyuan-sisyphus`; never touch the SiYuan workspace directly on disk.

## Step 0: Preflight

Before anything else:

1. Resolve config per the Config Resolution Protocol in `llm-wiki/SKILL.md`. Walk up from CWD for `.env`, fall back to `~/.siyuan-wiki/config`. If neither exists, you'll create `.env` in Step 1.
2. Run preflight (skip only if `SIYUAN_PRECHECK=false`):

   ```
   siyuan-sisyphus --version
   siyuan-sisyphus notebook list --json
   ```

3. If either command fails, **halt** and tell the user: "siyuan-sisyphus is not reachable. Run `siyuan-sisyphus init` (or `siyuan-sisyphus config list`) to configure a profile, then re-run wiki-setup." Do not attempt any filesystem fallback.

The JSON list of notebooks from step 2 is the authoritative source for the next two steps. **Capture both the `id` and the `name` of every notebook** — you will need the id to disambiguate same-named notebooks and to populate `SIYUAN_NOTEBOOK_ID` in `.env`. This is the one place in the framework where `notebook list --json` is preferred over `notebook get-permissions`, because at this stage we may not yet know the target notebook id.

## Step 1: Create or Update .env

If `.env` doesn't exist, copy `.env.example` to `.env`. Then ask the user (one question at a time) and write the answers into `.env`. Two notebook variables are required and must be written together:

1. **Which SiYuan notebook should host the wiki?** → ask for the notebook NAME (e.g. `my-knowledge-base`), then resolve it to an id from the Step 0 JSON.
   - Show the user the full notebook list (id + name) and let them pick an existing one, or type a new name to create.
   - Filter the list by exact name match against the typed value. **If exactly one match**, capture its `id` and write both `SIYUAN_NOTEBOOK_NAME` and `SIYUAN_NOTEBOOK_ID` to `.env`. **If multiple matches** (same name reused), surface the duplicates with their ids and ask the user to pick one; write both vars. **If no match**, mark it as "to be created in Step 2" and defer the id write until after `notebook create` returns it.
   - The id is what every CLI command other than `fs *` uses (`--notebook`, `query_sql ... WHERE box=`, `document lookup`, `notebook get-permissions`). The name only feeds `fs *` workspace paths. Skills MUST NOT derive one from the other at runtime — both come from `.env` directly.

2. **Where are your source documents?** → `SIYUAN_SOURCES_DIR`
   - Filesystem paths, comma-separated. Sources are still read off the local filesystem; only the wiki itself lives in SiYuan.
   - Default: empty (skip — the user can point at specific files later).

3. **Want to import Claude history?** → `CLAUDE_HISTORY_PATH`
   - Default: auto-discovers from `~/.claude`.
   - Set explicitly if Claude data is elsewhere.

4. **Token budget warning threshold?** → `WIKI_TOKEN_WARN_THRESHOLD`
   - Default: `100000` (warn when full-notebook read would cost > 100K tokens).
   - Set to `0` to disable. `wiki-status` shows a token footprint table and emits this warning automatically.

5. **Enable staged writes?** → `WIKI_STAGED_WRITES`
   - Default: unset / `false` (pages written directly to their final hpath).
   - Set to `true` for team wikis, high-stakes domains, or any notebook where the human wants final say on every LLM-written page.
   - When enabled, all new/updated pages land under `/<notebook>/_staging/<category>/` first; run `/wiki-stage-commit` to review and promote them.

Also write `~/.siyuan-wiki/config` with the same `SIYUAN_NOTEBOOK_ID`, `SIYUAN_NOTEBOOK_NAME`, and `SIYUAN_WIKI_REPO` so cross-project skills (`wiki-update` / `wiki-query`) work from anywhere.

## Step 2: Ensure the Notebook Exists

Use the JSON list from Step 0 to find the target notebook by name (case-sensitive exact match):

- **If exactly one match**, capture its `id` and write `SIYUAN_NOTEBOOK_ID` + `SIYUAN_NOTEBOOK_NAME` into `.env` (and `~/.siyuan-wiki/config`). Then verify the access level via `notebook get-permissions --notebook "<id>"`. Permission must be `rwd` for full functionality. If `d` is missing (`rw`), warn the user that destructive skills (`wiki-lint`, `wiki-rebuild`, `cross-linker`'s `find_replace`) will refuse to run until they grant delete permission. If only `r`, halt — even `wiki-setup` itself needs write access.

- **If multiple matches** (same name reused), surface the duplicates with their ids and ask the user to pick one. Write both ID + NAME after they decide.

- **If no match**, ask explicitly: "Notebook `<name>` does not exist. Should I create it?" On yes:

  ```
  siyuan-sisyphus notebook create --name "<SIYUAN_NOTEBOOK_NAME>"
  ```

  The CLI returns the new id in its output; capture it and write both `SIYUAN_NOTEBOOK_ID` and `SIYUAN_NOTEBOOK_NAME` to `.env` and `~/.siyuan-wiki/config` immediately. Newly created notebooks may take a brief indexing delay (a few seconds) before `document lookup` and `query_sql` can see documents written into them — the rest of this skill tolerates that lag by reading-by-path right after every write rather than searching for it.

  **Hard blocker — manual permission elevation required (per `llm-wiki/SKILL.md` §13 calibration note 10).** Newly created notebooks are returned with permission `r` (read-only). `notebook create` succeeds, but the very next `fs write` will fail with a permission error until a human opens the SiYuan desktop UI, right-clicks the notebook, and grants `rwd`. There is no CLI affordance to elevate. After running `notebook create`, this skill MUST:

  1. Verify the new permission level: `siyuan-sisyphus notebook get-permissions --id "<new-id>"`.
  2. If the result is anything other than `rwd`, **stop and prompt the human verbatim**:
     > Notebook `<name>` was created (id `<new-id>`) but its permission is `<r|rw>`. Please open the SiYuan desktop UI, right-click the notebook in the sidebar, choose "Permissions" (权限), and set it to `rwd` (read + write + delete). Then reply "可以了" / "ok" so I can resume.
  3. Wait for an affirmative reply, then re-run `notebook get-permissions` to confirm `rwd` before proceeding to Step 3. Do **not** silently retry writes during the wait — if the user replies before granting permission, the skeleton creation will fail mid-stream and require manual cleanup.

Do not silently create notebooks — always confirm.

## Step 3: Create the Subtree Skeleton

`siyuan-sisyphus fs write` creates **one document at a time**; it does NOT auto-create missing parents. Writing `/X/Y/Z` when `/X/Y` doesn't yet exist returns:

```
✗ [internal_error] Parent document not found at "/X/Y".
```

So the skeleton has to be seeded depth-first: parent doc first, then any `_index` placeholder underneath. In SiYuan, a category like `concepts` is itself a document — there's no separate "folder" concept. Writing `/<notebook>/concepts` directly creates the category document and gives later `wiki-ingest` runs a parent to write children under.

For each `cat` in `SIYUAN_CATEGORIES` (default: `concepts,entities,skills,references,synthesis,journal`):

```
siyuan-sisyphus fs write \
  --path "/<SIYUAN_NOTEBOOK_NAME>/<cat>" \
  --markdown "# <Cat>\n\n*Pages in this category will be listed by wiki-ingest.*\n"
```

That single write creates the category document. No `_index` child is needed — the category doc itself plays that role. Subsequent `wiki-ingest` runs write `/<notebook>/<cat>/<page-slug>` under it; that second-level write succeeds because the parent now exists.

Also seed the special subtrees the same way (single doc per name, no children at this stage):

```
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/projects"  --markdown "# Projects\n"
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/_archives" --markdown "# Archives\n"
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/_raw"      --markdown "# Raw / Staging Inbox\n\n*Drop rough notes via fs write into this subtree; the next wiki-ingest run will promote them.*\n"
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/_staging"  --markdown "# Staging\n\n*Review queue for LLM-written pages when WIKI_STAGED_WRITES=true. Promote via /wiki-stage-commit.*\n"
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/_meta"     --markdown "# Meta\n"
```

If a category document already exists, `fs write` (without `--overwrite`) refuses to clobber it — so the call is safely re-runnable: existing categories are kept untouched, new ones are added. Detect "already exists" errors and treat them as success.

## Step 4: Create Special Documents

### `/<notebook>/index`

```
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/index" --overwrite --markdown "$(cat <<'EOF'
---
title: Wiki Index
---

# Wiki Index

*This index is automatically maintained. Last updated: <TIMESTAMP>*

## Concepts

*No pages yet. Use `wiki-ingest` to add your first source.*

## Entities

## Skills

## References

## Synthesis

## Journal
EOF
)"
```

### `/<notebook>/log`

```
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/log" --overwrite --markdown "$(cat <<'EOF'
---
title: Wiki Log
---

# Wiki Log

- [<TIMESTAMP>] INIT notebook="<SIYUAN_NOTEBOOK_NAME>" categories=concepts,entities,skills,references,synthesis,journal
EOF
)"
```

### `/<notebook>/hot`

```
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/hot" --overwrite --markdown "$(cat <<'EOF'
---
title: Hot Cache
updated: <TIMESTAMP>
---

# Hot Cache

*A ~500-word semantic snapshot of recent activity. Updated after every major write operation.*

## Recent Activity

- [<TIMESTAMP>] INIT — notebook `<SIYUAN_NOTEBOOK_NAME>` initialized

## Active Threads

*None yet — start ingesting sources to populate.*

## Key Takeaways

*None yet.*

## Flagged Contradictions

*None yet.*
EOF
)"
```

### `/<notebook>/_meta/manifest`

The manifest body is JSON wrapped in a fenced code block so it's both human-inspectable in SiYuan and machine-parseable by every other skill. Initial content:

````
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest" --overwrite --markdown '# Manifest

```json
{
  "version": 1,
  "notebook": "<SIYUAN_NOTEBOOK_NAME>",
  "created": "<TIMESTAMP>",
  "sources": {},
  "_meta": {
    "cached_doc_ids": {}
  }
}
```
'
````

After writing, look up and cache the document ids of `/index`, `/log`, `/hot`, and `/_meta/manifest`:

```
siyuan-sisyphus document lookup --notebook "<SIYUAN_NOTEBOOK_ID>" --hpath "/log"
…
```

Update `/_meta/manifest` so `_meta.cached_doc_ids` looks like `{"log": "<id>", "index": "<id>", "hot": "<id>", "manifest": "<id>"}`. This saves a `document lookup` call on every subsequent ingest.

### `/<notebook>/_meta/taxonomy`

```
siyuan-sisyphus fs write --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/taxonomy" --overwrite --markdown "# Taxonomy\n\n*Controlled tag vocabulary. Owned by tag-taxonomy skill.*\n"
```

## Step 5: Mirror Frontmatter into Custom Attributes

For `index`, `log`, `hot`, `manifest`, run:

```
siyuan-sisyphus block set-attrs \
  --id <doc-id> \
  --attrs '{"custom-title":"<title>","custom-system":"true","custom-updated":"<TIMESTAMP>"}'
```

`custom-system=true` lets `wiki-status` and `wiki-lint` exclude these from page counts and freshness checks.

## Step 6: Verify Setup

Run a sanity check via `siyuan-sisyphus`:

- [ ] `siyuan-sisyphus notebook list --json` includes `<SIYUAN_NOTEBOOK_NAME>`.
- [ ] For each special doc (`index`, `log`, `hot`, `_meta/manifest`, `_meta/taxonomy`):

  ```
  siyuan-sisyphus document lookup --notebook "<SIYUAN_NOTEBOOK_ID>" --hpath "/<doc>"
  ```
  returns a doc id.
- [ ] For each category (`concepts`, `entities`, `skills`, `references`, `synthesis`, `journal`, `projects`, `_archives`, `_raw`, `_staging`):

  ```
  siyuan-sisyphus search query_sql --stmt "SELECT hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' AND hpath LIKE '/<cat>/%' LIMIT 1"
  ```
  returns at least one row (the `_index` placeholder).
- [ ] `.env` has both `SIYUAN_NOTEBOOK_ID` and `SIYUAN_NOTEBOOK_NAME` set (and the values match `~/.siyuan-wiki/config` if both exist).
- [ ] Source directories from `SIYUAN_SOURCES_DIR` (if any) exist and are readable on the local filesystem.

Report results and tell the user they can now:

1. Open SiYuan and switch to the new notebook to confirm the structure.
2. Run `wiki-status` to see what's available to ingest.
3. Run `wiki-ingest` to add their first sources.
4. Run `claude-history-ingest` to mine their Claude conversations.
5. Run `codex-history-ingest` to mine their Codex sessions (if applicable).
6. Run `wiki-status` again anytime to check the delta.

## Notes vs. obsidian-wiki

- No `mkdir` and no `.obsidian/` directory — SiYuan does not have a vault config dir, and notebook-level appearance is configured inside the SiYuan client.
- No QMD setup — SiYuan's native `search fulltext` and `search query_sql` replace it.
- No "open vault in Obsidian" step — the user navigates to the new notebook inside the SiYuan client.
- `_index` placeholder documents are intentional. They give SiYuan a real document at each category root so subsequent `fs write` paths under that category resolve cleanly without ambiguity about whether the parent is a folder or a leaf document.
