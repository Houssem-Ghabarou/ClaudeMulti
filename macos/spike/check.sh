#!/bin/bash
# ClaudeMulti macOS feasibility checks. Results and conclusions: FINDINGS.md (same folder).
#
# Safe by design:
#   - test profiles live only in ~/ClaudeProfilesTest (never ~/Library/Application Support/Claude or ~/.claude)
#   - every Claude instance it starts is written to ~/ClaudeProfilesTest/pids.txt; it never kills anything
#   - Keychain: lists service NAMES only (no -d, no secrets, no account names)
#   - never runs "open claude://...", which would send a link to your normal Claude
#
# Usage: ./check.sh <step>
#   detect          a. find Claude Desktop, version, bundle id, URL schemes
#   launch [name]   b. start a profile instance (default test1) and show it is separate
#   running         c. list running profiles from each process's argv (replaces WMI)
#   handler         d. which app receives claude:// links
#   keychain        e. Claude Code version + Keychain service names (run before and after /login)
#   link <name>     3. send a probe link to a running profile with an Apple Event (needs sendurl)
#   all             detect + running + handler + keychain (starts nothing)
set -uo pipefail

TEST_ROOT="$HOME/ClaudeProfilesTest"
PIDS="$TEST_ROOT/pids.txt"
SHARED_LOG="$HOME/Library/Logs/Claude/main.log"     # on macOS every Claude instance logs here
HERE="$(cd "$(dirname "$0")" && pwd)"

redact() { sed -e "s#$HOME#~#g" -E -e 's#(claude://[a-z-]+/?[a-z-]*)\?[^ ]*#\1?<redacted>#g'; }

find_app() {
  for a in /Applications/Claude.app "$HOME/Applications/Claude.app"; do
    [ -x "$a/Contents/MacOS/Claude" ] && { echo "$a"; return 0; }
  done
  return 1
}

guard_path() {   # refuse anything outside the test folder
  case "$1" in "$TEST_ROOT"/*) ;; *) echo "refusing path outside $TEST_ROOT: $1"; exit 1;; esac
}

# Main Claude processes: the app binary without --type= (helpers carry --type=).
main_procs() {
  ps -axww -o pid=,command= | grep "/Claude.app/Contents/MacOS/Claude" | grep -v -- "--type=" | grep -v grep
}

step_detect() {
  echo "== a. Claude Desktop"
  APP=$(find_app) || { echo "Claude Desktop not found"; return 1; }
  echo "app:       $APP"
  echo "version:   $(defaults read "$APP/Contents/Info.plist" CFBundleShortVersionString)"
  echo "bundle id: $(defaults read "$APP/Contents/Info.plist" CFBundleIdentifier)"
  echo "schemes:   $(/usr/libexec/PlistBuddy -c 'Print :CFBundleURLTypes' "$APP/Contents/Info.plist" | grep -A2 CFBundleURLSchemes | grep -v -e CFBundleURLSchemes -e '}' -e Array | tr -d ' ' | tr '\n' ' ')"
}

step_launch() {
  local name="${1:-test1}" dir="$TEST_ROOT/${1:-test1}"
  guard_path "$dir"
  APP=$(find_app) || return 1
  echo "== b. start profile '$name'"
  if main_procs | grep -q -- "--user-data-dir=$dir\( \|$\)"; then
    echo "already running: on macOS a second start would run TWO Claudes on one folder (no lock with arguments). Not starting."
    return 0
  fi
  mkdir -p "$dir"
  local before; before=$(wc -l < "$SHARED_LOG" 2>/dev/null || echo 0)
  # open -n = new instance through LaunchServices; --args go to Claude.
  open -n -a "$APP" --args --user-data-dir="$dir"
  sleep 15
  local pid; pid=$(main_procs | grep -- "--user-data-dir=$dir" | awk '{print $1}' | head -1)
  [ -n "$pid" ] && echo "$pid" >> "$PIDS"
  echo "new instance pid: ${pid:-NONE}"
  echo "-- all Claude main processes (the normal Claude has no --user-data-dir):"; main_procs | redact
  echo "-- files in the profile folder: $(ls "$dir" | wc -l | tr -d ' ')"; ls "$dir" | head -12 | sed 's/^/   /'
  echo "-- per-profile logs folder: $([ -d "$dir/logs" ] && echo yes || echo 'NO (logs are shared)')"
  [ -n "$pid" ] && { echo "-- log files the instance has open:"; lsof -p "$pid" 2>/dev/null | awk '{print $NF}' | grep -E '/Logs/.*\.log$' | sort -u | redact; }
  echo "-- shared log grew by $(( $(wc -l < "$SHARED_LOG") - before )) lines"
}

step_running() {
  echo "== c. running profiles from argv"
  # ps loses quoting, so a path with spaces can't be cut out with a regex. Instead, check each
  # known profile folder against the command line (the Mac app reads exact argv with sysctl).
  for d in "$TEST_ROOT"/*/; do
    d="${d%/}"
    local pid; pid=$(main_procs | grep -F -- "--user-data-dir=$d" | awk '{print $1}' | head -1)
    printf '%-40s %s\n' "$(echo "$d" | redact)" "${pid:+running (pid $pid)}"
  done
  echo "-- normal Claude: $(main_procs | grep -v -- --user-data-dir | awk '{print "pid "$1}')"
}

step_handler() {
  echo "== d. claude:// handler"
  echo "default app: $(osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSWorkspace.sharedWorkspace.URLForApplicationToOpenURL($.NSURL.URLWithString("claude://x")).path.js' | redact)"
  echo "-- explicit LaunchServices entry:"
  defaults read ~/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure LSHandlers 2>/dev/null \
    | grep -B3 'LSHandlerURLScheme = claude;' | grep LSHandlerRoleAll | sed 's/^ */   /'
  echo "-- apps that claim claude: (lsregister)"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -dump 2>/dev/null \
    | grep -E '^path:|claimed schemes:' | grep -B1 -E 'claimed schemes:.*[ ,]claude:' | grep '^path' | sed 's/ *(0x[0-9a-f]*)//' | redact
}

step_keychain() {
  echo "== e. Claude Code"
  echo "version: $(CLAUDE_CONFIG_DIR="$TEST_ROOT/test1/claude-code" claude --version 2>&1)"
  echo "-- Keychain service names containing 'Claude' (names only):"
  security dump-keychain 2>/dev/null | grep '"svce"' | grep -i claude | sed 's/.*="\(.*\)"/   \1/' | sort | uniq -c
  echo "Run once before and once after '/login' in a CLAUDE_CONFIG_DIR profile, and compare."
}

step_link() {
  local name="${1:?profile name}" dir="$TEST_ROOT/$1"
  guard_path "$dir"
  local pid; pid=$(main_procs | grep -F -- "--user-data-dir=$dir" | awk '{print $1}' | head -1)
  [ -z "$pid" ] && { echo "profile '$name' is not running"; return 1; }
  [ -x "$HERE/sendurl" ] || swiftc -o "$HERE/sendurl" "$HERE/sendurl.swift" || return 1
  echo "== 3. Apple Event GURL to pid $pid only"
  local before; before=$(wc -l < "$SHARED_LOG")
  # An invalid resume link is harmless: Claude only logs a warning.
  "$HERE/sendurl" "$pid" "claude://resume?session=spike-probe"
  sleep 4
  tail -n +$((before + 1)) "$SHARED_LOG" | grep -i 'resume deep link' | redact
  # NOT done here, on purpose: starting the Claude binary again with --user-data-dir=<running
  # profile> "claude://..." starts a SECOND full instance on the same folder (see FINDINGS.md).
}

case "${1:-all}" in
  detect)   step_detect ;;
  launch)   step_launch "${2:-test1}" ;;
  running)  step_running ;;
  handler)  step_handler ;;
  keychain) step_keychain ;;
  link)     step_link "${2:-}" ;;
  all)      step_detect; echo; step_running; echo; step_handler; echo; step_keychain ;;
  *)        sed -n '2,20p' "$0" ;;
esac
