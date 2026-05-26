---
name: daily-update
description: >
  Run the daily wiki maintenance cycle: check all source freshness, update the index, and regenerate /<SIYUAN_NOTEBOOK_NAME>/hot.
  Use this skill when the user says "/daily-update", "run the daily update", "update everything", "morning sync",
  "refresh the wiki index", or when triggered by the launchd cron at 9 AM. Also use to set up or verify the
  cron + terminal notification infrastructure for the first time ("set up the daily cron", "install the
  terminal notification", "how do I get the morning reminder?").
---

# Daily Update — Wiki Maintenance Cycle

You run a lightweight maintenance pass over the wiki: check source freshness, refresh the index, update /<SIYUAN_NOTEBOOK_NAME>/hot, and write the state file that the terminal notification reads.

## Before You Start

1. **Resolve config + preflight** — follow the Config Resolution Protocol in `llm-wiki/SKILL.md` (walk up CWD for `.env` → `~/.siyuan-wiki/config` → prompt setup). This gives `SIYUAN_NOTEBOOK_ID` (used for `--notebook` and `query_sql ... WHERE box=`), `SIYUAN_NOTEBOOK_NAME` (used for `fs *` paths), and `SIYUAN_WIKI_REPO` (where this fork is cloned, used to invoke other skills) and the various `<TOOL>_HISTORY_PATH` env vars consumed by ingest skills.
2. Run `siyuan-sisyphus --version` and `siyuan-sisyphus notebook get-permissions --notebook "<SIYUAN_NOTEBOOK_ID>"`. This is a write-class skill — halt unless permission is `rwd`. Do NOT silently fall back to filesystem writes.
3. **Notebook-scoped state dir** — all runtime state (cron stamps, last-run markers, freshness reports) lives keyed by the notebook id, not globally:

   ```bash
   STATE_DIR="$HOME/.siyuan-wiki/state/<SIYUAN_NOTEBOOK_ID>"
   mkdir -p "$STATE_DIR"
   ```

   The id is already a stable, collision-free key — no md5 derivation needed.
4. Read `/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest` via `fs read` and parse the JSON body (strip the ` ```json … ``` ` fence).


## Modes

### Run Mode (default — triggered by cron or `/daily-update`)

Execute the maintenance cycle:

**Step 1: Source freshness check**

Compare each source in `/<SIYUAN_NOTEBOOK_NAME>/_meta/manifest` against its file's modification time. Classify as:
- **Fresh** — `mtime ≤ ingested_at`
- **Stale** — `mtime > ingested_at` (new content exists, not yet ingested)
- **Missing** — source file no longer exists

**Step 2: Index refresh**

Read `/<SIYUAN_NOTEBOOK_NAME>/index`. If any pages in the notebook are missing from the index (or vice versa), update the index. Use `find $SIYUAN_NOTEBOOK_NAME -name "*.md" -not -path "*/_*"` to enumerate vault pages, then reconcile against the index.

**Step 3: /<SIYUAN_NOTEBOOK_NAME>/hot update**

Read `/<SIYUAN_NOTEBOOK_NAME>/hot`. If it's >48h old based on its `updated:` frontmatter, regenerate it: read the 10 most recently modified wiki pages and write a fresh ~500-word semantic snapshot of what the wiki covers. This keeps the next session's context warm without a full vault crawl.

**Step 4: Write state**

Write to the notebook-scoped `$STATE_DIR` derived in "Before You Start":

```bash
date +%s > "$STATE_DIR/.last_update"
echo "<stale_count>" > "$STATE_DIR/.pending_delta"
echo "$SIYUAN_NOTEBOOK_NAME" > "$STATE_DIR/.vault_path"
```

**Step 5: Spawn impl-validator**

After the cycle, spawn `impl-validator` as a subagent:

```
impl-validator check:
  goal: "Daily wiki maintenance — index reconciled, /<SIYUAN_NOTEBOOK_NAME>/hot refreshed, state file written"
  artifacts:
    - /<SIYUAN_NOTEBOOK_NAME>/index
    - /<SIYUAN_NOTEBOOK_NAME>/hot
    - $STATE_DIR/.last_update
    - $STATE_DIR/.pending_delta
  checks:
    - Does .last_update contain a recent Unix timestamp (within the last 60 seconds)?
    - Does .pending_delta contain a non-negative integer?
    - Does /<SIYUAN_NOTEBOOK_NAME>/hot have an updated: frontmatter field set to today?
    - Does /<SIYUAN_NOTEBOOK_NAME>/index list at least as many pages as exist in the notebook?
```

Apply any FAILs before logging.

**Step 6: Log**

Append one line to the cached `/log` doc id:

```
siyuan-sisyphus block append \
  --parent-id <log-doc-id> \
  --data-type markdown \
  --data "- [<ISO-8601>] DAILY-UPDATE fresh=N stale=N missing=N index_added=N hot_refreshed=true|false"
```

**Step 7: Report to user**

```
## Daily Wiki Update

- Sources: N fresh · N stale · N missing
- Index: N pages (N added, N removed)
- /<SIYUAN_NOTEBOOK_NAME>/hot: refreshed / up to date

Stale sources (run to sync):
  /wiki-history-ingest claude   — N sessions since last ingest
  /wiki-history-ingest codex    — N sessions since last ingest
```

### Setup Mode (triggered by "set up the daily cron" or "install terminal notification")

Walk the user through first-time setup:

**Step 1: Verify script exists**

Check that `$SIYUAN_WIKI_REPO/scripts/daily-update.sh` exists and is executable. If not, point the user to it.

**Step 2: Install the daily scheduler**

Detect the OS and pick the right scheduler:

```bash
case "$(uname -s)" in
  Darwin)  SCHEDULER=launchd ;;
  Linux)
    if command -v systemctl >/dev/null && systemctl --user status >/dev/null 2>&1; then
      SCHEDULER=systemd
    else
      SCHEDULER=cron
    fi ;;
  *)       SCHEDULER=cron ;;
esac
```

**On macOS (launchd):**

Render the LaunchAgent plist inline and load it. There is no template file in the repo — the plist is generated on the fly so that `$SIYUAN_WIKI_REPO`, `$HOME`, and the log paths bake in correctly without a sed pass.

```bash
PLIST="$HOME/Library/LaunchAgents/com.siyuan-wiki.daily-update.plist"
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/.siyuan-wiki/state"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.siyuan-wiki.daily-update</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$SIYUAN_WIKI_REPO/scripts/daily-update.sh</string>
  </array>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key><integer>9</integer>
    <key>Minute</key><integer>0</integer>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>$HOME/.siyuan-wiki/state/daily-update.log</string>
  <key>StandardErrorPath</key><string>$HOME/.siyuan-wiki/state/daily-update.err</string>
</dict>
</plist>
EOF
launchctl unload "$PLIST" 2>/dev/null || true
launchctl load "$PLIST"
```

`RunAtLoad` is `true` so the first install (or any subsequent reload) refreshes state immediately without waiting until the next 09:00.

**On Linux with systemd (user instance):**

```bash
mkdir -p "$HOME/.config/systemd/user"
cat > "$HOME/.config/systemd/user/siyuan-wiki-daily.service" <<EOF
[Unit]
Description=siyuan-wiki daily freshness check

[Service]
Type=oneshot
ExecStart=/bin/bash $SIYUAN_WIKI_REPO/scripts/daily-update.sh
StandardOutput=append:/tmp/siyuan-wiki-daily.log
StandardError=append:/tmp/siyuan-wiki-daily.err
EOF

cat > "$HOME/.config/systemd/user/siyuan-wiki-daily.timer" <<EOF
[Unit]
Description=Run siyuan-wiki daily freshness check at 09:00

[Timer]
OnCalendar=*-*-* 09:00:00
Persistent=true

[Install]
WantedBy=timers.target
EOF

systemctl --user daemon-reload
systemctl --user enable --now siyuan-wiki-daily.timer
```

`Persistent=true` causes the timer to fire immediately if the laptop was off at 09:00.

**On Linux without systemd, or as a simpler fallback (cron):**

```bash
( crontab -l 2>/dev/null | grep -v 'siyuan-wiki/scripts/daily-update.sh' ; \
  echo "0 9 * * * /bin/bash $SIYUAN_WIKI_REPO/scripts/daily-update.sh >> /tmp/siyuan-wiki-daily.log 2>&1 # siyuan-wiki" ) \
  | crontab -
```

If the user's environment has neither systemd nor cron (rare — e.g. a shared headless container), fall back to running the script from a shell-rc hook on first terminal of the day; the state file's `mtime` gates re-execution.

**Step 3: Install terminal notification (optional)**

Ask the user: "Do you want a terminal reminder when your wiki is stale? (y/n)" — skip this step if they say no, or if the environment is headless/VPS.

If yes, detect the user's shell and target the right rc file:

```bash
SHELL_NAME=$(basename "$SHELL")   # zsh, bash, fish, etc.
case "$SHELL_NAME" in
  zsh)  RC_FILE="$HOME/.zshrc" ;;
  bash) RC_FILE="$HOME/.bashrc" ;;
  *)    echo "Shell '$SHELL_NAME' not auto-detected. Add the source line manually to your shell rc file." ; return ;;
esac
```

Check if `wiki-notify.sh` is already sourced in that rc file. If not, append:

```bash
echo "" >> "$RC_FILE"
echo "# siyuan-wiki terminal notification" >> "$RC_FILE"
echo "source $SIYUAN_WIKI_REPO/scripts/wiki-notify.sh" >> "$RC_FILE"
```

For Fish shell, source syntax is different — provide the manual instruction:
```fish
# Add to ~/.config/fish/config.fish:
bass source $SIYUAN_WIKI_REPO/scripts/wiki-notify.sh
# (requires bass plugin, or copy the logic natively)
```

**Step 4: Run the script once**

```bash
bash "$SIYUAN_WIKI_REPO/scripts/daily-update.sh"
```

This initializes `$STATE_DIR/.last_update` so the terminal notification works immediately.

**Step 5: Confirm**

Tell the user:
- The scheduler (launchd / systemd timer / cron) runs daily at 09:00; missed runs catch up on next boot (launchd `RunAtLoad`-style fallback applies to systemd via `Persistent=true`)
- Terminal notifications appear when the wiki is >20 hours stale
- State is stored in `~/.siyuan-wiki/state/<vault-id>/` — supports multiple vaults independently
- They can run `/daily-update` anytime to force a sync
- Logs go to `/tmp/siyuan-wiki-daily.log`
