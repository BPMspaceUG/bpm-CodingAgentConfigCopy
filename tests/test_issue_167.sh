#!/usr/bin/env bash
# tests/test_issue_167.sh - Tests for Issue #167
#
# `cac pull` of a same-host+same-user bundle used to move the bundled
# ~/.claude/settings.json over the live one, silently dropping every hook added
# since the push (identity guard, c-bpm guards), plus env, statusLine and
# plugins. Now the live file is the base: the bundle only fills keys the live
# file lacks, hooks are a per-event union without duplicates, and nothing local
# is ever removed. Without jq or with invalid JSON the live file is left alone.
#
# Seam: bundle_extract (+ _env_write_claude_settings for the install path).
# Fixtures: tests/fixtures/settings-{local,bundle}.json (real shape).
#
# shellcheck disable=SC2317  # Test functions are invoked indirectly via run_test

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
FIXTURES="$SCRIPT_DIR/fixtures"

# shellcheck source=tests/test_framework.sh
source "$SCRIPT_DIR/test_framework.sh"
# shellcheck source=lib/logging.sh
source "$REPO_DIR/lib/logging.sh"
# shellcheck source=lib/bundle.sh
source "$REPO_DIR/lib/bundle.sh"
# shellcheck source=lib/env.sh
source "$REPO_DIR/lib/env.sh"

framework_init

HAS_JQ=false
framework_has_command jq && HAS_JQ=true

LOCAL_FIX="$FIXTURES/settings-local.json"
BUNDLE_FIX="$FIXTURES/settings-bundle.json"
SETTINGS_ENTRY=".claude/settings.json"
# shellcheck disable=SC2016  # literal $HOME, as Claude Code stores the command
GUARD='python3 $HOME/.claude/hooks/agent-identity-guard.py'
# shellcheck disable=SC2016
NEXT_STEP='bash $HOME/.claude/hooks/c-bpm-hk-next-step-guard.sh'

# ============================================================================
# Helpers
# ============================================================================

build_bundle() {
    local out_zip="$1"; shift
    local stage; stage=$(mktemp -d)
    while [[ $# -ge 2 ]]; do
        local rel="$1" src="$2"; shift 2
        mkdir -p "$stage/$(dirname "$rel")"
        cp "$src" "$stage/$rel"
    done
    rm -f "$out_zip"
    ( cd "$stage" && find . -type f -printf '%P\n' | zip -q "$out_zip" -@ )
    rm -rf "$stage"
}

make_nojq_path() {
    local dir="$1" f
    mkdir -p "$dir"
    for f in /usr/bin/* /usr/sbin/* /bin/* /sbin/*; do
        [[ -x "$f" ]] || continue
        [[ "$(basename "$f")" == "jq" ]] && continue
        [[ -e "$dir/$(basename "$f")" ]] || ln -s "$f" "$dir/$(basename "$f")"
    done
}

jqf() { jq -c "$1" "$2"; }

# Sandbox <id>: home/target with the live fixture and a same-origin bundle
# (this host, user "target") carrying the older bundle fixture.
new_sandbox() {
    local d="$TEST_TMPDIR/$1"
    mkdir -p "$d/home/target/.claude"
    cp "$LOCAL_FIX" "$d/home/target/$SETTINGS_ENTRY"
    build_bundle "$(same_zip "$d")" "$SETTINGS_ENTRY" "$BUNDLE_FIX"
    echo "$d"
}
same_zip() { echo "$1/CodingAgentConfig_$(hostname -s)_target_claude_261201-100000.zip"; }
pull() { bundle_extract "$(same_zip "$1")" "$1/home/target" "target" 2>&1; }

# Every command of every hook of event <ev>, one per line, sorted.
commands_of() { jq -r --arg ev "$1" '[.hooks[$ev][]?.hooks[]?.command] | sort[]' "$2"; }

# ============================================================================
# Tests
# ============================================================================

# 167.1 [anti-bug]: a hook only the live file has survives the pull.
test_167_1_local_hook_survives() {
    local d; d=$(new_sandbox 1671)
    local live="$d/home/target/$SETTINGS_ENTRY" out
    out=$(pull "$d") || { echo "$out"; return 1; }
    assert_contains "$GUARD" "$(commands_of PreToolUse "$live")" "identity guard still in PreToolUse" || return 1
    assert_contains "$NEXT_STEP" "$(commands_of Stop "$live")" "next-step guard still in Stop"
}

# 167.2 [anti-bug]: live env, statusLine, plugins, marketplaces and permissions
#       win over the bundle's values.
test_167_2_local_values_win() {
    local d; d=$(new_sandbox 1672)
    local live="$d/home/target/$SETTINGS_ENTRY"
    pull "$d" >/dev/null || return 1
    local key
    for key in .env.DISABLE_AUTOUPDATER .env.CLAUDE_CODE_PLUGIN_DIRS .statusLine .enabledPlugins \
               .extraKnownMarketplaces .permissions.defaultMode .permissions.allow; do
        assert_equals "$(jqf "$key" "$LOCAL_FIX")" "$(jqf "$key" "$live")" "$key stays local" || return 1
    done
}

# 167.3: what only the bundle has is filled in (keys and hook entries).
test_167_3_bundle_only_filled_in() {
    local d; d=$(new_sandbox 1673)
    local live="$d/home/target/$SETTINGS_ENTRY"
    pull "$d" >/dev/null || return 1
    assert_equals '"dark"' "$(jqf '.theme' "$live")" "bundle-only top-level key added" || return 1
    assert_equals '"1"' "$(jqf '.env.BUNDLE_ONLY_ENV_FIXTURE' "$live")" "bundle-only nested key added" || return 1
    assert_contains "bundle-only-prompt-FIXTURE" "$(commands_of UserPromptSubmit "$live")" "bundle-only event added" || return 1
    assert_contains "bundle-only-stop-FIXTURE" "$(commands_of Stop "$live")" "bundle-only command added"
}

# 167.4 [anti-bug]: no hook command is duplicated, also on repeated pulls.
test_167_4_no_duplicates_on_repeat() {
    local d; d=$(new_sandbox 1674)
    local live="$d/home/target/$SETTINGS_ENTRY"
    pull "$d" >/dev/null || return 1
    local first; first=$(cat "$live")
    pull "$d" >/dev/null || return 1
    assert_equals "$first" "$(cat "$live")" "second pull changes nothing" || return 1
    local ev dups
    for ev in PreToolUse Stop UserPromptSubmit; do
        dups=$(commands_of "$ev" "$live" | uniq -d)
        assert_equals "" "$dups" "no duplicate command in $ev" || return 1
    done
}

# 167.5 [anti-bug]: nothing the live file has is removed (every leaf path stays).
test_167_5_nothing_local_removed() {
    local d; d=$(new_sandbox 1675)
    local live="$d/home/target/$SETTINGS_ENTRY"
    pull "$d" >/dev/null || return 1
    local missing
    missing=$(jq -n --slurpfile l "$LOCAL_FIX" --slurpfile m "$live" \
        '[$l[0] | paths(scalars)] - [$m[0] | paths(scalars)] | length')
    assert_equals 0 "$missing" "every local leaf path still present"
}

# 167.6: the pull says what it added and that nothing local was removed; backup kept.
test_167_6_reports_and_backs_up() {
    local d; d=$(new_sandbox 1676)
    local out; out=$(pull "$d") || return 1
    assert_contains "merged" "$out" "merge reported" || return 1
    assert_contains "nothing local removed" "$out" "no-removal stated" || return 1
    assert_contains "theme" "$out" "added key named" || return 1
    assert_contains "2 hook" "$out" "added hook count named" || return 1
    local backups; backups=$(find "$d/home/target/.claude" -maxdepth 1 -name "settings.json.backup*" | wc -l)
    assert_equals 1 "$backups" "one backup written" || return 1
    assert_equals "600" "$(stat -c '%a' "$d/home/target/$SETTINGS_ENTRY")" "mode 600"
}

# 167.7: no live file -> the bundle's file is installed as before.
test_167_7_no_local_installs() {
    local d; d=$(new_sandbox 1677)
    rm -f "$d/home/target/$SETTINGS_ENTRY"
    pull "$d" >/dev/null || return 1
    assert_equals "$(cat "$BUNDLE_FIX")" "$(cat "$d/home/target/$SETTINGS_ENTRY")" "bundle file installed"
}

# 167.8 [anti-bug]: invalid live JSON is left alone and the reason is printed.
test_167_8_invalid_local_kept() {
    local d; d=$(new_sandbox 1678)
    printf '{"hooks": {"PreToolUse": ' > "$d/home/target/$SETTINGS_ENTRY"
    local before; before=$(cat "$d/home/target/$SETTINGS_ENTRY")
    local out rc=0; out=$(pull "$d") || rc=$?
    assert_equals 0 "$rc" "extract exit status" || { echo "$out"; return 1; }
    assert_equals "$before" "$(cat "$d/home/target/$SETTINGS_ENTRY")" "live file unchanged" || return 1
    assert_contains "not valid JSON" "$out" "reason named"
}

# 167.9 [anti-bug]: invalid bundled JSON leaves the live file alone.
test_167_9_invalid_bundle_kept_local() {
    local d; d=$(new_sandbox 1679)
    printf '{"hooks": ' > "$d/bundle-corrupt.json"
    build_bundle "$(same_zip "$d")" "$SETTINGS_ENTRY" "$d/bundle-corrupt.json"
    local out; out=$(pull "$d") || return 1
    assert_equals "$(cat "$LOCAL_FIX")" "$(cat "$d/home/target/$SETTINGS_ENTRY")" "live file unchanged" || return 1
    assert_contains "not valid JSON" "$out" "reason named"
}

# 167.10 [anti-bug]: without jq the live file is never replaced.
test_167_10_no_jq_keeps_local() {
    local d; d=$(new_sandbox 16710)
    make_nojq_path "$d/bin"
    local out rc=0
    out=$(PATH="$d/bin" bundle_extract "$(same_zip "$d")" "$d/home/target" "target" 2>&1) || rc=$?
    assert_equals 0 "$rc" "extract exit status" || { echo "$out"; return 1; }
    assert_equals "$(cat "$LOCAL_FIX")" "$(cat "$d/home/target/$SETTINGS_ENTRY")" "live file unchanged" || return 1
    assert_contains "jq" "$out" "reason names jq"
}

# 167.11: a foreign bundle still skips settings.json entirely (#46).
test_167_11_foreign_bundle_skips() {
    local d; d=$(new_sandbox 16711)
    local zip="$d/CodingAgentConfig_SRCHOST_target_claude_261201-100000.zip"
    build_bundle "$zip" "$SETTINGS_ENTRY" "$BUNDLE_FIX"
    local out; out=$(bundle_extract "$zip" "$d/home/target" "target" 2>&1) || return 1
    assert_equals "$(cat "$LOCAL_FIX")" "$(cat "$d/home/target/$SETTINGS_ENTRY")" "live file unchanged" || return 1
    assert_contains "skipped (host-specific)" "$out" "skip reported"
}

# 167.12 [anti-bug]: the install path (`cac env install claude`) keeps hooks.
test_167_12_env_install_keeps_hooks() {
    local d="$TEST_TMPDIR/16712"; mkdir -p "$d"
    cp "$LOCAL_FIX" "$d/settings.json"
    _env_write_claude_settings '{"env":{"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS":"1"},"teammateMode":"tmux"}' "$d/settings.json" >/dev/null 2>&1 || return 1
    assert_equals "$(jqf '.hooks' "$LOCAL_FIX")" "$(jqf '.hooks' "$d/settings.json")" "hooks unchanged" || return 1
    assert_equals '"1"' "$(jqf '.env.CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS' "$d/settings.json")" "snippet applied"
}

# 167.13 [anti-bug]: a hook without a command (type "prompt") is not duplicated.
test_167_13_commandless_hook_not_duplicated() {
    local d; d=$(new_sandbox 16713)
    local live="$d/home/target/$SETTINGS_ENTRY"
    jq '.hooks.Stop[0].hooks += [{"type": "prompt", "prompt": "FIXTURE prompt"}]' "$LOCAL_FIX" > "$live"
    jq '.hooks.Stop = [{"hooks": [{"type": "prompt", "prompt": "FIXTURE prompt"}]}]' "$BUNDLE_FIX" > "$d/b.json"
    build_bundle "$(same_zip "$d")" "$SETTINGS_ENTRY" "$d/b.json"
    pull "$d" >/dev/null || return 1
    assert_equals 1 "$(jq '[.hooks.Stop[].hooks[] | select(.type == "prompt")] | length' "$live")" "prompt hook once"
}

# 167.14 [anti-bug]: one setting is never assembled from two files: statusLine
#        and a marketplace entry stay as the live file has them.
test_167_14_settings_not_mixed() {
    local d; d=$(new_sandbox 16714)
    local live="$d/home/target/$SETTINGS_ENTRY"
    jq '.statusLine = {"type": "command", "command": "bash /old/statusline-FIXTURE.sh", "padding": 2}
        | .extraKnownMarketplaces = {"mattpocock": {"source": {"source": "git", "url": "FIXTURE"}, "autoUpdate": true}}' \
        "$BUNDLE_FIX" > "$d/b.json"
    build_bundle "$(same_zip "$d")" "$SETTINGS_ENTRY" "$d/b.json"
    pull "$d" >/dev/null || return 1
    assert_equals "$(jqf '.statusLine' "$LOCAL_FIX")" "$(jqf '.statusLine' "$live")" "statusLine stays whole" || return 1
    assert_equals "$(jqf '.extraKnownMarketplaces' "$LOCAL_FIX")" "$(jqf '.extraKnownMarketplaces' "$live")" "marketplace entry stays whole"
}

# 167.15: unexpected hook shapes keep the live file and name the reason.
test_167_15_bad_hook_shape_named() {
    local d; d=$(new_sandbox 16715)
    jq '.hooks.Stop = {"not": "an array"}' "$BUNDLE_FIX" > "$d/b.json"
    build_bundle "$(same_zip "$d")" "$SETTINGS_ENTRY" "$d/b.json"
    local out; out=$(pull "$d") || return 1
    assert_equals "$(cat "$LOCAL_FIX")" "$(cat "$d/home/target/$SETTINGS_ENTRY")" "live file unchanged" || return 1
    assert_contains "unexpected shape" "$out" "reason named"
}

run_test_if "$HAS_JQ" "167.1 local hook survives a same-origin pull"        test_167_1_local_hook_survives "jq not installed"
run_test_if "$HAS_JQ" "167.2 local values win over the bundle"              test_167_2_local_values_win "jq not installed"
run_test_if "$HAS_JQ" "167.3 bundle-only keys and hooks are filled in"      test_167_3_bundle_only_filled_in "jq not installed"
run_test_if "$HAS_JQ" "167.4 no duplicate hooks, repeated pull is a no-op"  test_167_4_no_duplicates_on_repeat "jq not installed"
run_test_if "$HAS_JQ" "167.5 nothing local is removed"                      test_167_5_nothing_local_removed "jq not installed"
run_test_if "$HAS_JQ" "167.6 pull reports additions, backup kept"           test_167_6_reports_and_backs_up "jq not installed"
run_test_if "$HAS_JQ" "167.7 no live file installs the bundle's"            test_167_7_no_local_installs "jq not installed"
run_test_if "$HAS_JQ" "167.8 invalid live JSON left alone"                  test_167_8_invalid_local_kept "jq not installed"
run_test_if "$HAS_JQ" "167.9 invalid bundled JSON keeps the live file"      test_167_9_invalid_bundle_kept_local "jq not installed"
run_test "167.10 no jq: live file never replaced"                           test_167_10_no_jq_keeps_local
run_test_if "$HAS_JQ" "167.11 foreign bundle still skips settings.json"     test_167_11_foreign_bundle_skips "jq not installed"
run_test_if "$HAS_JQ" "167.12 env install path keeps hooks"                 test_167_12_env_install_keeps_hooks "jq not installed"
run_test_if "$HAS_JQ" "167.13 commandless hook is not duplicated"           test_167_13_commandless_hook_not_duplicated "jq not installed"
run_test_if "$HAS_JQ" "167.14 statusLine and marketplaces are not mixed"     test_167_14_settings_not_mixed "jq not installed"
run_test_if "$HAS_JQ" "167.15 unexpected hook shape is named, file kept"     test_167_15_bad_hook_shape_named "jq not installed"

framework_report
