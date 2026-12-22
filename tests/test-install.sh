#!/usr/bin/env bash
#
# install.sh / uninstall.sh must never damage ~/.claude/settings.json.
# ~2 s, no network, no sound, nothing outside a temp dir (HOME points there).
# Everything runs twice: with jq, and with python3 only.
#
# Usage: tests/test-install.sh      exit 1 if anything fails
set -uo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
ok()  { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
bad() { printf '  FAIL  %s\n' "$1"; FAIL=$((FAIL+1)); [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/        /'; }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name" "$OUT"; fi; }

T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
PY=$(command -v python3) || { echo "python3 needed"; exit 1; }

# PATH with only what the scripts need, so "jq is missing" can be tested.
mkbin() {
    mkdir -p "$T/$1"
    for c in bash cat chmod cp dirname env mkdir mktemp mv rm rmdir basename; do ln -s "$(command -v $c)" "$T/$1/$c"; done
    ln -s "$PY" "$T/$1/python3"; printf '#!/bin/bash\n' > "$T/$1/afplay"; chmod +x "$T/$1/afplay"
}
mkbin python3
mkbin jq; HAVE_JQ=1
if command -v jq >/dev/null; then ln -s "$(command -v jq)" "$T/jq/jq"; else HAVE_JQ=0; fi

run() { OUT=$(HOME="$H" PATH="$T/$TOOL" bash "$SRC/$1" 2>&1); RC=$?; }
new_home() { H=$(mktemp -d "$T/home.XXXX"); S="$H/.claude/settings.json"; mkdir -p "$H/.claude"; }
json() { "$PY" -c "import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if ($1) else 1)" "$S"; }
CMD="bash ~/.claude/wc3_complete.sh"
COUNT="sum(h.get('command')=='$CMD' for g in d['hooks'].get('Stop',[]) for h in g['hooks'])"

for TOOL in jq python3; do
    [ "$TOOL" = jq ] && [ "$HAVE_JQ" = 0 ] && { echo "SKIP jq: not installed"; continue; }
    echo "== with $TOOL"

    new_home; run install.sh
    check "fresh install works" test "$RC" = 0
    check "fresh install adds the hook" json "$COUNT == 1"

    new_home; : > "$S"; run install.sh
    check "an empty settings file counts as no settings" json "$COUNT == 1"

    new_home
    printf '{"model":"x","hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"}]}]}}' > "$S"
    cp "$S" "$H/before"; chmod 600 "$S"
    run install.sh; run install.sh
    check "other settings and hooks stay, hook added once" json "$COUNT == 1 and d['model']=='x' and d['hooks']['Stop'][0]['hooks'][0]['command']=='mine'"
    check "the first settings file is kept as a backup" cmp -s "$H/before" "$S.before-wc3"

    # Settings kept in a dotfiles repo: the link must survive.
    new_home; printf '{"model":"x"}' > "$H/dotfile.json"; ln -s "$H/dotfile.json" "$S"; run install.sh
    check "a linked settings file stays a link" test -L "$S"
    check "... and gets the hook" json "$COUNT == 1 and d['model']=='x'"

    # The bug (2026-12-21): with python3, a file it couldn't read was replaced by only this hook;
    # with jq, nothing was added but it said "Wired". uninstall.sh emptied such a file.
    for broken in '{"model": "x",}' '// comment
{"model": "x"}' '["x"]' '{"hooks": {"Stop": "x"}}' '{"a":1}{"b":2}'; do
        for script in install.sh uninstall.sh; do
            new_home; printf '%s' "$broken" > "$S"; cp "$S" "$H/before"
            printf 'old' > "$H/.claude/wc3_complete.sh"
            run "$script"
            label="$script, unreadable settings $(printf '%s' "$broken" | head -1 | cut -c1-28)"
            check "$label: stops" test "$RC" != 0
            check "$label: file untouched" cmp -s "$H/before" "$S"
            check "$label: nothing else changed" test "$(cat "$H/.claude/wc3_complete.sh" 2>/dev/null)" = old
            case "$OUT" in *Wired*|*Removed*|*Done.*|*Uninstalled*) bad "$label: claims success" "$OUT" ;;
                *settings.json*) ok "$label: says which file" ;; *) bad "$label: no reason given" "$OUT" ;; esac
        done
    done

    new_home
    printf '{"model":"x","hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"},{"type":"command","command":"%s"}]}]}}' "$CMD" > "$S"
    run install.sh; mkdir -p "$H/.claude/sounds/my-pack/complete"; printf 'x' > "$H/.claude/sounds/my-pack/complete/a.wav"
    run uninstall.sh
    check "uninstall works" test "$RC" = 0
    check "uninstall removes only its own hook" json "$COUNT == 0 and d['model']=='x' and d['hooks']['Stop'][0]['hooks'][0]['command']=='mine'"
    check "uninstall keeps sound packs you added" test -f "$H/.claude/sounds/my-pack/complete/a.wav"
    check "uninstall removes its own packs" test ! -e "$H/.claude/sounds/wc3"
    check "uninstall removes the script" test ! -e "$H/.claude/wc3_complete.sh"

    new_home; run install.sh; run uninstall.sh
    check "install + uninstall leaves no sounds folder" test ! -e "$H/.claude/sounds"
    new_home; rm -rf "$H/.claude"; run uninstall.sh
    check "uninstall without an install is fine" test "$RC" = 0
done

echo; echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
