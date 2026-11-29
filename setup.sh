#!/bin/bash
# Touchbar Claude setup: paste into Terminal and follow the steps.
#
#   curl -fsSL https://raw.githubusercontent.com/murdrd00/touchbar-claude/main/setup.sh | bash
#
# Downloads the latest version, builds it, connects it to Claude Code, and walks you through
# the two macOS permissions. Re-run any time to update. To remove everything:
#
#   curl -fsSL https://raw.githubusercontent.com/murdrd00/touchbar-claude/main/setup.sh | bash -s -- --uninstall
#
# For testing: TBC_SOURCE=/path/to/repo uses a local copy instead of downloading,
# and TBC_NO_LAUNCH=1 skips launching the app (and the permission steps).

set -euo pipefail

REPO="murdrd00/touchbar-claude"
BRANCH="main"
DEST="$HOME/Library/Application Support/Touchbar Claude"
SRC="$DEST/src"
APP="$SRC/build/Touchbar Claude.app"
STATUS="$HOME/.claude/claudebar/setup-status.json"
TOTAL=6

# ---------- looks ----------
if [ -t 1 ]; then B=$'\e[1m'; D=$'\e[2m'; G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; C=$'\e[36m'; N=$'\e[0m'
else B=; D=; G=; Y=; R=; C=; N=; fi
step()  { printf '\n%s[%s/%s]%s %s%s%s\n' "$C" "$1" "$TOTAL" "$N" "$B" "$2" "$N"; }
ok()    { printf '   %s✓%s %s\n' "$G" "$N" "$1"; }
info()  { printf '   %s%s%s\n' "$D" "$1" "$N"; }
warn()  { printf '   %s!%s %s\n' "$Y" "$N" "$1"; }
fail()  { printf '\n   %s✗ %s%s\n\n' "$R" "$1" "$N"; exit 1; }
# Piped into bash, stdin is this script, so ask the keyboard directly.
ask()   { printf '\n   %s→%s %s ' "$Y" "$N" "$1"; read -r REPLY </dev/tty || REPLY=""; }
pause() { ask "${1:-Press Return to continue.}"; }

wait_for() {  # wait_for <seconds> <command...>: poll once a second until the command succeeds
  local secs=$1; shift
  for _ in $(seq 1 "$secs"); do "$@" && return 0; sleep 1; done; return 1
}
status_is() { [ -f "$STATUS" ] && /usr/bin/python3 -c "import json,sys;d=json.load(open(sys.argv[1]));sys.exit(0 if d.get(sys.argv[2])==json.loads(sys.argv[3]) else 1)" "$STATUS" "$1" "$2" 2>/dev/null; }
status_get() { /usr/bin/python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get(sys.argv[2],''))" "$STATUS" "$1" 2>/dev/null || true; }

# ---------- uninstall ----------
if [ "${1:-}" = "--uninstall" ]; then
  printf '\n%sRemoving Touchbar Claude%s\n' "$B" "$N"
  if [ -x "$SRC/install.sh" ]; then (cd "$SRC" && ./install.sh --uninstall >/dev/null) && ok "Claude Code hooks removed"
  else warn "No installed copy found at $SRC"; fi
  pkill -x TouchbarClaude 2>/dev/null || true
  rm -rf "$DEST" && ok "App and files removed"
  info "macOS permissions stay listed in System Settings → Privacy & Security; remove them there if you like."
  printf '\n%sAll done — safe to close this window.%s\n\n' "$G" "$N"; exit 0
fi

printf '\n%s  Touchbar Claude setup%s\n' "$B" "$N"
info "A little Claude on your Touch Bar that shows what Claude Code is doing."
info "This takes about a minute. Nothing changes until each step says so."

# ---------- 1. checks ----------
step 1 "Checking your Mac"
[ "$(uname)" = "Darwin" ] || fail "This only works on macOS."
if pgrep -x TouchBarServer >/dev/null; then ok "Touch Bar found"
else fail "This Mac doesn't have a Touch Bar (no TouchBarServer running)."; fi
if xcrun --find swiftc >/dev/null 2>&1; then ok "Swift compiler found"
else
  warn "Apple's Command Line Tools are needed to build the app."
  info "A macOS window will open to install them (free, a few minutes)."
  pause "Press Return to open the installer."
  xcode-select --install 2>/dev/null || true
  pause "When the Command Line Tools finish installing, press Return."
  xcrun --find swiftc >/dev/null 2>&1 || fail "Still no Swift compiler. Re-run this setup once the install finishes."
  ok "Swift compiler found"
fi
if [ -d "$HOME/.claude" ] || command -v claude >/dev/null 2>&1; then ok "Claude Code found"
else fail "Claude Code isn't set up yet. Install Claude Code (or the Claude desktop app) first, then re-run this."; fi

# ---------- 2. download ----------
step 2 "Getting the latest version"
mkdir -p "$DEST"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
if [ -n "${TBC_SOURCE:-}" ]; then
  cp -R "$TBC_SOURCE/." "$TMP/src"; rm -rf "$TMP/src/.git" "$TMP/src/build"
  ok "Copied from $TBC_SOURCE"
else
  URL="https://github.com/$REPO/archive/refs/heads/$BRANCH.tar.gz"
  mkdir -p "$TMP/x"
  if curl -fsSL "$URL" | tar xz -C "$TMP/x" 2>/dev/null; then :
  elif command -v gh >/dev/null && gh api "repos/$REPO/tarball/$BRANCH" 2>/dev/null | tar xz -C "$TMP/x"; then :
  else fail "Couldn't download $REPO. Check your internet connection and try again."; fi
  mv "$TMP/x"/*/ "$TMP/src"
  ok "Downloaded $REPO"
fi
rm -rf "$SRC"; mv "$TMP/src" "$SRC"
info "Installed to: $DEST"

# ---------- 3. build ----------
step 3 "Building the app"
info "Compiling locally, so you're running exactly the code you just downloaded."
if (cd "$SRC" && ./build.sh >"$TMP/build.log" 2>&1); then
  ok "Built Touchbar Claude.app"
  grep -q "Apple Development" "$TMP/build.log" && ok "Signed with your Apple Development identity (permissions survive updates)" \
    || info "Signed locally. After a future update, macOS may ask for the permissions below again."
else
  tail -15 "$TMP/build.log"; fail "Build failed (log above)."
fi

# ---------- 4. hooks ----------
step 4 "Connecting to Claude Code"
info "Adds small hooks to ~/.claude/settings.json so Claude can tell the Touch Bar what it's doing."
info "Your current settings are backed up to ~/.claude/settings.json.claudebar-backup first."
(cd "$SRC" && ./install.sh --hooks-only >"$TMP/hooks.log" 2>&1) || { cat "$TMP/hooks.log"; fail "Couldn't install the hooks."; }
ok "Hooks installed (the app starts with your Claude sessions, not at login)"
grep -q "already have a statusLine" "$TMP/hooks.log" && info "You already had a status line, so it was left alone."

if [ -n "${TBC_NO_LAUNCH:-}" ]; then
  step 5 "Plan limits"; info "Skipped (TBC_NO_LAUNCH)"
  step 6 "Tap to answer"; info "Skipped (TBC_NO_LAUNCH)"
  printf '\n%s✓ All set — safe to close this window.%s\n\n' "$G" "$N"; exit 0
fi

# ---------- 5. limits (Keychain) ----------
step 5 "Plan limits on the Touch Bar  ${D}(optional)${N}"
info "To show your 5-hour and weekly limits, the app reads the login Claude Code saved in your Keychain."
info "It only ever sends it to Anthropic, and only saves percentages and reset times."
printf '\n   %sNext, macOS will ask:%s "Touchbar Claude wants to use … \"Claude Code-credentials\"".\n' "$B" "$N"
info "Type your Mac password and click Always Allow (it may ask twice). Click Deny to skip limits."
pause "Press Return to start the app."
pkill -x TouchbarClaude 2>/dev/null || true; rm -f "$STATUS"; sleep 0.5
open -g "$APP"
wait_for 10 test -f "$STATUS" || fail "The app didn't start. Try opening \"$APP\" manually."
ok "App started — look at your Touch Bar"
info "Waiting for the Keychain prompt…"
if wait_for 120 status_is limits '"ok"'; then ok "Plan limits working"
else
  why=$(status_get limits)
  case "$why" in
    *"no Claude Code login"*|*"login expired"*)
      warn "No current Claude Code login to read."
      info "Run 'claude' in Terminal, type /login, then re-run this setup to turn limits on." ;;
    *) warn "Limits aren't working yet (${why:-no answer}). Everything else still works; you can re-run setup later." ;;
  esac
fi

# ---------- 6. accessibility ----------
step 6 "Tap to answer from the Touch Bar  ${D}(optional)${N}"
info "Lets you answer Claude's choice cards by tapping the buttons shown on the Touch Bar."
info "macOS calls this Accessibility. The app only uses it to press the matching button in Claude's window."
if status_is accessibility true; then ok "Already allowed"
else
  printf '\n   %sNext, macOS will ask:%s "Touchbar Claude would like to control this Mac…".\n' "$B" "$N"
  info "Click Open System Settings, then switch on Touchbar Claude."
  info "If Touchbar Claude is already listed but it keeps asking, select it, click –, and come back here."
  ask "Press Return to continue, or type s to skip."
  if [ "$REPLY" != "s" ]; then
    pkill -x TouchbarClaude 2>/dev/null || true; sleep 0.5
    open -g "$APP" --args --request-accessibility
    info "Waiting for you to switch it on…"
    if wait_for 180 status_is accessibility true; then ok "Tap to answer is on"
    else warn "Not switched on yet. You can turn it on later in System Settings → Privacy & Security → Accessibility."; fi
  else info "Skipped. Pills on the Touch Bar will just bring Claude forward."; fi
fi

printf '\n%s✓ All set — safe to close this window.%s\n' "$G" "$N"
info "Start a new Claude Code session and watch your Touch Bar."
info "Tap him: jump to Claude, or details if Claude is already in front. Hold: details."
info "To update, run the same command again. To remove: add  -s -- --uninstall  after bash."
printf '\n'
