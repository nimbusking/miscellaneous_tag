#!/usr/bin/env bash
# Read-only remote tests. Reuses existing keys; does not register or rotate keys.
set -u
set -o pipefail
TEST_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
source "$TEST_DIR/../lib/common.sh"
[[ $# == 4 ]] || { msg '用法：bash tests/run-live-tests.sh <Gitea SSH URL> <现有Gitea私钥路径> <GitHub SSH URL> <现有GitHub私钥路径>'; exit 2; }
LIVE_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/git-ssh-live.XXXXXXXX") || exit 1
LIVE_ROOT=$(cd -- "$LIVE_ROOT" && pwd -P) || exit 1
VERIFY_TEMP=''
cleanup_live() {
    cleanup_owned_temp || return 1
    local resolved
    resolved=$(cd -- "$LIVE_ROOT" && pwd -P) || return 1
    [[ $resolved == "$LIVE_ROOT" && ! -L $LIVE_ROOT && $(basename -- "$resolved") == git-ssh-live.* ]] || return 1
    rm -rf -- "$resolved"
}
trap cleanup_live EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export GIT_SSH_SETUP_HOME="$LIVE_ROOT/config"
export GIT_SSH_SETUP_SSH_DIR="$LIVE_ROOT/ssh"
preflight && init_storage || exit 1
# Copy only public host fingerprints. Never copy, read into a shell variable, or
# change the existing private keys. SSH itself reads them for authentication.
if [[ -f $HOME/.ssh/known_hosts ]]; then cp -- "$HOME/.ssh/known_hosts" "$SSH_ROOT/known_hosts" || exit 1; fi
passed=0
live_platform() {
    PLATFORM=$1
    local url=$2 key=$3
    KEY_PATH=$(cd -- "$(dirname -- "$key")" && printf '%s/%s' "$(pwd -P)" "$(basename -- "$key")") || return 1
    [[ -f $KEY_PATH ]] || { fail '现有私钥不存在。'; return 1; }
    if [[ $PLATFORM == gitea ]]; then HOST=192.168.51.51; PORT=2222
    else HOST=github.com; PORT=22; fi
    SSH_USER=git; ALIAS="$PLATFORM-live-$$"
    COMMIT_NAME='SSH verification only'; COMMIT_EMAIL=ssh-verification@example.invalid
    write_profile && load_profile "$ALIAS" yes && map_repo_url "$url" || return 1
    test_auth && run_git ls-remote -- "$MAPPED_URL" </dev/null && verify_clone || return 1
    printf 'PASS live %s auth + ls-remote + clone + identity + fsck + pull + cleanup\n' "$PLATFORM"
    passed=$((passed + 1))
}
live_platform gitea "$1" "$2" || exit 1
live_platform github "$3" "$4" || exit 1
cleanup_live || exit 1
trap - EXIT
printf 'RESULT live passed=%s failed=0\n' "$passed"
