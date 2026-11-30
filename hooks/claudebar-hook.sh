#!/bin/sh
# Touchbar Claude hook: records what each Claude Code session is doing.
# Usage (from Claude Code hooks): claudebar-hook.sh idle|working|waiting|done|end
# Writes ~/.claude/claudebar/sessions/<session_id> as:
#   state since workStart updated tool toolStart toolEnd      (tool "-" = none, toolEnd 0 = still running)
# Must stay silent on stdout (UserPromptSubmit output would be added to the prompt).

state="$1"

# Launch Touchbar Claude when a Claude Code session starts, instead of at login.
# install.sh fills in __TOUCHBAR_CLAUDE_APP__ with this repo's build/Touchbar Claude.app.
# SessionStart passes "idle". Backgrounded + silenced: hooks must not print or block.
if [ "$state" = "idle" ] && ! pgrep -x TouchbarClaude >/dev/null 2>&1; then
  open -g "__TOUCHBAR_CLAUDE_APP__" >/dev/null 2>&1 &
fi
dir="$HOME/.claude/claudebar/sessions"
mkdir -p "$dir" 2>/dev/null

input=$(cat)
field() { printf '%s' "$input" | plutil -extract "$1" raw -o - - 2>/dev/null || true; }
sid=$(field session_id)
case "$sid" in *"Could not extract"*) sid="" ;; esac
tool=$(field tool_name)
case "$tool" in *"Could not extract"*) tool="" ;; esac
tool=$(printf '%s' "$tool" | tr -cd 'A-Za-z0-9_.-')
[ -z "$sid" ] && sid=default
sid=$(printf '%s' "$sid" | tr -cd 'A-Za-z0-9_-')
f="$dir/$sid"

# What's running right now, the instant it starts and stops (the transcript lags behind).
# PreToolUse: save the tool and a few details for the Touch Bar text. Anything else (the tool
# finished, a new prompt, a stop): nothing is running, so Claude is thinking or done.
# Only short, safe fields are kept: never the command itself, which can hold secrets.
now_dir="$HOME/.claude/claudebar/now"
event=$(field hook_event_name); case "$event" in *"Could not extract"*) event="" ;; esac
if [ "$event" = "PreToolUse" ] && [ -n "$tool" ]; then
  mkdir -p "$now_dir" 2>/dev/null
  {
    printf '%s\n' "$tool"
    for k in description file_path notebook_path pattern path url query; do
      v=$(field "tool_input.$k"); case "$v" in *"Could not extract"*) v="" ;; esac
      printf '%s\n' "$(printf '%s' "$v" | tr '\n\r\t' '   ' | cut -c1-160)"
    done
  } > "$now_dir/$sid.tmp" 2>/dev/null && mv -f "$now_dir/$sid.tmp" "$now_dir/$sid"
else
  rm -f "$now_dir/$sid" 2>/dev/null
fi

# Remember where this session's transcript lives (the app reads model + token usage from it).
meta="$HOME/.claude/claudebar/meta"
transcript=$(field transcript_path); case "$transcript" in *"Could not extract"*) transcript="" ;; esac
cwd=$(field cwd); case "$cwd" in *"Could not extract"*) cwd="" ;; esac
if [ -n "$transcript" ] && [ "$state" != "end" ]; then
  mkdir -p "$meta" 2>/dev/null
  # Lines 3-4: the app hosting this session (so tapping the bar can bring it forward).
  # Worked out once per session: bundle id the app passed down, and our ancestor pids.
  app=""; chain=""
  if [ -f "$meta/$sid" ]; then
    app=$(sed -n 3p "$meta/$sid"); chain=$(sed -n 4p "$meta/$sid")
  fi
  if [ -z "$chain" ]; then
    app=$(printf '%s' "${__CFBundleIdentifier:-}" | tr -cd 'A-Za-z0-9._-')
    p=$PPID; i=0
    while [ -n "$p" ] && [ "$p" -gt 1 ] 2>/dev/null && [ $i -lt 15 ]; do
      chain="$chain $p"
      p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
      i=$((i + 1))
    done
    chain=${chain# }
  fi
  printf '%s\n%s\n%s\n%s\n' "$transcript" "$cwd" "$app" "$chain" > "$meta/$sid"
fi

if [ "$state" = "end" ]; then
  rm -f "$f" "$HOME/.claude/claudebar/meta/$sid"
  # Quit Touchbar Claude when the last Claude Code session closes.
  # Skip /clear: it ends a session and starts a new one right away. Stay while the Claude app
  # is open: Touchbar Claude follows its regular chats too.
  reason=$(field reason); case "$reason" in *"Could not extract"*) reason="" ;; esac
  if [ "$reason" != "clear" ] && [ -z "$(ls -A "$dir" 2>/dev/null)" ] && ! ps -Ao comm= 2>/dev/null | grep -q "/Claude.app/Contents/MacOS/Claude$"; then
    pkill -x TouchbarClaude >/dev/null 2>&1
  fi
  exit 0
fi

now=$(date +%s)
pstate=""; psince=$now; pwork=$now; ptool=""; pstart=0
if [ -f "$f" ]; then
  read -r pstate psince pwork _up ptool pstart _rest < "$f"
fi

# The tool, when it started, and when it finished. A finished tool is kept (with its end time)
# so the Touch Bar can still show it for a moment: most tools finish faster than it looks.
tstart=0; tend=0
if [ "$event" = "PreToolUse" ] && [ -n "$tool" ]; then
  tstart=$now
elif [ "$event" = "PostToolUse" ] && [ -n "$ptool" ] && [ "$ptool" != "-" ]; then
  tool=$ptool; tstart=${pstart:-0}; tend=$now
else
  tool=""
fi
[ -z "$tool" ] && tool="-"

since=$now; work=$now
case "$state" in
  working)
    if [ "$pstate" = "working" ] || [ "$pstate" = "waiting" ]; then work=$pwork; fi
    [ "$pstate" = "working" ] && since=$psince
    ;;
  waiting|done)
    if [ "$pstate" = "working" ] || [ "$pstate" = "waiting" ]; then work=$pwork; fi
    [ "$pstate" = "$state" ] && since=$psince
    ;;
esac

printf '%s %s %s %s %s %s %s\n' "$state" "$since" "$work" "$now" "$tool" "$tstart" "$tend" > "$f.tmp" && mv -f "$f.tmp" "$f"
exit 0
