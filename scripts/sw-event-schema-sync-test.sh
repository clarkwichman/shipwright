#!/usr/bin/env bash
# ╔═══════════════════════════════════════════════════════════════════════════╗
# ║  shipwright event-schema-sync test — drift report and --write behavior   ║
# ╚═══════════════════════════════════════════════════════════════════════════╝
set -euo pipefail
trap 'echo "ERROR: $BASH_SOURCE:$LINENO exited with status $?" >&2' ERR

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test-helpers.sh"
sw_test_isolate

print_test_header "Event Schema Sync Tests"

setup_test_env "sw-event-schema-sync-test"
trap 'cleanup_test_env; sw_test_teardown' EXIT

# The script derives the repo root from its own location, so run a copy inside
# a fixture repo; the real config/event-schema.json is never touched.
# Note: the copy's own header comments mention emit_event call sites, so fixtures
# register "some.type" and "type" up front and expect 2 variable-typed calls.
REPO="$TEST_TEMP_DIR/fixture"
SYNC="$REPO/scripts/sw-event-schema-sync.sh"
SCHEMA="$REPO/config/event-schema.json"

new_fixture() {
    rm -rf "$REPO"
    mkdir -p "$REPO/scripts" "$REPO/config"
    cp "$SCRIPT_DIR/sw-event-schema-sync.sh" "$SYNC"
    cat > "$REPO/scripts/sw-emitter.sh" <<'EMITTER'
#!/usr/bin/env bash
emit_event "known.type" "a=1"
emit_event "new.type" "alpha=$x" "beta=2"
emit_event "other.type"
emit_event "$dynamic_type" "x=1"
EMITTER
    cat > "$SCHEMA" <<'JSON'
{
  "version": 1,
  "event_types": {
    "known.type": { "required": ["a"], "optional": [] },
    "orphan.type": { "required": [], "optional": [] },
    "some.type": { "required": [], "optional": [] },
    "type": { "required": [], "optional": [] }
  }
}
JSON
}

run_sync() {
    local rc=0
    OUT=$(bash "$SYNC" "$@" 2>&1) || rc=$?
    return "$rc"
}

# ─── Report mode ─────────────────────────────────────────────────────────────
print_test_section "Report mode (no flags)"
new_fixture
rc=0; run_sync || rc=$?
assert_exit_code "drift exits 1" 1 "$rc"
assert_contains "lists missing type" "$OUT" "new.type"
assert_contains "lists second missing type" "$OUT" "other.type"
assert_contains "reports missing count" "$OUT" "missing    : 2"
assert_contains "reports unreferenced registered types" "$OUT" "no-call-site: 1"
assert_contains "notes variable-typed calls" "$OUT" "2 emit_event call(s) use a variable type"
assert_contains "hints at --write" "$OUT" "run with --write"
before=$(cat "$SCHEMA")
assert_eq "report mode leaves schema untouched" "$before" "$(cat "$SCHEMA")"

# ─── Write mode ──────────────────────────────────────────────────────────────
print_test_section "--write mode"
new_fixture
rc=0; run_sync --write || rc=$?
assert_exit_code "--write exits 0" 0 "$rc"
assert_contains "reports types written" "$OUT" "wrote 2 new event types"
assert_json_key "adds literal keys as optional" "$(cat "$SCHEMA")" '.event_types["new.type"].optional | join(",")' "alpha,beta"
assert_json_key "nothing marked required" "$(cat "$SCHEMA")" '.event_types["new.type"].required | length' "0"
assert_json_key "type without keys gets empty optional" "$(cat "$SCHEMA")" '.event_types["other.type"].optional | length' "0"
assert_json_key "preserves existing entry" "$(cat "$SCHEMA")" '.event_types["known.type"].required[0]' "a"
assert_json_key "keeps stale entries" "$(cat "$SCHEMA")" '.event_types | has("orphan.type")' "true"
assert_json_key "preserves other top-level keys" "$(cat "$SCHEMA")" '.version' "1"
assert_json_key "event types sorted" "$(cat "$SCHEMA")" '.event_types | keys == (keys | sort)' "true"

# ─── In-sync / idempotence ───────────────────────────────────────────────────
print_test_section "In-sync schema"
rc=0; run_sync || rc=$?
assert_exit_code "second run exits 0" 0 "$rc"
assert_contains "says schema is in sync" "$OUT" "schema is in sync"
after_first=$(cat "$SCHEMA")
rc=0; run_sync --write || rc=$?
assert_exit_code "--write when in sync exits 0" 0 "$rc"
assert_eq "--write is idempotent" "$after_first" "$(cat "$SCHEMA")"

# ─── Edge cases ──────────────────────────────────────────────────────────────
print_test_section "Edge cases"
new_fixture
# The copied script's header comments yield "some.type" and "type"; register them.
echo '{ "event_types": { "some.type": {}, "type": {} } }' > "$SCHEMA"
echo '#!/usr/bin/env bash' > "$REPO/scripts/sw-emitter.sh"
rc=0; run_sync || rc=$?
assert_exit_code "no emitters and empty schema is in sync" 0 "$rc"

new_fixture
mkdir -p "$REPO/scripts/sub"
echo 'emit_event "nested.type" "k=v"' > "$REPO/scripts/sub/nested.sh"
rc=0; run_sync --write || rc=$?
assert_json_key "picks up call sites in subdirectories" "$(cat "$SCHEMA")" '.event_types | has("nested.type")' "true"

new_fixture
printf 'not json' > "$SCHEMA"
rc=0; run_sync || rc=$?
assert_gt "malformed schema fails non-zero" "$rc" 0

print_test_results
