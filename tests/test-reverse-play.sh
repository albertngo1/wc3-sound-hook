#!/usr/bin/env bash
#
# wc3_complete.sh reverse-play logging tests.
# ~5 s, no network, nothing outside a temp dir.
#
# The Stop hook, run over SSH, plays a cue on the SSH client via
# `ssh ... afplay`. A sleeping/offline laptop is expected and must log SKIP (no
# "failed"/"error", so log scanners ignore it); only a real fault while the
# laptop is reachable (auth, afplay error) logs FAIL with the reason.
#
# Fakes on PATH: ssh (rc/stderr from env, records argv), nc (rc from env),
# afplay (records, never plays). Temp HOME with one fake clip.
#
# Usage: tests/test-reverse-play.sh      exit 1 if anything fails
set -uo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="$SRC/wc3_complete.sh"
PASS=0; FAIL=0
ok()  { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
bad() { printf '  FAIL  %s\n' "$1"; FAIL=$((FAIL+1)); [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/        /'; }

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
BIN="$T/bin"; mkdir -p "$BIN"
cat > "$BIN/ssh" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$FAKE_DIR/ssh.calls"
[ -n "${FAKE_SSH_ERR:-}" ] && printf '%s\n' "$FAKE_SSH_ERR" >&2
exit "${FAKE_SSH_RC:-0}"
EOF
cat > "$BIN/nc" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$FAKE_DIR/nc.calls"
exit "${FAKE_NC_RC:-0}"
EOF
cat > "$BIN/afplay" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$FAKE_DIR/afplay.calls"
EOF
chmod +x "$BIN"/*

CASE=0
# run_hook <nc_rc> <ssh_rc> <ssh_err>  -> sets H (fake home) and waits for the background ladder
run_hook() {
    CASE=$((CASE+1)); H="$T/home$CASE"; export FAKE_DIR="$H"
    mkdir -p "$H/.claude/sounds/wc3/complete/human" "$H/.ssh"
    printf 'RIFFfake' > "$H/.claude/sounds/wc3/complete/human/Ready1.wav"
    printf 'k' > "$H/.ssh/wc3_reverse_play"
    printf '{"session_id":"s%s"}' "$CASE" | env -i PATH="$BIN:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$H" \
        SSH_CONNECTION="100.64.0.9 50000 100.64.0.1 22" WC3_SSH_USER=tester SOUND_PACK=wc3 \
        FAKE_DIR="$H" FAKE_NC_RC="$1" FAKE_SSH_RC="$2" FAKE_SSH_ERR="$3" \
        bash "$HOOK"
    wait_done
}
# the ssh ladder is backgrounded; wait until it logged or touched LAST_OK (max 5 s)
wait_done() {
    for _ in $(seq 1 50); do
        { [ -s "$H/.claude/logs/wc3.log" ] || [ -f "$H/.claude/.wc3-last-ok" ]; } && return 0
        sleep 0.1
    done
}
log()  { cat "$H/.claude/logs/wc3.log" 2>/dev/null; }
has()  { log | grep -qE "$1"; }

echo "1. laptop asleep: nc liveness gate fails"
run_hook 1 0 ""
has '^[0-9T:-]+ SKIP: client 100\.64\.0\.9:22 unreachable' && ok "SKIP line logged" || bad "SKIP line logged" "$(log)"
has 'FAIL|failed|[Ee]rror' && bad "no FAIL/failed/error words" "$(log)" || ok "no FAIL/failed/error words"
[ ! -f "$H/ssh.calls" ] && ok "ssh not attempted" || bad "ssh not attempted"

echo "2. laptop dozes off between nc and ssh: connect timeout (rc 255)"
run_hook 0 255 "ssh: connect to host 100.64.0.9 port 22: Operation timed out"
has 'SKIP: client 100\.64\.0\.9 went unreachable during ssh.*Operation timed out' && ok "SKIP with reason" || bad "SKIP with reason" "$(log)"
has 'FAIL|failed' && bad "not FAIL" "$(log)" || ok "not FAIL"

echo "3. banner-exchange timeout / connection reset (rc 255)"
run_hook 0 255 "Connection timed out during banner exchange"
has '^[0-9T:-]+ SKIP:' && ok "banner timeout -> SKIP" || bad "banner timeout -> SKIP" "$(log)"
run_hook 0 255 "kex_exchange_identification: read: Connection reset by peer"
has '^[0-9T:-]+ SKIP:' && ok "kex reset -> SKIP" || bad "kex reset -> SKIP" "$(log)"

echo "4. reachable but auth broken (rc 255 Permission denied) is a real FAIL"
run_hook 0 255 "tester@100.64.0.9: Permission denied (publickey)."
has 'FAIL: reverse-play to tester@100\.64\.0\.9 failed \(rc=255: .*Permission denied' && ok "FAIL with rc and reason" || bad "FAIL with rc and reason" "$(log)"

echo "5. reachable, afplay itself fails (remote rc 1) is a real FAIL"
run_hook 0 1 "Error: AudioFileOpen failed"
has 'FAIL: reverse-play .* failed \(rc=1: Error: AudioFileOpen' && ok "afplay failure -> FAIL" || bad "afplay failure -> FAIL" "$(log)"

echo "6. success"
run_hook 0 0 ""
[ -f "$H/.claude/.wc3-last-ok" ] && ok "LAST_OK touched" || bad "LAST_OK touched"
[ -s "$H/.claude/logs/wc3.log" ] && bad "nothing logged on success" "$(log)" || ok "nothing logged on success"
grep -q 'BatchMode=yes' "$H/ssh.calls" && grep -q 'ConnectTimeout=3' "$H/ssh.calls" \
    && ok "ssh uses BatchMode + short ConnectTimeout" || bad "ssh opts" "$(cat "$H/ssh.calls")"
grep -q 'tester@100.64.0.9 afplay ~/.claude/sounds/wc3/complete/human/Ready1.wav' "$H/ssh.calls" \
    && ok "ssh command is afplay <~-relative clip>" || bad "ssh command" "$(cat "$H/ssh.calls")"
[ ! -f "$H/afplay.calls" ] && ok "no local afplay over SSH" || bad "no local afplay over SSH"

echo "7. huge multi-line stderr is trimmed to one printable line"
big="$(printf 'x%.0s' $(seq 1 5000))"
run_hook 0 1 "$(printf '\n\r%s\nsecond line\n' "$big")"
n=$(log | wc -l | tr -d ' ')
[ "$n" = 1 ] && ok "one log line" || bad "one log line (got $n)" "$(log | cut -c1-200)"
len=$(log | awk '{print length($0)}')
[ "${len:-9999}" -lt 260 ] && ok "line length capped ($len)" || bad "line length capped ($len)"

echo "8. concurrent hook runs (laptop asleep) each log one intact SKIP line"
CASE=$((CASE+1)); H="$T/home$CASE"; export FAKE_DIR="$H"
mkdir -p "$H/.claude/sounds/wc3/complete/human"; printf 'RIFF' > "$H/.claude/sounds/wc3/complete/human/R.wav"
for i in 1 2 3 4 5; do
    printf '{"session_id":"c%s"}' "$i" | env -i PATH="$BIN:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$H" \
        SSH_CONNECTION="100.64.0.9 1 2 22" SOUND_PACK=wc3 FAKE_DIR="$H" FAKE_NC_RC=1 bash "$HOOK" &
done
wait
for _ in $(seq 1 50); do [ "$(log | wc -l | tr -d ' ')" -ge 5 ] && break; sleep 0.1; done
[ "$(log | grep -cE '^[0-9T:-]+ SKIP: client 100\.64\.0\.9:22 unreachable')" = 5 ] && ok "5 intact SKIP lines" || bad "5 intact SKIP lines" "$(log)"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
