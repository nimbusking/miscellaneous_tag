#!/usr/bin/env bash
set -u
set -o pipefail
TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/git-global-tests.XXXXXXXX") || exit 1
ROOT=$(cd "$ROOT" && pwd -P) || exit 1
cleanup() {
    local real
    real=$(cd "$ROOT" && pwd -P) || return 1
    [[ $real == "$ROOT" && ! -L $ROOT && $(basename "$real") == git-global-tests.* ]] || return 1
    rm -rf -- "$real"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export TEST_WORK_ROOT="$ROOT"
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_SSH GIT_SSH_COMMAND GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
total=0 failed=0
for file in "$TEST_DIR"/../*.sh "$TEST_DIR"/../lib/*.sh "$TEST_DIR"/*.sh; do
    total=$((total+1))
    if bash -n "$file"; then printf 'PASS syntax %s\n' "$(basename "$file")"
    else printf 'FAIL syntax %s\n' "$(basename "$file")"; failed=$((failed+1)); fi
done
for name in url_validation quoting empty_key encrypted_key mode_two two_platforms url_forms no_fallback inherited_fallback rollback platform_update local_override migrate_single migrate_skip migrate_custom_ssh multi_remote scan_scope migrate_lock ordinary_clone clone_helper push_roundtrip push_reject existing_branch readme_cases safe_cleanup menu_exit main_gitea main_github main_skip main_cancel main_failure_rollback cmd_commit status_command existing_include_order custom_global_ssh environment_override alias_history empty_remote multiple_readme cancel_before_activation bootstrap_transport original_ssh_preserved; do
    total=$((total+1))
    if bash "$TEST_DIR/global-cases.sh" "$name" > "$ROOT/$name.log" 2>&1; then printf 'PASS %s\n' "$name"
    else printf 'FAIL %s\n' "$name"; cat "$ROOT/$name.log"; failed=$((failed+1)); fi
done
printf 'RESULT total=%s passed=%s failed=%s\n' "$total" "$((total-failed))" "$failed"
[[ $failed == 0 ]]
