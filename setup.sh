#!/bin/bash
#
# siyuan-wiki setup — configures skill discovery for all supported AI agents.
#
# Usage: bash setup.sh
#
# What it does:
#   1. Preflight: verify siyuan-sisyphus is installed and the API is reachable
#   2. Creates .env from .env.example (if not present)
#   3. Prompts for SIYUAN_NOTEBOOK_NAME if not set; verifies the notebook
#      exists (offers to create it on demand) and has rwd permissions
#   4. Writes ~/.siyuan-wiki/config so skills work from any project
#   5. Symlinks .skills/* into each agent's expected skills directory:
#      Project-local:
#        - .claude/skills/        (Claude Code)
#        - .cursor/skills/        (Cursor)
#        - .windsurf/skills/      (Windsurf)
#        - .agents/skills/        (AGENTS.md-aware agents, generic)
#        - .kiro/skills/          (Kiro IDE/CLI)
#      Global:
#        - ~/.claude/skills/      (Claude Code, portable skills only)
#        - ~/.gemini/skills/      (Gemini CLI)
#        - ~/.codex/skills/       (Codex)
#        - ~/.hermes/skills/      (Hermes)
#        - ~/.openclaw/skills/    (OpenClaw)
#        - ~/.copilot/skills/     (GitHub Copilot CLI)
#        - ~/.trae/skills/        (Trae)
#        - ~/.trae-cn/skills/     (Trae CN)
#        - ~/.kiro/skills/        (Kiro CLI)
#        - ~/.agents/skills/      (OpenCode, Aider, Factory Droid, generic)
#   6. Bootstraps AGENTS.md aliases (CLAUDE.md, GEMINI.md, .hermes.md)
#   7. Prints a summary of what's ready
#
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SKILLS_DIR="$SCRIPT_DIR/.skills"

# install_skills <target_dir> <label> [relative|absolute] [skill-subset...]
# "relative" requires target_dir under $SCRIPT_DIR and emits ../-prefixed
# targets matching the committed symlinks. Extra args restrict the install
# to a named subset of skills (e.g. portable-only into ~/.claude/skills).
install_skills() {
  local target_dir="$1"
  local label="$2"
  local mode="${3:-absolute}"
  shift 3 || shift $#
  local subset=("$@")  # empty = install all

  case "$mode" in
    relative|absolute) ;;
    *) echo "install_skills: bad mode '$mode' (want relative|absolute)" >&2; exit 1 ;;
  esac

  local rel_prefix=""
  if [ "$mode" = "relative" ]; then
    # Strip $SCRIPT_DIR prefix; if it doesn't match, target is outside the
    # repo and "relative" isn't meaningful — bail rather than emit a wrong link.
    local rel="${target_dir#"$SCRIPT_DIR"/}"
    if [ "$rel" = "$target_dir" ]; then
      echo "install_skills: relative mode requires target under \$SCRIPT_DIR ($target_dir)" >&2
      exit 1
    fi
    # One ../ per path component in $rel; e.g. .claude/skills → 2 components → ../../
    local slashes="${rel//[^\/]/}"
    local depth=$(( ${#slashes} + 1 )) i
    for (( i=0; i<depth; i++ )); do rel_prefix="../$rel_prefix"; done
  fi

  mkdir -p "$target_dir"
  for skill in "$SKILLS_DIR"/*/; do
    local skill_name link_path link_target
    skill_name="$(basename "$skill")"
    if [ ${#subset[@]} -gt 0 ]; then
      local match=0 want
      for want in "${subset[@]}"; do [ "$want" = "$skill_name" ] && match=1 && break; done
      [ "$match" = 1 ] || continue
    fi
    link_path="$target_dir/$skill_name"
    if [ "$mode" = "relative" ]; then
      link_target="${rel_prefix}.skills/$skill_name"
    else
      link_target="${skill%/}"
    fi
    if [ -L "$link_path" ]; then
      rm "$link_path"
    elif [ -d "$link_path" ]; then
      echo "⚠️   $link_path is a real directory, skipping symlink"
      continue
    elif [ -f "$link_path" ]; then
      # Git on Windows without core.symlinks=true writes committed symlinks
      # as regular files containing the target path. Replace with a real symlink.
      rm "$link_path"
    fi
    ln -s "$link_target" "$link_path"
    # Sanity check: every skill ships a SKILL.md, so a working symlink resolves it.
    [ -e "$link_path/SKILL.md" ] || { echo "install_skills: broken link $link_path → $link_target" >&2; exit 1; }
  done
  echo "✅  Installed skills → $label"
}

echo ""
echo "╔══════════════════════════════════════════════════╗"
echo "║         siyuan-wiki — Agent Setup                ║"
echo "╚══════════════════════════════════════════════════╝"
echo ""

# ── Step 0: SiYuan preflight ──────────────────────────────────
# All write-class skills depend on siyuan-sisyphus being installed and the
# SiYuan API being reachable. Fail loudly here so misconfigurations don't
# surface inside a half-completed ingest.
echo "── SiYuan preflight ──"
if ! command -v siyuan-sisyphus >/dev/null 2>&1; then
  echo "❌  siyuan-sisyphus not found in PATH."
  echo "    Install it first; see your siyuan-sisyphus skill's references/system-config.md."
  exit 1
fi
SISYPHUS_VER=$(siyuan-sisyphus --version 2>&1 || true)
echo "    siyuan-sisyphus: $SISYPHUS_VER"
if ! NB_LIST=$(siyuan-sisyphus notebook list --json 2>&1); then
  echo "❌  'siyuan-sisyphus notebook list --json' failed:"
  echo "$NB_LIST"
  echo "    Check the SiYuan API is running and your siyuan-sisyphus profile is correct."
  exit 1
fi
echo "✅  SiYuan API reachable"
echo ""

# ── Step 1: .env ──────────────────────────────────────────────
if [ ! -f "$SCRIPT_DIR/.env" ]; then
  cp "$SCRIPT_DIR/.env.example" "$SCRIPT_DIR/.env"
  echo "✅  Created .env from .env.example"
else
  echo "✅  .env already exists"
fi

# ── Step 1b: ~/.siyuan-wiki/config + notebook id resolution ────────
# Resolve SIYUAN_NOTEBOOK_NAME → SIYUAN_NOTEBOOK_ID by parsing the
# `notebook list --json` output. Two notebooks can share a name; if so,
# we surface the collision and ask the user to pick one. The id is
# what every CLI command other than `fs *` uses; the name only feeds
# `fs *` workspace paths.
GLOBAL_CONFIG_DIR="$HOME/.siyuan-wiki"
GLOBAL_CONFIG="$GLOBAL_CONFIG_DIR/config"
mkdir -p "$GLOBAL_CONFIG_DIR"

# Read existing values from .env
NOTEBOOK_NAME=""
NOTEBOOK_ID=""
if [ -f "$SCRIPT_DIR/.env" ]; then
  NOTEBOOK_NAME=$(grep -E '^SIYUAN_NOTEBOOK_NAME=' "$SCRIPT_DIR/.env" | head -1 | cut -d'=' -f2- | sed 's/^"//;s/"$//')
  NOTEBOOK_ID=$(grep -E '^SIYUAN_NOTEBOOK_ID=' "$SCRIPT_DIR/.env" | head -1 | cut -d'=' -f2- | sed 's/^"//;s/"$//')
fi

# Prompt for the name if missing or placeholder
if [ -z "$NOTEBOOK_NAME" ] || [ "$NOTEBOOK_NAME" = "/path/to/your/vault" ] || [ "$NOTEBOOK_NAME" = "your-notebook-name" ]; then
  echo ""
  echo "  Available notebooks (id · name):"
  echo "$NB_LIST" | python3 -c 'import sys,json
try:
    d = json.load(sys.stdin)
    for n in d:
        marker = " (closed)" if n.get("closed") else ""
        nid = n.get("id", "?")
        nname = n.get("name", "?")
        print("    " + nid + " · " + nname + marker)
except Exception as e:
    print("    <parse failed: " + str(e) + ">")
' 2>&1 | head -30
  echo ""
  read -p "  Which SiYuan notebook should host the wiki? (name): " NOTEBOOK_NAME || true
  NOTEBOOK_ID=""  # force re-resolution below
fi

# Resolve id from name (always; we don't trust a stale id in .env if name changed)
if [ -n "$NOTEBOOK_NAME" ]; then
  RESOLVED=$(echo "$NB_LIST" | NB_NAME="$NOTEBOOK_NAME" python3 -c 'import sys,json,os
try:
    d = json.load(sys.stdin)
    target = os.environ["NB_NAME"]
    matches = [n for n in d if n.get("name") == target]
    if not matches:
        print("NOT_FOUND")
    elif len(matches) > 1:
        print("DUPLICATE")
        for n in matches:
            print("  " + n.get("id", "?") + "  closed=" + str(n.get("closed", False)))
    else:
        print("OK " + matches[0].get("id", ""))
except Exception as e:
    print("PARSE_ERROR " + str(e))
' 2>&1)

  case "$(echo "$RESOLVED" | head -1)" in
    OK*)
      NOTEBOOK_ID=$(echo "$RESOLVED" | head -1 | cut -d' ' -f2)
      echo "✅  Notebook '$NOTEBOOK_NAME' → id $NOTEBOOK_ID"
      ;;
    NOT_FOUND)
      NOTEBOOK_ID=""
      echo "⚠️   Notebook '$NOTEBOOK_NAME' not found in the current notebook list."
      echo "    Run 'wiki-setup' inside an agent — it will create the notebook for you,"
      echo "    re-run this setup.sh afterwards to capture the new id."
      ;;
    DUPLICATE)
      echo "❌  Multiple notebooks share the name '$NOTEBOOK_NAME':"
      echo "$RESOLVED" | tail -n +2
      echo ""
      echo "    Pick the id you want and paste it below; setup.sh writes it to .env"
      echo "    so subsequent runs are unambiguous. Rename one of the duplicates in"
      echo "    SiYuan UI if you want to avoid this in the future."
      read -p "  Notebook id to use: " NOTEBOOK_ID || true
      ;;
    *)
      echo "❌  Could not parse 'notebook list --json' output: $RESOLVED"
      exit 1
      ;;
  esac

  # Persist both into .env
  ESCAPED_NAME=$(printf '%s\n' "$NOTEBOOK_NAME" | sed -e 's/[\/&]/\\&/g' -e 's/"/\\"/g')
  ESCAPED_ID=$(printf '%s\n' "$NOTEBOOK_ID" | sed -e 's/[\/&]/\\&/g' -e 's/"/\\"/g')
  if grep -qE '^SIYUAN_NOTEBOOK_NAME=' "$SCRIPT_DIR/.env"; then
    sed -i.bak "s|^SIYUAN_NOTEBOOK_NAME=.*|SIYUAN_NOTEBOOK_NAME=\"$ESCAPED_NAME\"|" "$SCRIPT_DIR/.env"
  else
    echo "SIYUAN_NOTEBOOK_NAME=\"$ESCAPED_NAME\"" >> "$SCRIPT_DIR/.env"
  fi
  if grep -qE '^SIYUAN_NOTEBOOK_ID=' "$SCRIPT_DIR/.env"; then
    sed -i.bak "s|^SIYUAN_NOTEBOOK_ID=.*|SIYUAN_NOTEBOOK_ID=\"$ESCAPED_ID\"|" "$SCRIPT_DIR/.env"
  else
    echo "SIYUAN_NOTEBOOK_ID=\"$ESCAPED_ID\"" >> "$SCRIPT_DIR/.env"
  fi
  rm -f "$SCRIPT_DIR/.env.bak"

  # Permission check (non-fatal warning here; write-class skills will error)
  if [ -n "$NOTEBOOK_ID" ]; then
    PERM_OUT=$(siyuan-sisyphus notebook get-permissions --notebook "$NOTEBOOK_ID" 2>&1 || true)
    PERM=$(echo "$PERM_OUT" | grep -E '^\s*Permission:' | head -1 | awk '{print $NF}')
    if [ -n "$PERM" ]; then
      case "$PERM" in
        rwd) echo "✅  Notebook permission: $PERM (write-class skills enabled)";;
        rw)  echo "⚠️   Notebook permission: $PERM (no delete; write-class skills using fs rm/fs mv will halt)";;
        r)   echo "⚠️   Notebook permission: $PERM (read-only; only wiki-query / wiki-status will work)";;
        *)   echo "⚠️   Notebook permission: $PERM (unrecognized)";;
      esac
    fi
  fi
fi

# Write global config (both id and name; SIYUAN_WIKI_REPO points back here)
cat > "$GLOBAL_CONFIG" <<EOF
SIYUAN_NOTEBOOK_ID="$NOTEBOOK_ID"
SIYUAN_NOTEBOOK_NAME="$NOTEBOOK_NAME"
SIYUAN_WIKI_REPO="$SCRIPT_DIR"
EOF
echo "✅  Global config written to ~/.siyuan-wiki/config"

# ── Step 1c: Bootstrap symlinks ──────────────────────────────
# .hermes.md → AGENTS.md  (Hermes resolves .hermes.md before AGENTS.md;
# a symlink keeps a single source of truth)
HERMES_BOOTSTRAP="$SCRIPT_DIR/.hermes.md"
if [ -L "$HERMES_BOOTSTRAP" ]; then
  rm "$HERMES_BOOTSTRAP"
elif [ -f "$HERMES_BOOTSTRAP" ]; then
  echo "⚠️   .hermes.md is a regular file, replacing with symlink"
  rm "$HERMES_BOOTSTRAP"
fi
ln -s AGENTS.md "$HERMES_BOOTSTRAP"
echo "✅  .hermes.md → AGENTS.md"

# ── Step 2: Symlink skills into agent directories ─────────────
# Project-local skill dirs. Each of these is where the matching agent looks
# for skills scoped to this repo.
AGENT_DIRS=(
  ".claude/skills"
  ".cursor/skills"
  ".windsurf/skills"
  ".agents/skills"
  ".pi/skills"         # Pi coding agent
  ".kiro/skills"        # Kiro IDE/CLI (paired with .kiro/steering/siyuan-wiki.md)
)

for agent_dir in "${AGENT_DIRS[@]}"; do
  install_skills "$SCRIPT_DIR/$agent_dir" "$agent_dir/" relative
done

# ── Step 3: Install global skills ────────────────────────────
# ~/.claude/skills gets only the two portable skills (usable from any project).
install_skills "$HOME/.claude/skills" "~/.claude/skills/ (wiki-update, wiki-query)" absolute wiki-update wiki-query

# Steps 3b–3j: Install all skills for every supported agent.
install_skills "$HOME/.gemini/skills"             "~/.gemini/skills/ (Gemini CLI)"
install_skills "$HOME/.gemini/antigravity/skills" "~/.gemini/antigravity/skills/ (Antigravity, legacy)"
install_skills "$HOME/.codex/skills"              "~/.codex/skills/"
install_skills "$HOME/.hermes/skills"             "~/.hermes/skills/ (Hermes)"
install_skills "$HOME/.openclaw/skills"           "~/.openclaw/skills/ (OpenClaw managed)"
install_skills "$HOME/.copilot/skills"            "~/.copilot/skills/ (GitHub Copilot CLI)"
install_skills "$HOME/.trae/skills"               "~/.trae/skills/ (Trae)"
install_skills "$HOME/.trae-cn/skills"            "~/.trae-cn/skills/ (Trae CN)"
install_skills "$HOME/.kiro/skills"               "~/.kiro/skills/ (Kiro CLI)"
install_skills "$HOME/.pi/agent/skills"           "~/.pi/agent/skills/ (Pi)"
install_skills "$HOME/.agents/skills"             "~/.agents/skills/ (OpenCode, Aider, Droid, generic)"

# ── Step 4: Summary ──────────────────────────────────────────
SKILL_COUNT=$(echo "$SKILLS_DIR"/*/  | tr ' ' '\n' | grep -c /)

echo ""
echo "───────────────────────────────────────────────────"
echo " Setup complete!"
echo ""
echo " Backend:         SiYuan (via siyuan-sisyphus)"
echo " Notebook id:     ${NOTEBOOK_ID:-<unset — re-run after notebook is created>}"
echo " Notebook name:   ${NOTEBOOK_NAME:-<unset — set SIYUAN_NOTEBOOK_NAME in .env>}"
echo " Skills found:    $SKILL_COUNT"
echo " Agents ready:    Claude Code, Cursor, Windsurf, Gemini CLI, Antigravity,"
echo "                  Codex, Hermes, OpenClaw, OpenCode, Aider, Factory Droid,"
echo "                  Trae, Trae CN, Kiro, Pi, GitHub Copilot (CLI + VS Code Chat)"
echo ""
echo " Bootstrap files:"
echo "   CLAUDE.md                            → Claude Code"
echo "   GEMINI.md                            → Gemini / Antigravity"
echo "   AGENTS.md                            → Codex, OpenClaw, OpenCode, Aider, Droid, Trae, Hermes, Pi"
echo "   .hermes.md                           → Hermes (symlink → AGENTS.md)"
echo "   .cursor/rules/siyuan-wiki.mdc        → Cursor (alwaysApply)"
echo "   .windsurf/rules/siyuan-wiki.md       → Windsurf (always-on)"
echo "   .kiro/steering/siyuan-wiki.md        → Kiro (inclusion: always)"
echo "   .agent/rules/siyuan-wiki.md          → Google Antigravity (alwaysApply)"
echo "   .agent/workflows/siyuan-wiki.md      → Google Antigravity (slash commands)"
echo "   .github/copilot-instructions.md      → GitHub Copilot (VS Code Chat)"
echo ""
echo " Next steps:"
echo "   1. Open this project in your agent"
echo "   2. Say: \"Set up my wiki\""
echo ""
echo " From any other project:"
echo "   /wiki-update    → sync knowledge into your notebook"
echo "   /wiki-query     → ask questions against your wiki"
echo "───────────────────────────────────────────────────"
echo ""
