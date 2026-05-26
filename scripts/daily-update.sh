#!/usr/bin/env bash
set -euo pipefail

# Daily wiki freshness check — invoked by launchd / systemd / cron / manual run.
#
# Reads /<notebook>/_meta/manifest from SiYuan via siyuan-sisyphus, compares
# each registered source's mtime against manifest._meta.last_ingest_at, and
# writes notebook-scoped state files that wiki-notify.sh prints on terminal
# open.
#
# Config resolution order (mirrors llm-wiki/SKILL.md §16):
#   1. Walk up from CWD looking for .env with SIYUAN_NOTEBOOK_ID
#   2. Fall back to ~/.siyuan-wiki/config
#   3. Exit with error if neither found

_find_config() {
  local dir="$PWD"
  while [[ "$dir" != "$HOME" && "$dir" != "/" ]]; do
    if [[ -f "$dir/.env" ]] && grep -q "SIYUAN_NOTEBOOK_ID" "$dir/.env" 2>/dev/null; then
      echo "$dir/.env"
      return
    fi
    dir="$(dirname "$dir")"
  done
  if [[ -f "$HOME/.siyuan-wiki/config" ]]; then
    echo "$HOME/.siyuan-wiki/config"
    return
  fi
  echo ""
}

CONFIG_FILE="$(_find_config)"

if [[ -z "$CONFIG_FILE" ]]; then
  echo "[wiki-daily] No config found. Run wiki-setup to initialize your wiki." >&2
  exit 1
fi

# shellcheck source=/dev/null
source "$CONFIG_FILE"

if [[ -z "${SIYUAN_NOTEBOOK_ID:-}" || -z "${SIYUAN_NOTEBOOK_NAME:-}" ]]; then
  echo "[wiki-daily] SIYUAN_NOTEBOOK_ID and SIYUAN_NOTEBOOK_NAME must both be set in $CONFIG_FILE — skipping" >&2
  exit 1
fi

if ! command -v siyuan-sisyphus >/dev/null 2>&1; then
  echo "[wiki-daily] siyuan-sisyphus not on PATH — skipping" >&2
  exit 1
fi

# Notebook-scoped state dir, keyed by notebook id (stable across renames).
STATE_DIR="$HOME/.siyuan-wiki/state/$SIYUAN_NOTEBOOK_ID"
mkdir -p "$STATE_DIR"

# Record human-readable notebook name so wiki-notify.sh can display it.
echo "$SIYUAN_NOTEBOOK_NAME" > "$STATE_DIR/.vault_path"

# Pull the manifest body from SiYuan as raw JSON envelope.
# `fs read --json` returns {"path": "...", "content": "<full-markdown>"} with
# no pagination, regardless of body length.
MANIFEST_JSON=$(siyuan-sisyphus fs read --path "/$SIYUAN_NOTEBOOK_NAME/_meta/manifest" --json 2>/dev/null || true)

if [[ -z "$MANIFEST_JSON" ]]; then
  echo "[wiki-daily] Could not read /$SIYUAN_NOTEBOOK_NAME/_meta/manifest. Has wiki-setup been run?" >&2
  echo "$(date +%s)" > "$STATE_DIR/.last_update"
  echo "0" > "$STATE_DIR/.pending_delta"
  exit 0
fi

stale_count=$(
  MANIFEST_JSON="$MANIFEST_JSON" \
  SIYUAN_SOURCES_DIR="${SIYUAN_SOURCES_DIR:-}" \
  python3 - <<'PYEOF'
import json, os, re, sys
from datetime import datetime, timezone

envelope_raw = os.environ.get("MANIFEST_JSON", "")
sources_dir = os.environ.get("SIYUAN_SOURCES_DIR", "") or ""

# 1. Unwrap the fs-read envelope -> document body markdown.
try:
    envelope = json.loads(envelope_raw)
    body = envelope.get("content", "")
except Exception:
    print(0)
    sys.exit()

# 2. Locate the first ```json … ``` fence inside the body. The manifest is
#    written as a fenced JSON block by wiki-setup / wiki-ingest.
m = re.search(r"```json\s*\n(.*?)\n```", body, re.DOTALL)
if not m:
    print(0)
    sys.exit()

try:
    manifest = json.loads(m.group(1))
except Exception:
    print(0)
    sys.exit()

# 3. last_ingest_at lives under _meta in the SiYuan-era manifest.
meta = manifest.get("_meta") or {}
last_ingest_str = meta.get("last_ingest_at") or manifest.get("last_updated") or ""
if not last_ingest_str:
    print(0)
    sys.exit()

try:
    last_ingest = datetime.fromisoformat(last_ingest_str.replace("Z", "+00:00"))
    if last_ingest.tzinfo is None:
        last_ingest = last_ingest.replace(tzinfo=timezone.utc)
except Exception:
    print(0)
    sys.exit()

# 4. Resolve each source path. Manifest keys may be absolute, or relative to
#    SIYUAN_SOURCES_DIR's parent, or relative to $HOME, or relative to PWD.
def resolve(src):
    candidates = []
    expanded = os.path.expanduser(src)
    if os.path.isabs(expanded):
        candidates.append(expanded)
    else:
        if sources_dir:
            sd = os.path.expanduser(sources_dir.rstrip("/"))
            candidates.append(os.path.join(os.path.dirname(sd), expanded))
            candidates.append(os.path.join(sd, expanded))
        candidates.append(os.path.join(os.path.expanduser("~"), expanded))
        candidates.append(os.path.abspath(expanded))
    for c in candidates:
        if os.path.exists(c):
            return c
    return None

stale = 0
for path, _meta in (manifest.get("sources") or {}).items():
    resolved = resolve(path)
    if not resolved:
        continue
    mtime = datetime.fromtimestamp(os.path.getmtime(resolved), tz=timezone.utc)
    if mtime > last_ingest:
        stale += 1

print(stale)
PYEOF
)

# Write notebook-scoped state.
NOW=$(date +%s)
echo "$NOW" > "$STATE_DIR/.last_update"
echo "$stale_count" > "$STATE_DIR/.pending_delta"

if [[ "$stale_count" -gt 0 ]]; then
  echo "[wiki-daily] $stale_count source(s) have new content since last ingest. State: $STATE_DIR"
else
  echo "[wiki-daily] Wiki is up to date. State: $STATE_DIR"
fi
