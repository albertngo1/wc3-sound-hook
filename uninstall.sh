#!/usr/bin/env bash
# Remove the Stop hook line and the installed files. Leaves your other settings.json hooks and
# any sound packs you added yourself.
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="$HOME/.claude"; SETTINGS="$DEST/settings.json"; CMD="bash ~/.claude/wc3_complete.sh"
if [ -s "$SETTINGS" ] && command -v python3 >/dev/null 2>&1; then
  NEW="$(mktemp)"
  trap 'rm -f "$NEW"' EXIT
  if ! CMD="$CMD" python3 - "$SETTINGS" > "$NEW" <<'PY'
import json, os, sys
p = sys.argv[1]; cmd = os.environ["CMD"]
try:
    d = json.load(open(p))
    st = d.get("hooks", {}).get("Stop", [])
    kept = []
    for g in st:
        hooks = [x for x in g.get("hooks", []) if x.get("command") != cmd]
        if hooks or not g.get("hooks"):
            kept.append({**g, "hooks": hooks} if "hooks" in g else g)
    if "Stop" in d.get("hooks", {}):
        d["hooks"]["Stop"] = kept
except Exception as e:
    sys.exit(f"{type(e).__name__}: {e}")
print(json.dumps(d, indent=2))
PY
  then
    echo "Stopped: can't read $SETTINGS as plain JSON (see above). Nothing was changed." >&2
    echo "Fix that file (often a comment or a comma too many), then run this again." >&2
    exit 1
  fi
  cat "$NEW" > "$SETTINGS"
  echo "Removed Stop hook from $SETTINGS"
fi
rm -f "$DEST/wc3_complete.sh"
for pack in "$REPO"/sounds/*/; do
  [ -d "$pack" ] && rm -rf "$DEST/sounds/$(basename "$pack")"
done
# Gone if nothing of yours is left in it.
rmdir "$DEST/sounds" 2>/dev/null || true
rm -rf "$DEST/.sound_pack_cache"
echo "Uninstalled (hook and its sounds removed)."
