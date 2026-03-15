#!/bin/bash
set -euo pipefail

# ── MAI Full Installer ───────────────────────────────────────────────────────
#
# Single command that installs everything a new MAI client needs.
# Per-client wrappers download this to /tmp and run with </dev/tty
# so interactive steps (Homebrew password, gh auth) work properly.
#
# Client runs:  curl -fsSL <url>/simon | bash
# Wrapper does:  curl ... -o /tmp/mai-install.sh && bash /tmp/mai-install.sh <name> </dev/tty
#
# Prerequisites (client does manually before running this):
#   1. GitHub account created
#   2. Claude account created
#
# ─────────────────────────────────────────────────────────────────────────────

# --- Colors ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m'

# --- Helpers ---
info()    { echo -e "${BLUE}[info]${NC}  $1"; }
success() { echo -e "${GREEN}[ok]${NC}    $1"; }
warn()    { echo -e "${YELLOW}[warn]${NC}  $1"; }
fail()    { echo -e "${RED}[error]${NC} $1"; exit 1; }
dry()     { echo -e "${YELLOW}[dry-run]${NC} would: $1"; }

DRY_RUN=false
REPO_NAME=""
REPO_DIR="$HOME/.claude"

# Parse arguments
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    -*) fail "Unknown option: $arg" ;;
    *) [ -z "$REPO_NAME" ] && REPO_NAME="$arg" ;;
  esac
done

# --- Banner ---
echo ""
echo -e "${BOLD}  ╔════════════════════════════════╗${NC}"
echo -e "${BOLD}  ║     MAI — Full Installer       ║${NC}"
echo -e "${BOLD}  ╚════════════════════════════════╝${NC}"
echo ""

# --- Validate argument ---
if [ -z "$REPO_NAME" ]; then
  fail "Usage: bash mai-install.sh <name>\n\n  Example: bash mai-install.sh laura-o\n\n  Mike should have sent you the exact command to paste."
fi

info "Installing MAI as mai-core-${REPO_NAME}"
if $DRY_RUN; then
  echo -e "${YELLOW}  DRY RUN — nothing will be installed or changed${NC}"
fi
echo ""

# ── Step 1: Homebrew ─────────────────────────────────────────────────────────

info "Step 1/8: Checking for Homebrew..."
if command -v brew &>/dev/null; then
  success "Homebrew found"
else
  if $DRY_RUN; then
    dry "install Homebrew"
  else
    warn "Homebrew not found — installing..."
    echo ""
    echo -e "${YELLOW}  This will ask for your Mac password.${NC}"
    echo -e "${YELLOW}  Nothing appears on screen while you type — that's normal.${NC}"
    echo ""
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" || fail "Homebrew installation failed"

    # Add Homebrew to PATH for this session (Apple Silicon and Intel)
    if [ -f /opt/homebrew/bin/brew ]; then
      eval "$(/opt/homebrew/bin/brew shellenv)"
    elif [ -f /usr/local/bin/brew ]; then
      eval "$(/usr/local/bin/brew shellenv)"
    fi

    # Persist to shell profile
    ZSHRC="$HOME/.zshrc"
    touch "$ZSHRC"
    if [ -f /opt/homebrew/bin/brew ]; then
      if ! grep -qF '/opt/homebrew/bin/brew' "$ZSHRC"; then
        printf '\n# Homebrew\neval "$(/opt/homebrew/bin/brew shellenv)"\n' >> "$ZSHRC"
      fi
    fi

    if command -v brew &>/dev/null; then
      success "Homebrew installed"
    else
      fail "Homebrew installed but not found on PATH. Close this terminal, open a new one, and run this script again."
    fi
  fi
fi

# ── Step 2: GitHub CLI ───────────────────────────────────────────────────────

info "Step 2/8: Checking for GitHub CLI..."
if command -v gh &>/dev/null; then
  success "GitHub CLI found"
else
  if $DRY_RUN; then
    dry "brew install gh"
  else
    warn "GitHub CLI not found — installing..."
    brew install gh || fail "GitHub CLI installation failed"
    success "GitHub CLI installed"
  fi
fi

# ── Step 3: GitHub authentication ────────────────────────────────────────────

info "Step 3/8: Checking GitHub authentication..."
if gh auth status &>/dev/null 2>&1; then
  success "Already logged in to GitHub"
else
  if $DRY_RUN; then
    dry "gh auth login (interactive — opens browser)"
  else
    warn "Not logged in to GitHub — starting login..."
    echo ""
    echo -e "${BOLD}  ┌────────────────────────────────────────────────────┐${NC}"
    echo -e "${BOLD}  │  A code and a URL will appear below.              │${NC}"
    echo -e "${BOLD}  │                                                   │${NC}"
    echo -e "${BOLD}  │  1. Copy the code                                 │${NC}"
    echo -e "${BOLD}  │  2. Open the URL in your browser                  │${NC}"
    echo -e "${BOLD}  │  3. Log in to your GitHub account (if not already)│${NC}"
    echo -e "${BOLD}  │  4. Paste the code                                │${NC}"
    echo -e "${BOLD}  │  5. Authorize access                              │${NC}"
    echo -e "${BOLD}  └────────────────────────────────────────────────────┘${NC}"
    echo ""
    gh auth login -h github.com -p https -w || fail "GitHub login failed. Try running 'gh auth login' manually."
    success "Logged in to GitHub"
  fi
fi

# Configure git identity from GitHub profile
GH_NAME=$(gh api user -q '.name' 2>/dev/null || echo "")
GH_EMAIL=$(gh api user -q '.email' 2>/dev/null || echo "")
GH_LOGIN=$(gh api user -q '.login' 2>/dev/null || echo "")
GH_ID=$(gh api user -q '.id' 2>/dev/null || echo "")

if [ -z "$GH_NAME" ]; then
  GH_NAME="$GH_LOGIN"
fi
if [ -z "$GH_EMAIL" ]; then
  GH_EMAIL="${GH_ID}+${GH_LOGIN}@users.noreply.github.com"
fi

if ! $DRY_RUN; then
  git config --global user.name "$GH_NAME"
  git config --global user.email "$GH_EMAIL"
  success "Git identity configured: ${GH_NAME} <${GH_EMAIL}>"
else
  dry "git config --global user.name '${GH_NAME}'"
  dry "git config --global user.email '${GH_EMAIL}'"
fi

# ── Step 4: Create MAI repo in client's GitHub account ─────────────────────
info "Step 4/8: Creating MAI repo..."

# Get the client's GitHub username
GH_USER=$(gh api user --jq '.login') || fail "Could not get GitHub username. Make sure you're logged in."
REPO_FULL="${GH_USER}/mai-core-${REPO_NAME}"
REPO_URL="https://github.com/${REPO_FULL}.git"

# Track whether we just created the repo
REPO_JUST_CREATED=false

# Check if repo already exists
if gh repo view "$REPO_FULL" &>/dev/null 2>&1; then
  success "Repo ${REPO_FULL} already exists"
else
  if $DRY_RUN; then
    dry "gh repo create mai-core-${REPO_NAME} --private"
  else
    info "Creating private repo: ${REPO_FULL}"
    gh repo create "mai-core-${REPO_NAME}" --private --description "MAI — My AI" || fail "Could not create repo. Check your GitHub account."
    success "Repo created: ${REPO_FULL}"
    REPO_JUST_CREATED=true
  fi
fi

# Add Mike as collaborator
if $DRY_RUN; then
  dry "add themikemonday as collaborator on ${REPO_FULL}"
else
  info "Adding Mike as collaborator..."
  gh api "repos/${REPO_FULL}/collaborators/themikemonday" -X PUT -f permission=push --silent 2>/dev/null || warn "Could not add collaborator (non-fatal — Mike can be added manually)"
  success "Mike added as collaborator"
fi

# ── Step 5: MAI repo ─────────────────────────────────────────────────────────

info "Step 5/8: Setting up MAI..."

# Verify repo is accessible (only needed if repo was not just created)
if ! $REPO_JUST_CREATED && ! $DRY_RUN; then
  if ! gh repo view "$REPO_FULL" &>/dev/null 2>&1; then
    fail "Cannot access repo ${REPO_FULL}. Check that the repo was created successfully."
  fi
fi

if [ -d "$REPO_DIR/.git" ]; then
  # Already a git repo — check if it's the right one
  CURRENT_REMOTE=$(cd "$REPO_DIR" && git remote get-url origin 2>/dev/null || echo "")
  if [ "$CURRENT_REMOTE" = "$REPO_URL" ]; then
    success "MAI repo already set up"
    if ! $DRY_RUN; then
      if cd "$REPO_DIR" && git pull --ff-only; then true; else warn "Could not pull latest (non-fatal)"; fi
    fi
  else
    fail "${REPO_DIR} already has a different git repo.\n  Current: ${CURRENT_REMOTE}\n  Expected: ${REPO_URL}\n\n  Contact Mike for help."
  fi
elif [ -d "$REPO_DIR" ]; then
  # Directory exists but not a git repo (Claude Code created it in a previous attempt)
  if $DRY_RUN; then
    dry "git clone into existing ${REPO_DIR} via init + fetch + checkout"
  else
    info "Found existing ${REPO_DIR} — initialising as MAI repo"
    cd "$REPO_DIR"
    git init
    git remote add origin "$REPO_URL"
    git fetch origin
    if git rev-parse origin/main &>/dev/null 2>&1; then
      git checkout -f -b main origin/main
    else
      git add -A
      git commit -m "Initial commit" --allow-empty
      git branch -M main
      git push -u origin main || fail "Could not push to ${REPO_URL}. Check your GitHub account."
    fi
    success "MAI repo initialised in existing ${REPO_DIR}"
  fi
else
  # Fresh — nothing at ~/.claude yet
  if $DRY_RUN; then
    dry "git clone ${REPO_URL} ${REPO_DIR}"
  else
    info "Cloning MAI repo..."
    git clone "$REPO_URL" "$REPO_DIR" || fail "Could not clone ${REPO_URL}. Check your GitHub account."
    success "MAI repo cloned"
  fi
fi

# ── Step 6: Claude Code ──────────────────────────────────────────────────────

info "Step 6/8: Checking for Claude Code..."
if command -v claude &>/dev/null; then
  success "Claude Code found"
else
  if $DRY_RUN; then
    dry "install Claude Code (creates ~/.claude)"
  else
    warn "Claude Code not found — installing..."
    curl -fsSL https://claude.ai/install.sh | bash || fail "Claude Code installation failed"

    # Claude Code installs to ~/.local/bin — add to PATH for this session
    # and persist to .zshrc so it survives terminal restarts
    ZSHRC="$HOME/.zshrc"
    for p in "$HOME/.local/bin" "$HOME/.claude/local/bin" "/usr/local/bin"; do
      if [ -f "$p/claude" ]; then
        export PATH="$p:$PATH"
        # Persist to .zshrc if not already there
        if [ "$p" = "$HOME/.local/bin" ] && ! grep -qF '.local/bin' "$ZSHRC" 2>/dev/null; then
          touch "$ZSHRC"
          # shellcheck disable=SC2016
          printf '\n# Claude Code\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$ZSHRC"
        fi
        break
      fi
    done

    if command -v claude &>/dev/null; then
      success "Claude Code installed"
    else
      fail "Claude Code installed but not found on PATH. Close this terminal, open a new one, and run this script again."
    fi
  fi
fi

# ── Step 7: Dependencies (bun, npm packages, PATH) ──────────────────────────

info "Step 7/8: Installing dependencies..."

if $DRY_RUN; then
  if ! command -v bun &>/dev/null; then
    dry "install bun"
  else
    success "bun found"
  fi
  dry "bun install (npm packages)"
  ZSHRC="$HOME/.zshrc"
  if [ -f "$ZSHRC" ] && grep -qF '.claude/bin' "$ZSHRC"; then
    success "MAI bin already in PATH"
  else
    dry "add ~/.claude/bin to PATH in ~/.zshrc"
  fi
else
  cd "$REPO_DIR"

  # bun
  if command -v bun &>/dev/null; then
    success "bun found"
  else
    warn "bun not found — installing..."
    curl -fsSL https://bun.sh/install | bash || fail "bun installation failed"
    export BUN_INSTALL="$HOME/.bun"
    export PATH="$BUN_INSTALL/bin:$PATH"
    if command -v bun &>/dev/null; then
      success "bun installed"

      # Persist bun to .zshrc if not already there
      ZSHRC="$HOME/.zshrc"
      if [ -f "$ZSHRC" ] && grep -qF '.bun' "$ZSHRC"; then
        true  # already there
      else
        touch "$ZSHRC"
        # shellcheck disable=SC2016
        printf '\n# bun\nexport BUN_INSTALL="$HOME/.bun"\nexport PATH="$BUN_INSTALL/bin:$PATH"\n' >> "$ZSHRC"
      fi
    else
      fail "bun installed but not found on PATH. Close this terminal, open a new one, and run this script again."
    fi
  fi

  # npm packages — only if package.json exists (repo may still be empty)
  if [ -f "$REPO_DIR/package.json" ]; then
    bun install || fail "Dependency installation failed"
    success "Dependencies installed"
  else
    warn "No package.json yet — skipping dependency install (Mike will populate the repo)"
  fi

  # Add ~/.claude/bin to PATH
  ZSHRC="$HOME/.zshrc"
  # shellcheck disable=SC2016
  PATH_LINE='export PATH="$HOME/.claude/bin:$PATH"'
  if [ -f "$ZSHRC" ] && grep -qF '.claude/bin' "$ZSHRC"; then
    success "MAI bin already in PATH"
  else
    touch "$ZSHRC"
    printf '\n# MAI\n%s\n' "$PATH_LINE" >> "$ZSHRC"
    success "Added MAI bin to PATH"
  fi
  export PATH="$REPO_DIR/bin:$PATH"
fi

# Create personal instructions file if missing
PERSONAL_CLAUDE="$REPO_DIR/.claude/CLAUDE.md"
if [ ! -f "$PERSONAL_CLAUDE" ]; then
  if $DRY_RUN; then
    dry "create ${PERSONAL_CLAUDE}"
  else
    mkdir -p "$REPO_DIR/.claude"
    cat > "$PERSONAL_CLAUDE" << 'CLAUDEEOF'
# Personal Instructions

This file is yours. Anything here persists across sessions and is never overwritten by MAI system updates.

Use it for:
- Personal preferences (how you like Claude to communicate)
- Standing instructions (things Claude should always know about you)
- Reminders and notes to yourself
CLAUDEEOF
    success "Created personal instructions file"
  fi
fi

# ── Step 8: VS Code ─────────────────────────────────────────────────────────

info "Step 8/8: Opening in VS Code..."

VSCODE_APP="/Applications/Visual Studio Code.app"
if [ -d "$VSCODE_APP" ]; then
  if $DRY_RUN; then
    dry "open ${REPO_DIR} in VS Code"
  else
    open -a "Visual Studio Code" "$REPO_DIR"
    success "Opened MAI in VS Code"
  fi
else
  warn "VS Code not found — install it from https://code.visualstudio.com/ then open ~/.claude manually"
fi

# ── Done ─────────────────────────────────────────────────────────────────────

echo ""
echo -e "${GREEN}${BOLD}  ╔════════════════════════════════╗${NC}"
echo -e "${GREEN}${BOLD}  ║   Installation complete!       ║${NC}"
echo -e "${GREEN}${BOLD}  ╚════════════════════════════════╝${NC}"
echo ""
echo -e "  ${BOLD}What happens next:${NC}"
echo -e "  1. Mike will populate your repo with the MAI system files"
echo -e "  2. Once Mike confirms, open a new terminal in VS Code (Terminal > New Terminal)"
echo -e "  3. Type ${BOLD}mai${NC} and press Enter"
echo -e "  4. Claude Code will ask you to log in — follow the prompts"
echo ""
echo -e "  That's it. You're in."
echo ""
