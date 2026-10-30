#!/usr/bin/env bash
# Real remote writes only to new retained verification branches. All global
# configuration changes are isolated to this test process and its children.
set -u
set -o pipefail
TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
source "$TEST_DIR/../lib/common.sh"
[[ $# == 4 ]] || { msg '用法：bash tests/run-live-global.sh <Gitea SSH URL> <已有Gitea私钥> <GitHub SSH URL> <已有GitHub私钥>'; exit 2; }
LIVE_NAME=${GIT_SSH_SETUP_TEST_NAME:-$(git config --global --get user.name)} || exit 1
LIVE_EMAIL=${GIT_SSH_SETUP_TEST_EMAIL:-$(git config --global --get user.email)} || exit 1
single_line "$LIVE_NAME" && valid_email "$LIVE_EMAIL" || { fail '必须提供验收提交身份。'; exit 1; }
LIVE_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/git-global-live.XXXXXXXX") || exit 1
LIVE_ROOT=$(cd "$LIVE_ROOT" && pwd -P) || exit 1
VERIFY_TEMP='' TX_ACTIVE=no
cleanup_live() {
    cleanup_owned_temp || return 1
    tx_rollback || return 1
    local real
    real=$(cd "$LIVE_ROOT" && pwd -P) || return 1
    [[ $real == "$LIVE_ROOT" && ! -L $real && $(basename "$real") == git-global-live.* ]] || return 1
    rm -rf -- "$real"
}
trap cleanup_live EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export GIT_CONFIG_GLOBAL="$LIVE_ROOT/global.gitconfig" GIT_CONFIG_NOSYSTEM=1
export GIT_SSH_SETUP_HOME="$LIVE_ROOT/state" GIT_SSH_SETUP_SSH_DIR="$LIVE_ROOT/ssh"
export GIT_SSH_SETUP_REPORT_DIR=${GIT_SSH_SETUP_REPORT_DIR:-"$TEST_DIR/../test-results/live-push"}
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_SSH GIT_SSH_COMMAND GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
preflight && global_storage || exit 1
cp "$HOME/.ssh/known_hosts" "$SSH_ROOT/known_hosts" || exit 1

prepare_platform() {
    PLATFORM=$1
    local key=$2
    COMMIT_NAME=$LIVE_NAME; COMMIT_EMAIL=$LIVE_EMAIL; SSH_USER=git
    ALIAS="$PLATFORM-global-live-$$"
    if [[ $PLATFORM == github ]]; then HOST=github.com; PORT=22; else HOST=192.168.51.51; PORT=2222; fi
    KEY_PATH=$(cd "$(dirname "$key")" && printf '%s/%s' "$(pwd -P)" "$(basename "$key")") || return 1
    [[ -f $KEY_PATH ]] || return 1
    write_profile && load_profile "$ALIAS" yes && activate_candidate || return 1
    # This commits only the isolated test wiring. The profile remains pending
    # until the actual commit/push verification has succeeded below.
    tx_commit
}
prepare_platform gitea "$2" && prepare_platform github "$4" || exit 1

passed=0
verify_platform() {
    local platform=$1 url=$2
    load_profile "$platform-global-live-$$" yes && map_repo_url "$url" || return 1
    MAPPED_URL=$url
    VERIFY_BRANCH="verification/git-global-identity-$platform-$(date +%Y%m%d-%H%M%S)-$RANDOM"
    test_auth && verify_clone || return 1
    profile_set status ready || return 1
    printf 'PASS global-live %s ordinary-clone + global-origin + no-local-identity + commit + push + independent-fetch\n' "$platform"
    printf 'GLOBAL-EVIDENCE|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "$platform" "$url" "$LAST_PUSH_BRANCH" "$LAST_PUSH_COMMIT" "$LAST_REMOTE_COMMIT" "$LAST_FETCH_COMMIT" "$LAST_README_BLOB" "$LAST_REMOTE_BLOB" "$LAST_BASE_BEFORE" "$LAST_BASE_AFTER" "$LAST_PUSH_REPORT" "$LAST_GLOBAL_NAME_SOURCE"
    passed=$((passed+1))
}
verify_platform gitea "$1" && verify_platform github "$3" || exit 1
git init --quiet "$LIVE_ROOT/unmatched"
if git -C "$LIVE_ROOT/unmatched" var GIT_AUTHOR_IDENT >/dev/null 2>&1; then fail '无匹配仓库获得了身份。'; exit 1; fi
printf 'PASS global-live unmatched repository has no fallback identity\n'
cleanup_live || exit 1
trap - EXIT
printf 'RESULT global-live passed=%s failed=0\n' "$passed"
