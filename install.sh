#!/usr/bin/env bash
# Installer for the multi-game Claude Code "done" sound hook.
# Copies the sound packs + hook into ~/.claude and wires the Stop hook into settings.json.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="$HOME/.claude"
SETTINGS="$DEST/settings.json"
CMD="bash ~/.claude/wc3_complete.sh"

command -v afplay >/dev/null 2>&1 || { echo "This hook uses macOS 'afplay' for playback — macOS only for now."; }

mkdir -p "$DEST"
NEW="$(mktemp)"
trap 'rm -f "$NEW"' EXIT

# Work out the new settings before changing anything. If the file isn't plain JSON with the
# expected shape, stop here: it must never be replaced by something we made up.
TOOL=""
if command -v jq >/dev/null 2>&1; then
  TOOL=jq
  { if [ -s "$SETTINGS" ]; then cat "$SETTINGS"; else echo '{}'; fi; } | jq -s --arg cmd "$CMD" '
    if length != 1 then error("not one JSON object") else .[0] end |
    .hooks //= {} | .hooks.Stop //= [] |
    if (.hooks.Stop | type) != "array" then error("hooks.Stop is not a list") else . end |
    if any(.hooks.Stop[]?; any(.hooks[]?; (.command // "") == $cmd)) then .
    else .hooks.Stop += [{"hooks":[{"type":"command","command":$cmd,"async":true}]}] end
  ' > "$NEW" || TOOL=failed
elif command -v python3 >/dev/null 2>&1; then
  TOOL=python3
  CMD="$CMD" python3 - "$SETTINGS" > "$NEW" <<'PY' || TOOL=failed
import json, os, sys
p = sys.argv[1]; cmd = os.environ["CMD"]
try:
    text = open(p).read() if os.path.exists(p) else ""
    d = json.loads(text) if text else {}
    st = d.setdefault("hooks", {}).setdefault("Stop", [])
    if not any(x.get("command") == cmd for g in st for x in g.get("hooks", [])):
        st.append({"hooks": [{"type": "command", "command": cmd, "async": True}]})
except Exception as e:
    sys.exit(f"{type(e).__name__}: {e}")
print(json.dumps(d, indent=2))
PY
fi
if [ "$TOOL" = failed ]; then
  echo "Stopped: can't read $SETTINGS as plain JSON (see above). Nothing was changed." >&2
  echo "Fix that file (often a comment or a comma too many), then run this again." >&2
  exit 1
fi

echo "Installing sound packs -> $DEST/sounds ..."
mkdir -p "$DEST/sounds"
cp -R "$REPO/sounds/." "$DEST/sounds/"
cp "$REPO/wc3_complete.sh" "$DEST/wc3_complete.sh"
chmod +x "$DEST/wc3_complete.sh"

if [ -n "$TOOL" ]; then
  # Your settings from before the first install, just in case.
  if [ -s "$SETTINGS" ] && [ ! -e "$SETTINGS.before-wc3" ]; then cp -p "$SETTINGS" "$SETTINGS.before-wc3"; fi
  cat "$NEW" > "$SETTINGS"   # not mv: a linked settings file stays a link, and keeps its permissions
  echo "Wired Stop hook in $SETTINGS (via $TOOL)."
else
  echo "!! Neither jq nor python3 found. Add this Stop hook to $SETTINGS yourself:"
  echo '   {"hooks":{"Stop":[{"hooks":[{"type":"command","command":"bash ~/.claude/wc3_complete.sh","async":true}]}]}}'
fi

echo
echo "Done. Finish a Claude Code turn to hear it."
echo "Pick a pack:  SOUND_PACK=wc3 | starcraft | hearthstone | all   (default: a random pack per session)"
