---
name: wiki-stage-commit
description: >
  Review and promote staged wiki pages to their final locations. Use when WIKI_STAGED_WRITES=true
  and the user says "/wiki-stage-commit", "review staged pages", "commit staged writes",
  "promote staged pages", "approve staged changes", or "what's waiting in staging".
  Shows each staged document, lets the user accept or reject it, and moves accepted documents to
  their final wiki locations via `fs mv`. Rejected documents are moved back to /_raw/ for manual editing.
---

# Wiki Stage Commit — Staged Write Promotion

You are reviewing LLM-written documents that are waiting in `/_staging/` for human approval before they land in the live wiki. This skill is only useful when `WIKI_STAGED_WRITES=true` in the wiki config. All wiki operations go through `siyuan-sisyphus`.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md`. This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`), `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths), and `WIKI_STAGED_WRITES`.
2. If `WIKI_STAGED_WRITES` is not set or is `false`, tell the user: "Staged writes mode is not enabled. Set `WIKI_STAGED_WRITES=true` in your `.env` to use this feature." Then stop.
3. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. Halt unless permission is `rwd` — `fs mv` requires delete permission on the source notebook to remove the staged document.

## Invocation Forms

```
/wiki-stage-commit               # interactive review: show each document and ask accept/reject
/wiki-stage-commit --all         # accept all staged documents without per-document review
/wiki-stage-commit --reject-all  # reject all staged documents (move to /_raw/ for manual editing)
/wiki-stage-commit --list        # list staged documents with summary, no changes
```

## Step 1: Inventory Staged Documents

Enumerate everything under `/_staging/` via `query_sql`:

```
siyuan-sisyphus search query_sql --stmt "
  SELECT id, hpath, name, ial, updated FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' AND hpath LIKE '/_staging/%' AND name != '_index'
  LIMIT 200
"
```

Distinguish two kinds of staged document by name suffix:

- **New pages** — hpath like `/_staging/<category>/<slug>` (no `.patch` suffix).
- **Patch documents** — hpath like `/_staging/<category>/<slug>.patch`. These propose edits to an existing live page at `/<category>/<slug>`.

Parse `ial` for `custom-title`, `custom-summary`, `custom-tags`, `custom-tier`, `custom-base-confidence`, `custom-sources`, and `custom-staged-at` (the timestamp the page was first staged).

Report the inventory:

```
Staged documents: 4 new pages, 2 updates

New pages:
  /_staging/concepts/attention-mechanism             (staged 2 days ago)
  /_staging/entities/andrej-karpathy                 (staged 2 days ago)
  /_staging/skills/fine-tuning-llms                  (staged yesterday)
  /_staging/references/attention-is-all-you-need     (staged 3 hours ago)

Updates (patch documents):
  /_staging/concepts/transformer-architecture.patch  (target: /concepts/transformer-architecture)
  /_staging/skills/prompt-engineering.patch          (target: /skills/prompt-engineering)
```

If `query_sql` returns nothing, report: "Nothing staged. All writes have been committed or no staged writes have been produced yet."

## Step 2: Per-Document Review (interactive mode)

For each staged document (new pages first, then patches):

### For new pages

Display a summary built from the `ial` columns plus the first 20 lines of `fs read`:

```
--- New page: /_staging/concepts/attention-mechanism ---
Title:      Attention Mechanism
Tags:       ml, architecture
Summary:    Core building block of transformers — computes weighted sum of values based on query-key similarity.
Tier:       supporting
Confidence: 0.72
Sources:    papers/attention.pdf

[Preview first 20 lines of body via fs read]
...

Accept [a], Reject [r], Skip [s], Preview full [p]?
```

`Preview full` reads the entire body via `fs read --path "/<SIYUAN_NOTEBOOK_NAME>/_staging/<category>/<slug>"` (CLI auto-paginates).

### For patch documents

Read the patch body via `fs read`, parse the `+`/`-` diff format, show a structured preview, and detect conflicts against the target's current `updated` timestamp:

```
siyuan-sisyphus search query_sql --stmt "
  SELECT updated, ial FROM blocks
  WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' AND hpath = '/<category>/<slug>'
  LIMIT 1
"
```

Compare the live page's `updated` against the patch's `custom-staged-at`. Display:

```
--- Update: /concepts/transformer-architecture ---
Source: /_staging/concepts/transformer-architecture.patch

Proposed additions (+):
+ Transformers outperform RNNs on tasks requiring long-range dependencies. ^[inferred]
+ New source: papers/survey-2026.pdf

Proposed deletions (-):
- The attention mechanism was first described in [Bahdanau 2015].  (to be replaced by updated claim)

⚠️  Conflict check: target page was modified 3 days AFTER this patch was staged. Review carefully.

Accept [a], Reject [r], Skip [s], Preview full diff [p]?
```

If `--all` flag is set, skip prompting and accept every document.
If `--reject-all` flag is set, skip prompting and reject every document.
If `--list` flag is set, stop after printing the inventory (Step 1).

## Step 3: Apply Decisions

### Accepting a new page

The promotion is one `fs mv` plus a custom-attribute touch-up:

```
siyuan-sisyphus fs mv \
  --src "/<SIYUAN_NOTEBOOK_NAME>/_staging/<category>/<slug>" \
  --dst "/<SIYUAN_NOTEBOOK_NAME>/<category>/<slug>"
```

The CLI flags `fs mv` as "advanced · confirmation required" — restate the impact in one sentence ("promote /_staging/concepts/foo to /concepts/foo, removing the staged copy") and confirm before running, even inside `--all` mode (one batched confirmation is acceptable for `--all`).

After the move:

1. Look up the new doc id and clear the `custom-staged-at` attribute (the page is no longer staged):

   ```
   siyuan-sisyphus document lookup --notebook "<SIYUAN_NOTEBOOK_ID>" --hpath "/<category>/<slug>"
   siyuan-sisyphus document set-attr --id <doc-id> --attrs-json '{"custom-staged-at":"","custom-updated":"<TIMESTAMP>"}'
   ```

2. Refresh the live `/<SIYUAN_NOTEBOOK_NAME>/index` to include the promoted page.

### Accepting a patch

Patches modify an existing live document; you cannot just `fs mv` them. The flow is read-merge-write:

1. Read the current live body: `fs read --path "/<SIYUAN_NOTEBOOK_NAME>/<category>/<slug>"`.
2. Read the patch body: `fs read --path "/<SIYUAN_NOTEBOOK_NAME>/_staging/<category>/<slug>.patch"`.
3. Apply the proposed additions and deletions in memory (string-level merge against the live body — keep semantics, don't just append).
4. Write the merged body back via `fs write --overwrite`:

   ```
   siyuan-sisyphus fs write \
     --path "/<SIYUAN_NOTEBOOK_NAME>/<category>/<slug>" \
     --overwrite \
     --markdown "<merged-body>"
   ```

5. Look up the doc id and update `custom-updated` plus any frontmatter fields that changed (sources, summary, tags):

   ```
   siyuan-sisyphus document set-attr --id <doc-id> --attrs-json '{"custom-updated":"<TIMESTAMP>","custom-summary":"<merged-summary>"}'
   ```

6. Delete the patch document with explicit confirmation:

   ```
   siyuan-sisyphus fs rm --path "/<SIYUAN_NOTEBOOK_NAME>/_staging/<category>/<slug>.patch"
   ```

### Rejecting a document

Move the staged document under `/_raw/` with a `rejected-` prefix so the user can find it:

```
siyuan-sisyphus fs mv \
  --src "/<SIYUAN_NOTEBOOK_NAME>/_staging/<category>/<slug>" \
  --dst "/<SIYUAN_NOTEBOOK_NAME>/_raw/rejected-<category>-<slug>"
```

Patch documents are renamed similarly: `_staging/<category>/<slug>.patch` → `_raw/rejected-patch-<category>-<slug>`.

### Conflict detection on patch accept

Before applying a patch, the conflict check from Step 2 already ran against `custom-updated` of the live target. If the target was modified AFTER the patch's `custom-staged-at`, warn:

```
⚠️ Conflict: target was updated since this patch was staged. Applying may lose recent changes.
Apply anyway [y], Skip [s], Reject [r]?
```

In `--all` mode, conflicts default to **skip** rather than apply, and are reported in Step 5.

## Step 4: Update Tracking

After processing all staged documents:

1. **Hot cache** — update the Recent Activity section of `/<SIYUAN_NOTEBOOK_NAME>/hot` ("Committed N staged pages; rejected M; skipped K") via `fs write --overwrite`.
2. **Log** — append one line via `block append` to the cached log doc id (look it up from the manifest's `_meta.cached_doc_ids` if not in memory):

   ```
   siyuan-sisyphus block append \
     --parent-id <log-doc-id> \
     --data-type markdown \
     --data "- [<TIMESTAMP>] STAGE_COMMIT accepted=N rejected=M skipped=K"
   ```

3. **Manifest** — if any of the accepted pages were tracked under a project, update `projects.<project>.pages_in_notebook` accordingly via the read-mutate-write JSON-in-fence flow described in `wiki-update`.

## Step 5: Report

```
Stage commit complete.

✅  Accepted (N):
  /concepts/attention-mechanism            → now live
  /entities/andrej-karpathy                → now live
  /concepts/transformer-architecture       → updated (patch applied)

❌  Rejected (M):
  /skills/fine-tuning-llms                 → moved to /_raw/rejected-skills-fine-tuning-llms

⏭️  Skipped (K):
  /references/attention-is-all-you-need    → still in /_staging/

Staging queue: K documents remaining
```

## Notes

- Staged documents use the same page template as live pages — they are ready to land, just awaiting approval.
- Patches use a human-readable diff format: lines starting with `+` are additions, lines starting with `-` are deletions.
- `/index` and `/log` are always written immediately on ingest (they are low-risk tracking documents) — only category pages go through staging.
- SiYuan's graph view shows everything under `/_staging/` just like any other document. If you want them excluded from cross-link analysis, set `custom-visibility=internal` on each staged page; `wiki-status` insights mode and `cross-linker` skip non-public visibility tags.
- All `fs mv` and `fs rm` operations require notebook permission `rwd`. Read-only or `rw` notebooks will fail Step 0 preflight and never reach Step 3.
