#!/usr/bin/env bash
# ╔═══════════════════════════════════════════════════════════════════════════╗
# ║  shipwright tmux-role-color test — pane title → active border color      ║
# ╚═══════════════════════════════════════════════════════════════════════════╝
# Black-box: the script runs top to bottom with a mock `tmux` first on PATH. The
# mock prints a scripted pane title and records every call, one line per call,
# each argument wrapped in [] so argument boundaries are visible.
set -euo pipefail
trap 'echo "ERROR: $BASH_SOURCE:$LINENO exited with status $?" >&2' ERR

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test-helpers.sh"
sw_test_isolate

print_test_header "tmux Role Color Tests"

setup_test_env "sw-tmux-role-color-test"
trap 'cleanup_test_env; sw_test_teardown' EXIT

# Override to point the suite at an altered copy (mutation checks).
ROLE_COLOR_SCRIPT="${ROLE_COLOR_SCRIPT:-$SCRIPT_DIR/sw-tmux-role-color.sh}"
TMUX_LOG="$TEST_TEMP_DIR/tmux-calls.log"
DEFAULT="#00d4ff"
OUT=""
RC=0

# ─── Mock tmux ───────────────────────────────────────────────────────────────
cat > "$TEST_TEMP_DIR/bin/tmux" <<'MOCK'
#!/usr/bin/env bash
# Refuse to run without a log, so a stray call can never pass silently.
[[ -n "${TMUX_MOCK_LOG:-}" ]] || { echo "mock tmux: TMUX_MOCK_LOG unset" >&2; exit 99; }
printf '[%s]' "$@" >> "$TMUX_MOCK_LOG"
printf '\n' >> "$TMUX_MOCK_LOG"
case "${1:-}" in
    display-message)
        [[ "${MOCK_DISPLAY_FAIL:-}" == "1" ]] && exit 1
        printf '%s\n' "${MOCK_PANE_TITLE:-}" ;;
    set)
        [[ "${MOCK_SET_FAIL:-}" == "1" ]] && { echo "mock set failure" >&2; exit 1; }
        ;;
esac
exit 0
MOCK
chmod +x "$TEST_TEMP_DIR/bin/tmux"

# A SCRIPT_DIR without lib/helpers.sh, to exercise the fallback definitions.
mkdir -p "$TEST_TEMP_DIR/no-helpers"

# A PATH with the tools the script needs but no tmux at all.
mkdir -p "$TEST_TEMP_DIR/minbin"
for tool in tr dirname; do
    ln -sf "$(command -v "$tool")" "$TEST_TEMP_DIR/minbin/$tool"
done

# ─── Helpers ─────────────────────────────────────────────────────────────────
# run_color <title> [env assignments...] — run the script with a fresh log.
run_color() {
    local title="$1"; shift
    : > "$TMUX_LOG"
    RC=0
    OUT=$(env TMUX_MOCK_LOG="$TMUX_LOG" MOCK_PANE_TITLE="$title" "$@" \
        bash "$ROLE_COLOR_SCRIPT" 2>&1) || RC=$?
}

# border_color — the fg color from the recorded `set -g` call, or "" if none.
border_color() {
    local line
    while IFS= read -r line; do
        if [[ "$line" =~ ^\[set\]\[-g\]\[pane-active-border-style\]\[fg=([^,]*),bg=#1a1a2e\]$ ]]; then
            printf '%s' "${BASH_REMATCH[1]}"
            return 0
        fi
    done < "$TMUX_LOG"
}

call_count() {
    local n
    n=$(grep -c . "$TMUX_LOG" || true)
    printf '%s' "${n:-0}"
}

# expect_color <title> <color> <description>
expect_color() {
    run_color "$1"
    assert_eq "$3" "$2" "$(border_color)"
}

# ─── Sanity ──────────────────────────────────────────────────────────────────
print_test_section "Mock wiring"
assert_eq "tmux resolves to the mock" "$TEST_TEMP_DIR/bin/tmux" "$(command -v tmux)"
rc=0; TMUX_MOCK_LOG="" tmux list-sessions >/dev/null 2>&1 || rc=$?
assert_exit_code "mock refuses to run without a log path" 99 "$rc"

# ─── Role branches ───────────────────────────────────────────────────────────
print_test_section "Role → color (each branch)"
while IFS='|' read -r title color role; do
    expect_color "$title" "$color" "'$title' → $role ($color)"
done <<'TABLE'
team-lead|#00d4ff|leader
orchestrator|#00d4ff|leader
builder|#0066ff|builder
backend-engineer|#0066ff|builder
reviewer|#f97316|reviewer
auditor|#f97316|reviewer
tester|#facc15|tester
qa-bot|#facc15|tester
security|#ef4444|security
vuln-scanner|#ef4444|security
writer|#a78bfa|docs
changelog|#a78bfa|docs
optimizer|#4ade80|optimizer
deployer|#4ade80|optimizer
researcher|#7c3aed|researcher
analyzer|#7c3aed|researcher
TABLE

# ─── Normalization and precedence ────────────────────────────────────────────
print_test_section "Case normalization and first-match precedence"
expect_color "TEAM-REVIEWER" "#f97316" "uppercase title is matched case-insensitively"
expect_color "Security-Auditor" "#f97316" "mixed case: review branch beats security branch"
# Distinguishes "matched leader" from "fell through to the default": without the
# leader branch this title would come out blue.
expect_color "lead-builder" "#00d4ff" "leader branch wins over builder branch"
expect_color "code-reviewer" "#0066ff" "builder branch wins over reviewer branch"

# ─── Fallbacks and errors ────────────────────────────────────────────────────
print_test_section "Fallbacks and errors"
run_color ""
assert_eq "empty title → default cyan" "$DEFAULT" "$(border_color)"
assert_exit_code "empty title exits 0" 0 "$RC"

run_color "alpha-agent"
assert_eq "unknown role → default cyan" "$DEFAULT" "$(border_color)"

run_color "builder" MOCK_DISPLAY_FAIL=1
assert_exit_code "display-message failure still exits 0" 0 "$RC"
assert_eq "display-message failure → default cyan" "$DEFAULT" "$(border_color)"

run_color "builder" MOCK_SET_FAIL=1
assert_exit_code "set failure is ignored (exit 0)" 0 "$RC"
assert_eq "set failure prints nothing" "" "$OUT"

: > "$TMUX_LOG"
rc=0
out=$(env PATH="$TEST_TEMP_DIR/minbin" "$(command -v bash)" "$ROLE_COLOR_SCRIPT" 2>&1) || rc=$?
assert_exit_code "no tmux on PATH still exits 0" 0 "$rc"
assert_eq "no tmux on PATH prints nothing" "" "$out"
assert_eq "no tmux on PATH makes no mock calls" "0" "$(call_count)"

# ─── Wiring and safety ───────────────────────────────────────────────────────
print_test_section "Wiring and safety"
run_color "builder"
assert_eq "exactly two tmux calls" "2" "$(call_count)"
assert_eq "reads the title with display-message -p '#{pane_title}'" \
    "[display-message][-p][#{pane_title}]" "$(sed -n 1p "$TMUX_LOG")"
assert_eq "sets the border style as a single argument" \
    "[set][-g][pane-active-border-style][fg=#0066ff,bg=#1a1a2e]" "$(sed -n 2p "$TMUX_LOG")"
assert_eq "prints nothing on success" "" "$OUT"

run_color "tester" SCRIPT_DIR="$TEST_TEMP_DIR/no-helpers"
assert_exit_code "runs without lib/helpers.sh" 0 "$RC"
assert_eq "fallback path still sets the color" "#facc15" "$(border_color)"

PWNED="$TEST_TEMP_DIR/pwned"
run_color "\$(touch $PWNED)\`touch $PWNED\`; tmux kill-server"
assert_file_not_exists "title text is never executed" "$PWNED"
assert_eq "injection title still makes exactly two calls" "2" "$(call_count)"
# Expanded, this would read "reviewer" (orange); as plain text it matches no role.
run_color "\$(printf rev)iewer"
assert_eq "command substitution in a title is not expanded" "$DEFAULT" "$(border_color)"

assert_file_not_exists "emits no events" "$HOME/.shipwright/events.jsonl"

print_test_results
