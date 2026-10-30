#!/usr/bin/env bash
set -u
set -o pipefail
TEST_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/git-ssh-tests.XXXXXXXX") || exit 1
ROOT=$(cd -- "$ROOT" && pwd -P) || exit 1
cleanup() {
    local resolved
    [[ -d $ROOT && ! -L $ROOT ]] || return 1
    resolved=$(cd -- "$ROOT" && pwd -P) || return 1
    [[ $resolved == "$ROOT" && $(basename -- "$resolved") == git-ssh-tests.* ]] || return 1
    rm -rf -- "$resolved"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export TEST_WORK_ROOT="$ROOT"
# Isolate Git configuration in child processes; do not modify HOME or user config.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_SSH GIT_SSH_COMMAND
total=0 failed=0
for file in "$TEST_DIR/../setup-git-ssh.sh" "$TEST_DIR/../git-platform-clone.sh" "$TEST_DIR/../lib/common.sh" "$TEST_DIR/cases.sh" "$TEST_DIR/run-tests.sh" "$TEST_DIR/run-live-tests.sh"; do
    total=$((total + 1))
    if bash -n "$file"; then printf 'PASS syntax %s\n' "$(basename -- "$file")"
    else printf 'FAIL syntax %s\n' "$(basename -- "$file")"; failed=$((failed + 1)); fi
done
for name in url_mapping invalid_urls quoting empty_passphrase encrypted_key mode_two no_overwrite profile_data alias_preservation effective_config tilde_include config_lock github_auth auth_failure clone_roundtrip clone_failure_cleanup empty_repo cleanup_guard helper_clone helper_reject_target menu_exit main_gitea main_github auth_retry repo_retry cancel_after_key repeated_setup eof_exit; do
    total=$((total + 1))
    if bash "$TEST_DIR/cases.sh" "$name" > "$ROOT/$name.log" 2>&1; then
        printf 'PASS %s\n' "$name"
    else
        printf 'FAIL %s\n' "$name"
        cat -- "$ROOT/$name.log"
        failed=$((failed + 1))
    fi
done
printf '\nRESULT total=%s passed=%s failed=%s\n' "$total" "$((total - failed))" "$failed"
[[ $failed == 0 ]]
