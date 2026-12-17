#!/usr/bin/env bash
# ╔═══════════════════════════════════════════════════════════════════════════╗
# ║  shipwright tmux-status test — status-bar pipeline and agent widgets     ║
# ╚═══════════════════════════════════════════════════════════════════════════╝
# Black-box: the script runs from a scratch project directory with a test HOME.
# Pipeline state comes from a .claude/pipeline-state.md we write; agent counts
# come from heartbeat files under $HOME/.shipwright/heartbeats whose mtimes we set.
set -euo pipefail
trap 'echo "ERROR: $BASH_SOURCE:$LINENO exited with status $?" >&2' ERR

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test-helpers.sh"
sw_test_isolate

print_test_header "tmux Status Widget Tests"

setup_test_env "sw-tmux-status-test"
trap 'cleanup_test_env; sw_test_teardown' EXIT

# Override to point the suite at an altered copy (mutation checks).
STATUS_SCRIPT="${STATUS_SCRIPT:-$SCRIPT_DIR/sw-tmux-status.sh}"
PROJECT="$TEST_TEMP_DIR/project"
STATE="$PROJECT/.claude/pipeline-state.md"
HB_DIR="$HOME/.shipwright/heartbeats"
OUT=""
RC=0

# ─── Helpers ─────────────────────────────────────────────────────────────────
# run_status [dir] [args...] — run the widget from <dir> (default: the project).
run_status() {
    local dir="${1:-$PROJECT}"
    [[ $# -gt 0 ]] && shift
    RC=0
    OUT=$(cd "$dir" && bash "$STATUS_SCRIPT" "$@" 2>&1) || RC=$?
}

# write_state <contents> — replace the pipeline state file.
write_state() {
    mkdir -p "$PROJECT/.claude"
    printf '%s\n' "$1" > "$STATE"
}

clear_state() { rm -f "$STATE"; }

# badge <color> <icon> <LABEL> — the exact pipeline badge the script should print.
badge() {
    printf '#[fg=#1e1e32,bg=%s,bold] %s %s #[fg=%s,bg=#1a1a2e]' "$1" "$2" "$3" "$1"
}

agent_badge() {
    printf '#[fg=#1e1e32,bg=#7c3aed,bold] λ%s #[fg=#7c3aed,bg=#1a1a2e]' "$1"
}

# fresh_hb <name> / stale_hb <name> — a heartbeat touched now / long ago.
fresh_hb() { mkdir -p "$HB_DIR"; : > "$HB_DIR/$1"; }
stale_hb() { mkdir -p "$HB_DIR"; : > "$HB_DIR/$1"; touch -t 202001010000 "$HB_DIR/$1"; }
clear_hb() { rm -rf "$HB_DIR"; }

# ─── Stage → color and icon ──────────────────────────────────────────────────
print_test_section "Stage → color and icon (each branch)"
while IFS='|' read -r stage color icon; do
    write_state "Stage: $stage"
    run_status
    label="$(printf '%s' "$stage" | tr '[:lower:]' '[:upper:]')"
    assert_eq "'$stage' → $icon $color" "$(badge "$color" "$icon" "$label")" "$OUT"
done <<'TABLE'
intake|#71717a|◇
plan|#7c3aed|◆
design|#7c3aed|△
build|#0066ff|⚙
test|#facc15|⚡
review|#f97316|◎
compound_quality|#f97316|◎
pr|#00d4ff|↑
merge|#00d4ff|⊕
deploy|#4ade80|▲
validate|#4ade80|✦
monitor|#4ade80|◉
TABLE

write_state "Stage: mystery"
run_status
assert_eq "unknown stage → muted fallback with dot icon" "$(badge "#71717a" "·" "MYSTERY")" "$OUT"
assert_exit_code "unknown stage exits 0" 0 "$RC"

# ─── State file parsing ──────────────────────────────────────────────────────
print_test_section "State file parsing"
write_state "**Stage:** review"
run_status
assert_eq "bold markdown '**Stage:**' is parsed" "$(badge "#f97316" "◎" "REVIEW")" "$OUT"

write_state "Current stage: Build"
run_status
assert_eq "'Current stage:' with capitalized value is parsed" "$(badge "#0066ff" "⚙" "BUILD")" "$OUT"

write_state "STAGE:   Compound_Quality  "
run_status
assert_eq "case and surrounding spaces are normalized" "$(badge "#f97316" "◎" "COMPOUND_QUALITY")" "$OUT"

write_state "$(printf '# Pipeline\n\nissue: 42\nstage: test\nstage: deploy')"
run_status
assert_eq "first stage line wins" "$(badge "#facc15" "⚡" "TEST")" "$OUT"

write_state "$(printf 'issue: 42\n  stage: build')"
run_status
assert_eq "indented stage line is ignored → no output" "" "$OUT"

write_state "Stage:"
run_status
assert_eq "empty stage value → no output" "" "$OUT"
assert_exit_code "empty stage value exits 0" 0 "$RC"

write_state "$(printf 'issue: 42\nstatus: running')"
run_status
assert_eq "no stage line → no output" "" "$OUT"
assert_exit_code "no stage line exits 0" 0 "$RC"

clear_state
run_status
assert_eq "no state file → no output" "" "$OUT"
assert_exit_code "no state file exits 0" 0 "$RC"

# ─── Walking up to the repo root ─────────────────────────────────────────────
print_test_section "State file discovery"
write_state "Stage: deploy"
mkdir -p "$PROJECT/src/deep/nested"
run_status "$PROJECT/src/deep/nested"
assert_eq "finds the state file from a nested directory" "$(badge "#4ade80" "▲" "DEPLOY")" "$OUT"

mkdir -p "$PROJECT/src/.claude"
printf 'Stage: plan\n' > "$PROJECT/src/.claude/pipeline-state.md"
run_status "$PROJECT/src/deep"
assert_eq "nearest state file wins over an outer one" "$(badge "#7c3aed" "◆" "PLAN")" "$OUT"
rm -rf "$PROJECT/src"

# ─── Agent widget ────────────────────────────────────────────────────────────
print_test_section "Agent widget (heartbeats)"
clear_state
clear_hb
run_status "$PROJECT" agents
assert_eq "no heartbeat directory → no output" "" "$OUT"
assert_exit_code "no heartbeat directory exits 0" 0 "$RC"

mkdir -p "$HB_DIR"
run_status "$PROJECT" agents
assert_eq "empty heartbeat directory → no output" "" "$OUT"
assert_exit_code "empty heartbeat directory exits 0" 0 "$RC"

fresh_hb "builder.json"
run_status "$PROJECT" agents
assert_eq "one fresh heartbeat → λ1" "$(agent_badge 1)" "$OUT"

fresh_hb "reviewer.json"
fresh_hb "tester.json"
run_status "$PROJECT" agents
assert_eq "three fresh heartbeats → λ3" "$(agent_badge 3)" "$OUT"

stale_hb "ghost.json"
run_status "$PROJECT" agents
assert_eq "stale heartbeat is not counted" "$(agent_badge 3)" "$OUT"

fresh_hb "notes.txt"
run_status "$PROJECT" agents
assert_eq "non-.json files are not counted" "$(agent_badge 3)" "$OUT"

clear_hb
stale_hb "old-a.json"
stale_hb "old-b.json"
run_status "$PROJECT" agents
assert_eq "only stale heartbeats → no output" "" "$OUT"
assert_exit_code "only stale heartbeats exits 0" 0 "$RC"

# ─── Dispatch ────────────────────────────────────────────────────────────────
print_test_section "Dispatch"
clear_hb
write_state "Stage: build"
run_status
assert_eq "no argument defaults to the pipeline widget" "$(badge "#0066ff" "⚙" "BUILD")" "$OUT"

run_status "$PROJECT" pipeline
assert_eq "'pipeline' prints the pipeline badge" "$(badge "#0066ff" "⚙" "BUILD")" "$OUT"

fresh_hb "builder.json"
run_status "$PROJECT" pipeline
assert_eq "'pipeline' ignores heartbeats" "$(badge "#0066ff" "⚙" "BUILD")" "$OUT"

run_status "$PROJECT" agents
assert_eq "'agents' ignores pipeline state" "$(agent_badge 1)" "$OUT"

run_status "$PROJECT" all
assert_eq "'all' prints agents then pipeline" \
    "$(agent_badge 1)$(badge "#0066ff" "⚙" "BUILD")" "$OUT"

clear_hb
run_status "$PROJECT" all
assert_eq "'all' with no agents prints only the pipeline badge" "$(badge "#0066ff" "⚙" "BUILD")" "$OUT"

clear_state
run_status "$PROJECT" all
assert_eq "'all' with nothing to show prints nothing" "" "$OUT"
assert_exit_code "'all' with nothing to show exits 0" 0 "$RC"

run_status "$PROJECT" bogus
assert_eq "unknown widget prints an empty line" "" "$OUT"
assert_exit_code "unknown widget exits 0" 0 "$RC"

# ─── Safety ──────────────────────────────────────────────────────────────────
print_test_section "Safety"
PWNED="$TEST_TEMP_DIR/pwned"
write_state "Stage: \$(touch${IFS:0:1}$PWNED)\`touch $PWNED\`"
run_status
assert_file_not_exists "stage text from the state file is never executed" "$PWNED"
assert_contains "stage text is printed literally" "$OUT" "\$(TOUCH"
assert_contains "injected stage gets the fallback color" "$OUT" "bg=#71717a"

write_state "Stage: \$(printf build)"
run_status
assert_eq "command substitution in a stage is not expanded" \
    "$(badge "#71717a" "·" "\$(PRINTFBUILD)")" "$OUT"

assert_file_not_exists "emits no events" "$HOME/.shipwright/events.jsonl"

print_test_results
