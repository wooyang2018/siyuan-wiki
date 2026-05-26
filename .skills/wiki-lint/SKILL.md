---
name: wiki-lint
description: >
  Audit and maintain the health of the SiYuan-backed siyuan-wiki. Use this skill when the user wants
  to check their wiki for issues, find orphaned pages, detect contradictions, identify stale content,
  fix broken wikilinks, or perform general maintenance on their knowledge base. Also triggers on
  "clean up the wiki", "what needs fixing", "audit my notes", or "wiki health check". Add
  --consolidate to switch from report-only to act-and-report mode (the "dream cycle"): fixes broken
  links, adds missing cross-references for orphans, corrects lifecycle states, demotes stale
  peripheral pages, normalizes tag aliases, and adds contradiction callouts — all with a dry-run
  preview and explicit user confirmation before any writes.
---

# Wiki Lint — Health Audit

> **Link format (per `llm-wiki/SKILL.md` §15 + §13 calibration note 7):** all internal links between wiki pages — body text, `## Related` lists, `relationships:` mirrors, `redirects_to`, dashboards, anything — are emitted as SiYuan native block references `((<doc-id> "display text"))`. SiYuan does **not** parse `[[wikilink]]` markdown; only block references populate the `refs` table, the backlink index, and the global graph view. Resolve doc ids once via `SELECT id, hpath FROM blocks WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>' LIMIT 5000`. The legacy `[[...]]` notation that appears in some examples below is shorthand for the same target — when you actually emit text, write `((id "text"))`.

You are performing a health check on a SiYuan-backed wiki. Your goal is to find and fix structural issues that degrade the wiki's value over time. Every read and every write goes through `siyuan-sisyphus`.

**Before scanning anything:** follow the Retrieval Primitives table in `llm-wiki/SKILL.md`. The lint passes here are designed to lean on `query_sql` against the `ial` column and `search get_backlinks` rather than on whole-page reads. On a large notebook, blindly reading every page to lint it is exactly what this framework is built to avoid.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md` (walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup). This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`) and `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths).
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`.
   - **Default `--check` mode** is read-class: any of `r` / `rw` / `rwd` works.
   - **`--consolidate` mode** is write-class: requires `rwd`.
3. Pull the registry once. Almost every check below reads from this single query rather than reopening pages:

   ```
   siyuan-sisyphus search query_sql --stmt "
     SELECT id, hpath, name, ial, length, updated FROM blocks
     WHERE type='d' AND box='<SIYUAN_NOTEBOOK_ID>'
       -- (filter '/_*' prefixes client-side per llm-wiki §13 note 8)
     LIMIT 1000
   "
   ```

   Parse `ial` for `custom-title`, `custom-aliases`, `custom-tags`, `custom-category`, `custom-summary`, `custom-sources`, `custom-base-confidence`, `custom-lifecycle`, `custom-lifecycle-changed`, `custom-tier`, `custom-relationships`, `custom-superseded-by`, `custom-promotion-status`, `custom-affinity`. Cache `length` and `updated` for staleness/token math.
4. Read `/<SIYUAN_NOTEBOOK_NAME>/log` for recent activity context (use the cached log doc id from manifest's `_meta.cached_doc_ids` to bound the read to the last ~50 entries — `block append` writes are short).

> **Calibration warning (per `llm-wiki/SKILL.md` §13 notes 3, 4, 8, 9):** SQL queries in this skill avoid `COUNT(*)`, `ial LIKE '%custom-...%'`, and `hpath NOT LIKE '/_%'` because all three are silently filtered by SiYuan's permission layer. Reads against `refs` / `spans` / `assets` MUST include `WHERE box='<SIYUAN_NOTEBOOK_ID>'` even when redundant — without it the row count comes back as zero.

## Lint Checks

Run these checks in order against the registry. Report findings as you go.

### 1. Orphaned Pages

Find pages with zero incoming wikilinks. These are knowledge islands that nothing connects to.

**How to check:**

For each page in the registry (skip `/index`, `/log`, `/hot`, anything under `/_` subtrees), call:

```
siyuan-sisyphus search get_backlinks --id <doc-id> --mode both
```

Pages whose backlink response is empty (no document refs, no plain-text mentions) are orphans. This is the single canonical source of incoming-link counts — never replicate it by greping the notebook for `[[<name>]]`, the SiYuan backlink index already does that work and stays in sync with writes.

**How to fix:**

- Identify which existing pages should link to the orphan (use `search fulltext --query "<orphan title or alias>"` to find body-text mentions that aren't yet wikilinked).
- Add wikilinks in appropriate sections of those pages via `fs write --overwrite` of the merged body.

### 2. Broken Wikilinks

Find `[[wikilinks]]` that point to documents that don't exist.

**How to check:**

For each page in the registry, `fs read` its body and extract every `[[...]]` reference. Then for each link target:

- Normalize: lowercase, strip whitespace, drop any leading `/`.
- Look it up against the registry's `name` and `hpath` columns. Aliases also count.

If no match, flag the link as broken with the source page's hpath and the target string.

(The `get_backlinks` API returns the resolved-and-existing edges; broken links are precisely the body-text `[[...]]` references with no resolution. So you need the body read here — there's no cheaper way.)

**How to fix:**

- If the target was renamed, update the link to the new path.
- If the target should exist, create it (consider whether it belongs in concepts/entities/skills).
- If the link is wrong, remove or correct it.

### 3. Missing Frontmatter

Every page should have these custom attributes in `ial`: `custom-title`, `custom-category`, `custom-tags`, `custom-sources`, `custom-created`, `custom-updated`.

**How to check:**

Iterate the registry rows. For each, check that all six `custom-*` keys are present in the parsed `ial`. **Don't read the body** — the `ial` column is the index, and any well-formed page set its custom attributes via `block set-attrs` after writing the body.

If a page has YAML frontmatter in its body but no matching `custom-*` attributes (i.e. the writer forgot the second call), flag it as "frontmatter-not-mirrored". This is a common ingest bug and can be fixed by re-running `block set-attrs`.

**How to fix:**

- Add missing fields with reasonable defaults via `block set-attrs --id <doc-id> --attrs '{...}'`.
- For "frontmatter-not-mirrored", parse the body's YAML and mirror it.

### 3a. Missing Summary (soft warning)

Every page *should* have a `custom-summary` attribute (mirror of `summary:` frontmatter) — 1–2 sentences, ≤200 chars. This is what cheap retrieval (e.g. `wiki-query`'s index-only mode) reads to avoid opening page bodies.

**How to check:**

Registry pass: flag any page without `custom-summary`, **but as a soft warning, not an error** — older pages predating this field are fine; the check exists to nudge ingest skills into filling it on new writes. Also flag pages whose summary exceeds 200 chars.

**How to fix:**

- Re-ingest the page, or manually write a short summary (1–2 sentences of the page's content) and mirror via `block set-attrs`.

### 4. Stale Content

Pages whose `updated` timestamp is old relative to their sources.

**How to check:**

For each registry page with `custom-sources`, look up each source's filesystem mtime (sources are still on disk). Compare against the page's `blocks.updated` (already in the registry). Flag pages where any source mtime > page updated.

For pages with `custom-sources` pointing to other wiki pages (not files), compare against the linked page's `updated`.

### 5. Contradictions

Claims that conflict across pages.

**How to check:**

This requires reading related pages and comparing claims — it's intrinsically expensive. Scope it:

- Walk pages with `custom-relationships` containing entries of `type: contradicts` — those are explicitly flagged contradictions; verify both targets exist and the relationship is reciprocated where appropriate.
- For unflagged contradictions, run `search fulltext --query "however"`, `--query "in contrast"`, `--query "despite"` and review the hits manually for cross-page tension.
- Focus on pages that share tags or appear together in `get_backlinks` for the same hub concept.

**How to fix:**

- Add an "Open Questions" section noting the contradiction.
- Reference both sources and their claims via `[[wikilink]]`.
- If the contradiction is asymmetric (page A acknowledges page B's claim, but B doesn't reciprocate), add `relationships: contradicts` on both pages.

### 6. Index Consistency

Verify `/<SIYUAN_NOTEBOOK_NAME>/index` matches the actual page inventory.

**How to check:**

- `fs read --path "/<SIYUAN_NOTEBOOK_NAME>/index"` and parse out the bullet/link list.
- Compare against the registry hpaths.
- Flag pages on disk but not in index, and links in index that don't resolve to a registry hpath.
- Also check that summaries shown in index still match each page's `custom-summary` (drift).

**How to fix (consolidate mode):**

- Rewrite `/index` from the registry — `fs write --path "/<SIYUAN_NOTEBOOK_NAME>/index" --overwrite --markdown "<rebuilt-body>"`. This is cheaper than splicing changes; the index is small and rebuilding is O(N).

### 7. Provenance Drift

Check whether pages are being honest about how much of their content is inferred vs extracted. See the Provenance Markers section in `llm-wiki/SKILL.md` for the convention.

**How to check:**

For each page with `custom-provenance` (a compact JSON blob mirroring the YAML `provenance:` block) or any `^[inferred]`/`^[ambiguous]` markers in its body:

- `fs read` the body once per such page (don't read pages with no provenance signal at all).
- Count sentences/bullets and tally how many end with each marker.
- Compute rough fractions (`extracted`, `inferred`, `ambiguous`).
- Apply these thresholds:
  - **AMBIGUOUS > 15%**: flag as "speculation-heavy" — even 1-in-7 claims being genuinely uncertain is a signal the page needs tighter sourcing or should be moved to `/synthesis/`.
  - **INFERRED > 40% with no `custom-sources`**: flag as "unsourced synthesis" — the page is making connections but has nothing to cite.
  - **Hub pages** (top 10 by `get_backlinks` count, computed once at the start of this check) with INFERRED > 20%: flag as "high-traffic page with questionable provenance" — errors on hub pages propagate to every page that links to them.
  - **Drift**: when stored `custom-provenance` and recomputed values differ by more than 0.20 in any field, flag.
- **Skip** pages with neither stored provenance nor markers — treated as fully extracted by convention.

**How to fix:**

- Ambiguous-heavy: re-ingest from sources, resolve uncertain claims, or split speculative content into a `/synthesis/` page.
- Unsourced synthesis: add `sources:` in the body's YAML frontmatter, mirror via `block set-attrs`, or relabel as synthesis.
- Hub pages with INFERRED > 20%: prioritize for re-ingestion — errors here have the widest blast radius.
- Drift: rewrite the `custom-provenance` attribute to match the recomputed values (consolidate mode only).

### 8. Fragmented Tag Clusters

Tags imply a topic cluster. If pages sharing a tag don't reference each other, the cluster is fragmented.

**How to check:**

Build a tag → pages map from the registry's `custom-tags`. For each tag with ≥ 5 pages:

- `n` = page count for this tag.
- `actual_links` = sum of `get_backlinks` between any two pages in the tag group (already cached from Check 1).
- `cohesion = actual_links / (n × (n-1) / 2)`.
- Flag tag groups where cohesion < 0.15 and n ≥ 5.

**How to fix:**

- Run the `cross-linker` skill targeted at the fragmented tag — it surfaces and inserts the missing links.
- If a tag group is large (n > 15) and still fragmented, consider splitting into more specific sub-tags via `tag-taxonomy`.

### 9. Visibility Tag Consistency

Checks that `visibility/` tags are applied correctly and aren't silently missing where they matter.

**How to check:**

- **Untagged PII patterns:** `search fulltext --query "password"`, `--query "api_key"`, `--query "ssn"`, `--query "secret token"` etc. For each hit, check whether the page's `custom-tags` includes `visibility/pii` or `visibility/internal`. If neither, flag as likely mis-classification. (Use the page-level hits returned by fulltext rather than re-reading bodies — sufficient for triage.)
- **`visibility/pii` without `sources:`:** registry pass — flag any page whose `custom-tags` contains `visibility/pii` but `custom-sources` is empty.
- **Visibility tags in taxonomy:** `fs read --path "/<SIYUAN_NOTEBOOK_NAME>/_meta/taxonomy"` and search the body string for `visibility/`. If found, flag — these are system tags and must not appear in the user-facing taxonomy document.

**How to fix:**

- For untagged PII patterns: add `visibility/pii` (or `visibility/internal` if it's team-context rather than personal data) and mirror via `block set-attrs`.
- For missing `sources:`: add provenance or escalate to the user — don't auto-fill.
- For taxonomy contamination: remove the `visibility/` entries from `/_meta/taxonomy` (consolidate mode only).

### 10. Misc Promotion Candidates

Find pages in `/misc/` that have accumulated enough project affinity to be promoted.

**How to check:**

Filter the registry to pages whose hpath starts with `/misc/` or whose `custom-promotion-status` is `misc`. For each, read `custom-affinity` (a compact `project:score,project:score` string written by `cross-linker`). Flag pages where any single project's score ≥ 3.

**How to fix:**

- If affinity scores look stale (e.g. empty on a page with many `get_backlinks`), run `cross-linker` first.
- To promote: `fs mv --src "/<SIYUAN_NOTEBOOK_NAME>/misc/<slug>" --dst "/<SIYUAN_NOTEBOOK_NAME>/projects/<project>/references/<slug>"`. Then `block set-attrs` to clear `custom-promotion-status` and update `custom-category`. Backlinks resolve automatically — SiYuan rewrites `[[]]` references against doc id, not path.

### 11. Synthesis Gaps

Identify high-value synthesis opportunities the wiki is missing — concept pairs that co-occur across many pages but have no `/synthesis/` page connecting them.

**How to check:**

- Registry pass: list pages under `/synthesis/`, parse their `[[wikilinks]]` (or titles) for the concept pairs they cover.
- Pick 10–15 frequently linked concepts from `/concepts/` and `/entities/` (rank by `get_backlinks` count).
- For each pair (A, B), count co-occurrence via two SQL hits:
  ```
  siyuan-sisyphus search query_sql --stmt "
    -- 'SELECT COUNT(DISTINCT root_id) AS n FROM refs' triggers permission_filtered (§13 note 3); pull root_ids and count client-side
    SELECT DISTINCT root_id FROM refs
    WHERE def_block_id = '<A-doc-id>'
  "
  ```
  and similarly for B, then take the intersection client-side using `get_backlinks` on each. The `refs` table is SiYuan's authoritative reference index — much cheaper than `fulltext` for this.
- Flag pairs with co-occurrence ≥ 3 that have no existing synthesis page.

**How to fix:**

- Run `/wiki-synthesize` to automatically discover and fill the top gaps.

### 12. Confidence and Lifecycle Schema

Enforces the confidence + lifecycle frontmatter schema (see `llm-wiki/SKILL.md`, Confidence and Lifecycle section).

Two modes:
- **`--check`** (default, read-only) — reports errors and warnings.
- **`--fix`** (within `--consolidate`) — may rewrite `custom-base-confidence` only when drift is detected (Rule 12e); never rewrites `custom-lifecycle`.

#### Rule 12a — `lifecycle` enum validation

**How to check:** registry pass — flag any `custom-lifecycle` value not in `{draft, reviewed, verified, disputed, archived}`. If the field is missing, that's a separate Phase-gated warning (see Migration Timeline below).

**How to fix:** n/a (only a human should set lifecycle state).

#### Rule 12b — `base_confidence` range

**How to check:** registry pass — flag any `custom-base-confidence` outside `[0.0, 1.0]` or pages missing the field entirely.

**How to fix:** n/a (wrong value means the writing skill computed it wrong — surface for manual correction).

#### Rule 12c — Stale page report (computed overlay)

Staleness is never stored — it is computed at read time: `is_stale = (today − updated) > 90 days`.

**How to check:** registry pass — for each page, compute `is_stale` from `blocks.updated`. If stale, also check `custom-lifecycle`:

- Stale pages with `lifecycle: verified` get a louder annotation (these are the most dangerous — high-trust pages that may be wrong).
- All other stale pages report as a standard warning.

**How to fix:** `--fix` does **not** rewrite `lifecycle`. Staleness clears automatically when a re-ingest bumps `updated`.

#### Rule 12d — Supersession integrity

**How to check:** for each page with `custom-superseded-by` set:

- Verify the target page exists in the registry.
- Verify the target is not itself `archived` (no chained supersession).
- Verify there are no cycles (A → B → A).
- Warn if `custom-lifecycle != archived` while `custom-superseded-by` is set (inconsistent state).

**How to fix:** n/a — flag for human resolution.

#### Rule 12e — Confidence drift

**How to check:** for pages with both `custom-base-confidence` and `custom-sources`, recompute `base_confidence` using the formula in `llm-wiki/SKILL.md`. Drift is `|stored − recomputed| > 0.05`.

**How to fix (`--fix` only):** rewrite the `custom-base-confidence` attribute via `block set-attrs`. **Also update the body's YAML** if it contains a `base_confidence:` line — otherwise the body and index drift apart on the next read. Use `fs replace` for the targeted YAML line edit, or rewrite the whole body via `fs write --overwrite` if multiple frontmatter lines change.

#### Migration timeline

| Phase | When | Behavior on missing fields |
|---|---|---|
| Phase 1: Soft launch | Initial release | Warning only — missing `custom-base-confidence` or `custom-lifecycle` on any page |
| Phase 2: New pages enforced | +2 weeks | Error for newly created pages missing the fields; existing pages still warn |
| Phase 3: Full enforcement | +6 weeks, gated on a backfill script | Error for all pages |

#### Output additions

Add to the Wiki Health Report:

```markdown
### Confidence/Lifecycle Issues (N found)
- `/concepts/foo` — missing `custom-lifecycle` (warning: Phase 1)
- `/entities/bar` — `custom-lifecycle: stalestate` is not a valid enum value
- `/concepts/scaling` — `custom-base-confidence: 1.4` is out of range [0.0, 1.0]
- `/synthesis/old-analysis` — STALE (last updated 2025-10-01, 182 days ago) lifecycle=verified ⚠️ HIGH PRIORITY
- `/concepts/outdated` — STALE (last updated 2025-11-15, 137 days ago) lifecycle=draft
- `/entities/tool-v1` — `custom-superseded-by: [[entities/tool-v2]]` but lifecycle=draft (expected archived)
- `/concepts/drift-example` — base_confidence drift: stored=0.80, recomputed=0.59 (delta=0.21)
```

Append to the `LINT` log entry: `... lifecycle_issues=N`.

### 13. Typed Relationships Validity

Validate `custom-relationships` JSON. Skip pages without it — the field is optional.

**Allowed types:** `extends`, `implements`, `contradicts`, `derived_from`, `uses`, `replaces`, `related_to`.

**How to check:**

Registry pass — for each page with `custom-relationships`, parse the JSON. For each entry:

1. **Type validation** — flag any `type` not in the allowed set above.
2. **Broken target** — strip `[[` and `]]` from `target`, normalize, and check it resolves against the registry. Flag unresolved targets.
3. **Self-reference** — flag entries whose resolved target equals the page's own doc id.

**How to fix (`--consolidate` only):**

- Invalid type: correct the value to the nearest allowed type, or use `related_to` when ambiguous.
- Broken target: update or remove the entry; if the target page should exist, create it first.
- Self-reference: remove the entry.

Apply via `block set-attrs` (rewrite `custom-relationships`) **and** in the body's YAML (use `fs write --overwrite` since multi-line YAML edits require whole-page rewrites — `block update` truncates).

**Output additions:**

```markdown
### Typed Relationship Issues (N found)
- `/concepts/foo` — relationships[1]: type "contradication" is not an allowed type (did you mean "contradicts"?)
- `/concepts/bar` — relationships[0]: target "[[skills/nonexistent-skill]]" resolves to no page
- `/entities/baz` — relationships[2]: self-reference (target resolves to this page's own id)
```

Append to the `LINT` log entry: `... relationship_issues=N`.

## Output Format

Report findings as a structured list:

```markdown
## Wiki Health Report

### Orphaned Pages (N found)
- `/concepts/foo` — no incoming links

### Broken Wikilinks (N found)
- `/entities/bar` body line 15 — links to [[nonexistent-page]]

### Missing Frontmatter (N found)
- `/skills/baz` — missing custom-tags, custom-sources

### Stale Content (N found)
- `/references/paper-x` — source modified 2024-03-10, page last updated 2024-01-05

### Contradictions (N found)
- `/concepts/scaling` claims "X" but `/synthesis/efficiency` claims "not X"

### Index Issues (N found)
- `/concepts/new-page` exists in notebook but not in /index

### Missing Summary (N found — soft)
- `/concepts/foo` — no custom-summary
- `/entities/bar` — summary exceeds 200 chars

### Provenance Issues (N found)
- `/concepts/scaling` — AMBIGUOUS > 15%: 22% of claims are ambiguous (re-source or move to /synthesis)
- `/entities/some-tool` — drift: stored inferred=0.10, recomputed=0.45
- `/concepts/transformers` — hub page (31 incoming) with INFERRED=28%: errors here propagate widely
- `/synthesis/speculation` — unsourced synthesis: no custom-sources, 55% inferred

### Fragmented Tag Clusters (N found)
- **systems** — 7 pages, cohesion=0.06 ⚠️ — run cross-linker on this tag
- **databases** — 5 pages, cohesion=0.10 ⚠️

### Visibility Issues (N found)
- `/entities/user-records` — body matches PII pattern but no visibility/pii tag
- `/concepts/auth-flow` — tagged visibility/pii but missing custom-sources
- `/_meta/taxonomy` — contains visibility/internal entry (system tag must not be in taxonomy)

### Misc Promotion Candidates (N found)
| Page | Top Project | Affinity Score |
|---|---|---|
| `/misc/web-martinfowler-articles-microservices` | siyuan-wiki | 4 |

### Typed Relationship Issues (N found)
- `/concepts/foo` — relationships[1]: type "contradication" is not an allowed type
- `/concepts/bar` — relationships[0]: target "[[skills/nonexistent]]" resolves to no page

### Synthesis Gaps (N found)
| Pair | Co-occurrence | Suggested Action |
|---|---|---|
| [[Caching]] × [[Consistency]] | 5 pages | Run /wiki-synthesize |
| [[Testing]] × [[Observability]] | 3 pages | Run /wiki-synthesize |
```

## After Linting

Append to `/<SIYUAN_NOTEBOOK_NAME>/log` via `block append`:

```
- [<TIMESTAMP>] LINT issues_found=N orphans=X broken_links=Y stale=Z contradictions=W prov_issues=P missing_summary=S fragmented_clusters=F visibility_issues=V promotion_candidates=C synthesis_gaps=G relationship_issues=R lifecycle_issues=L
```

Offer to fix issues automatically (i.e. switch to `--consolidate`) or let the user decide which to address.

---

## Consolidate Mode (`--consolidate`)

Triggered by `wiki-lint --consolidate`. Switches from report-only to **act-and-report** — the "dream cycle" that runs periodically so the wiki self-heals. **Requires `rwd` permission**; halts otherwise.

### Safety protocol

**Always run in dry-run first.** Before writing anything:

1. Run all lint checks (Step 1–13 above).
2. Print the planned consolidation actions as a structured list (see Dry-Run Output below).
3. Ask the user: `"Apply these N changes? [yes / no / select by number]"`.
4. Only proceed with writes after explicit confirmation. If the user selects individual actions, apply only those.
5. Never merge pages — use `wiki-dedup` for that. Only link, promote, demote, and flag.

### Consolidation actions (in order, after confirmation)

#### Action 1: Fix broken wikilinks

For each broken `[[Target]]` found in Check 2:

- Search the registry's `name`, `custom-title`, and `custom-aliases` for a fuzzy match (Levenshtein ≤ 2 or shared root word).
- If a unique best match exists: rewrite the link in the body via `fs replace --path "/<SIYUAN_NOTEBOOK_NAME>/<source-hpath>" --old "[[<old-target>]]" --new "[[<correct-path>]]"`. `fs replace` is the right tool here — it edits one document body without rewriting unrelated content. Confirm before running (CLI prompts).
- If no match or ambiguous: convert the link to plain text using the same `fs replace` flow with `--new "<Target>"` and add a comment line via `block append`.
- Never create a new page just to satisfy a broken link.

#### Action 2: Add missing cross-references for orphans

For each orphan page found in Check 1:

- Run `search fulltext --query "<orphan title>"` and `--query "<each alias>"`.
- For each hit page that mentions the orphan in plain text without a wikilink, use `fs replace` to wrap the first natural mention in `[[orphan-path]]`.
- Limit to 3 insertions per orphan — don't flood pages with links.

#### Action 3: Correct lifecycle states

Apply these rules automatically (they enforce the documented state machine — no human judgment needed):

- **Promote `draft` → `reviewed`:** pages where `custom-lifecycle: draft` AND `custom-created` > 30 days ago AND `custom-base-confidence > 0.7`. Update both the body's YAML (`fs write --overwrite` after merging) and the custom attributes:
  ```
  block set-attrs --id <doc-id> --attrs '{"custom-lifecycle":"reviewed","custom-lifecycle-changed":"<today>","custom-lifecycle-reason":"auto-promoted by wiki-lint --consolidate: age>30d, confidence>0.7"}'
  ```
- **Demote `verified` → `stale`:** NOT a state transition — `stale` is a computed overlay, not a lifecycle value. Instead, for verified pages where staleness > 180 days, prepend a callout block to the body:
  ```
  > ⚠️ **Stale**: This page was last updated <date>. Verify before relying on it.
  ```
  Use `fs replace --path "..." --old "<first-line-of-body>" --new "<callout>\n\n<first-line-of-body>"`. Only add if the callout isn't already present.
- **Do not change `reviewed` → `verified` or any other transition** — those are human-only.

#### Action 4: Tier demotion

For pages with `custom-tier: supporting` (or unset) that have 0 incoming links AND haven't been updated in 90+ days:

- `block set-attrs --id <doc-id> --attrs '{"custom-tier":"peripheral"}'`.
- Mirror into body YAML if it has a `tier:` line.
- Emit the demotion list for the user to review.
- Do not demote `custom-tier: core` pages automatically.

#### Action 5: Tag normalization

`fs read /<SIYUAN_NOTEBOOK_NAME>/_meta/taxonomy` for the alias mapping (e.g., `ml → machine-learning`). For each registry page, replace alias tags with their canonical form in `custom-tags` (and the body's `tags:` YAML if present). This is a subset of `tag-taxonomy`'s work — only alias fixes, no full audit.

#### Action 6: Contradiction callouts

For each pair of pages marked as contradicting each other (via `custom-relationships` `type: contradicts` or flagged in Check 5):

- Read the body and check whether a `> ⚠️ Contradiction flagged with [[Other Page]]` callout already exists near the relevant claim.
- If not, insert it at the end of the "Key Ideas" section (or before "Open Questions" if no "Key Ideas" section). Use `fs replace` with the section-anchor pattern, or `fs write --overwrite` if multiple changes per page.
- Do not resolve the contradiction; only flag it.

### Action 7: Write consolidation report

After all actions, write a report to `/<SIYUAN_NOTEBOOK_NAME>/synthesis/consolidation-<YYYY-MM-DD>`:

```
siyuan-sisyphus fs write \
  --path "/<SIYUAN_NOTEBOOK_NAME>/synthesis/consolidation-<YYYY-MM-DD>" \
  --overwrite \
  --markdown "<rendered-body>"

siyuan-sisyphus document lookup --notebook "<SIYUAN_NOTEBOOK_ID>" --hpath "/synthesis/consolidation-<YYYY-MM-DD>"
siyuan-sisyphus block set-attrs --id <doc-id> --attrs '{
  "custom-title":"Consolidation Report <YYYY-MM-DD>",
  "custom-category":"synthesis",
  "custom-tags":"maintenance,consolidation",
  "custom-summary":"Auto-generated consolidation report from wiki-lint --consolidate run on <date>.",
  "custom-lifecycle":"draft",
  "custom-tier":"peripheral",
  "custom-created":"<TIMESTAMP>",
  "custom-updated":"<TIMESTAMP>"
}'
```

Body shape:

```markdown
---
title: Consolidation Report <YYYY-MM-DD>
category: synthesis
tags: [maintenance, consolidation]
summary: >-
    Auto-generated consolidation report from wiki-lint --consolidate run on <date>.
lifecycle: draft
tier: peripheral
created: <ISO timestamp>
updated: <ISO timestamp>
---

# Consolidation Report — <YYYY-MM-DD>

## Summary
- Broken links fixed: N
- Cross-references added: M
- Lifecycle states updated: K
- Tier demotions: D
- Tags normalized: T
- Contradiction callouts added: C

## Broken Link Fixes
- `/concepts/foo` line 12 — [[OldTarget]] → [[correct-target]]
- `/entities/bar` line 8 — [[Missing]] → "Missing" (no match found)

## Cross-References Added (orphan rescue)
- `/concepts/baz` — now linked from: [[concepts/alpha]], [[skills/beta]]

## Lifecycle Updates
- `/concepts/old-draft` — draft → reviewed (age 45d, confidence 0.74)
- `/synthesis/stale-verified` — stale callout added (last updated 2025-10-01)

## Tier Demotions
- `/concepts/unused-concept` — supporting → peripheral (0 links, 120 days stale)

## Tag Normalizations
- `/entities/some-tool` — `ml` → `machine-learning`

## Contradiction Callouts
- `/concepts/scaling` — flagged contradiction with [[synthesis/efficiency]]
```

### Dry-Run Output (shown before any writes)

```
wiki-lint --consolidate — Dry Run

Planned actions (N total):
[1] Fix broken link: /concepts/foo line 12 [[OldTarget]] → [[correct-target]]
[2] Add cross-ref: /concepts/baz ← [[concepts/alpha]] (orphan rescue)
[3] Lifecycle: /concepts/old-draft → reviewed (age 45d, confidence 0.74)
[4] Tier demotion: /concepts/unused → peripheral (0 links, 112 days stale)
[5] Tag alias: /entities/some-tool: ml → machine-learning
[6] Contradiction callout: /concepts/scaling ↔ [[synthesis/efficiency]]

Apply these 6 changes? [yes / no / select by number]
```

### Log entry for consolidate mode

```
- [<TIMESTAMP>] LINT_CONSOLIDATE links_fixed=N orphans_rescued=M lifecycle_updates=K tier_demotions=D tag_fixes=T contradiction_callouts=C report=/synthesis/consolidation-<YYYY-MM-DD>
```

## Notes vs. obsidian-wiki

- **Backlinks come from `get_backlinks`, not vault-wide grep.** That's the single biggest reason this skill is fast on a SiYuan-backed wiki — the index is server-maintained and tracks both wikilink references and plain-text mentions.
- **Eventual consistency caveat:** `search fulltext` may briefly miss content written in the same skill run. When verifying just-written content (e.g. a callout you just inserted), `fs read` the page rather than searching for it.
- **No filesystem path manipulation.** `fs replace` and `fs write --overwrite` cover every body edit; `block set-attrs` covers every attribute edit; `fs mv` covers every relocation.
