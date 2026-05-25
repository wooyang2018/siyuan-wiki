---
name: wiki-switch
description: >
  Switch between multiple SiYuan-backed wiki notebook profiles. Use this skill when the user says
  "/wiki-switch NAME", "switch to my work wiki", "switch notebook", "change wiki", "which wiki am I on",
  "list my wikis", "show my notebooks", "create a new notebook config", or "add a new wiki profile".
  The skill manages named config files at ~/.siyuan-wiki/config.NAME and activates one by
  symlinking it to ~/.siyuan-wiki/config. Each profile pins one SiYuan notebook (by id + name).
---

# Wiki Switch — Manage Multiple Notebook Profiles

Each profile is a complete config file at `~/.siyuan-wiki/config.<name>`. The active profile is whichever file `~/.siyuan-wiki/config` symlinks to. Switching profiles means re-pointing that symlink — it changes which `SIYUAN_NOTEBOOK_ID` + `SIYUAN_NOTEBOOK_NAME` cross-project skills (`wiki-update` / `wiki-query` / `memory-bridge` / etc.) resolve when they fall back to the global config.

A profile config holds:
- `SIYUAN_NOTEBOOK_ID` (immutable id like `20241205084226-rl6jd3a`) — the only unambiguous notebook key
- `SIYUAN_NOTEBOOK_NAME` (human label) — used for `fs *` workspace paths and display
- `SIYUAN_WIKI_REPO` — where this fork is cloned
- optional per-profile `SIYUAN_PROFILE` (a `siyuan-sisyphus` profile name; useful when each notebook lives in a different SiYuan workspace with its own API key)
- optional per-profile `SIYUAN_SOURCES_DIR`, `WIKI_TOKEN_WARN_THRESHOLD`, `WIKI_STAGED_WRITES`, etc.

## Dispatch

Parse the invocation and route to the right section:

| Invocation | Action |
|---|---|
| `/wiki-switch <name>` | → **Switch** |
| `/wiki-switch list` | → **List** |
| `/wiki-switch show [name]` | → **Show** |
| `/wiki-switch new <name>` | → **New** |
| `/wiki-switch` (no args) | → **List** (treat as list) |

---

## Switch (default action)

Activate a named profile.

1. Verify `~/.siyuan-wiki/config.<name>` exists. If not, tell the user the profile doesn't exist and list what's available (run **List**).
2. Re-point the symlink:

   ```bash
   ln -sf ~/.siyuan-wiki/config.<name> ~/.siyuan-wiki/config
   ```

3. Read `SIYUAN_NOTEBOOK_ID` and `SIYUAN_NOTEBOOK_NAME` from the newly active config (both must be present — abort with a clear error if either is missing or empty; the profile is malformed and should be repaired via `/wiki-switch new` or by running `setup.sh` inside the cloned repo).
4. Run a quick sanity check that the notebook still exists and is reachable:

   ```bash
   siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"
   ```

   If this fails, surface the CLI error verbatim. The most common causes are: (a) the user is pointed at a `siyuan-sisyphus` profile whose API can't see this notebook (fix: set `SIYUAN_PROFILE` in this config file), or (b) the notebook id was deleted in SiYuan UI (fix: edit the config or recreate the notebook).
5. Confirm to the user:

   ```
   Switched to profile: <name>
   Notebook id:         <SIYUAN_NOTEBOOK_ID>
   Notebook name:       <SIYUAN_NOTEBOOK_NAME>
   Permission:          <rwd | rw | r>
   ```

   If permission is `rw` or `r`, also note which skills will halt (write-class skills require `rwd`).

---

## List

Show all registered profiles and which is active.

1. Find all files matching `~/.siyuan-wiki/config.*` (exclude `config` itself — that's the symlink).
2. Resolve the current symlink target: `readlink ~/.siyuan-wiki/config`
3. For each config file, read the first non-empty comment line (`#` prefix) as a human description. Fall back to the file's suffix as the label if no comment exists. Also extract `SIYUAN_NOTEBOOK_NAME` for display.
4. Display:

   ```
   Profiles:
     personal   My personal research wiki   (notebook: 模型代理)        ← active
     work       Work projects wiki          (notebook: work-knowledge)
   ```

   Mark the active one with `← active`. If the symlink is broken or `config` doesn't exist, show `(none active)`.

---

## Show

Print the full config for a profile.

- If a name is given, read `~/.siyuan-wiki/config.<name>`.
- If no name given, read `~/.siyuan-wiki/config` (the active profile).
- If the file doesn't exist, tell the user and list what's available.
- Print the file contents verbatim, with two redactions:
  - Any line containing `API_KEY`, `SECRET`, or `TOKEN` — show `***` instead of the value.
  - Treat `SIYUAN_NOTEBOOK_ID` as non-secret — it's a public id local to the user's SiYuan instance.

---

## New

Scaffold a new profile from the active config as a template.

1. Check `~/.siyuan-wiki/config.<name>` doesn't already exist. Abort if it does.
2. Copy the active config:

   ```bash
   cp ~/.siyuan-wiki/config ~/.siyuan-wiki/config.<name>
   ```

3. Read the copied config. Config files use `# --- Section name ---` comment headers to group fields. Treat sections as follows:
   - Fields in sections labeled "Notebook-specific", "Notebook", "Paths", or similar → ask the user for new values. **Both `SIYUAN_NOTEBOOK_ID` and `SIYUAN_NOTEBOOK_NAME` must be re-asked** — the new profile points at a different notebook.
   - Fields in sections labeled "Notebook-independent", "Global", "Shared" → keep as-is.
   - Fields in sections labeled "Secrets" → ask whether the new profile uses the same credentials. If different, prompt for fresh values.
   - If there are no section headers, present all fields and let the user decide.
4. To resolve the new notebook id:
   - Ask the user for the **name** of the target notebook.
   - Run `siyuan-sisyphus notebook list --json` and parse it. Filter by exact name match.
   - If exactly one match, write its id into `SIYUAN_NOTEBOOK_ID` and the name into `SIYUAN_NOTEBOOK_NAME`.
   - If multiple matches (same name reused), surface the duplicates with their ids and ask the user to pick one.
   - If no match, ask whether to create the notebook now via `siyuan-sisyphus notebook create --name "<name>"`. On yes, capture the returned id and write both vars.
5. Write the updated values into `~/.siyuan-wiki/config.<name>`.
6. Update the top comment line to describe the new profile (e.g., `# SiYuan-backed wiki — <name> profile`).
7. Confirm:

   ```
   Created: ~/.siyuan-wiki/config.<name>
   Notebook id:   <SIYUAN_NOTEBOOK_ID>
   Notebook name: <SIYUAN_NOTEBOOK_NAME>

   Run `/wiki-switch <name>` to activate it, then run `wiki-setup` (inside an agent) to initialise
   the notebook structure (categories, /index, /log, /hot, /_meta/manifest).
   ```

   Do not switch automatically — let the user decide when to activate.
