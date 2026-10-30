#!/usr/bin/env bash
set -euo pipefail
TEST_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
APP_DIR=$(cd -- "$TEST_DIR/.." && pwd -P)
source "$APP_DIR/lib/common.sh"
CASE_ROOT=$(mktemp -d "$TEST_WORK_ROOT/case.XXXXXXXX")
export GIT_SSH_SETUP_HOME="$CASE_ROOT/config with spaces"
export GIT_SSH_SETUP_SSH_DIR="$CASE_ROOT/ssh with spaces"
export TMPDIR="$CASE_ROOT/temp"
mkdir -p -- "$TMPDIR" "$CASE_ROOT/bin"
export PATH="$CASE_ROOT/bin:$PATH"
VERIFY_TEMP=''
die() { printf 'ASSERTION FAILED: %s\n' "$*" >&2; exit 1; }
eq() { [[ $1 == "$2" ]] || die "expected <$2>, got <$1>"; }
reject() { if "$@"; then die "unexpected success: $*"; fi; }

base_profile() {
    preflight; init_storage
    PLATFORM=gitea; HOST=192.168.51.51; PORT=2222; SSH_USER=git
    ALIAS=gitea-test-123; COMMIT_NAME='Fixture User'; COMMIT_EMAIL=fixture@example.invalid
    mkdir -p -- "$SSH_ROOT/git-ssh-setup/test"
    KEY_PATH="$SSH_ROOT/git-ssh-setup/test/id_ed25519"
    generate_key 1
    write_profile
    load_profile "$ALIAS" yes
}

fake_server() {
    export TEST_SERVER="$CASE_ROOT/remote.git" TEST_AUTH_MODE=gitea TEST_TRANSPORT_FAIL=0
    git init --quiet --bare "$TEST_SERVER"
    git --git-dir="$TEST_SERVER" symbolic-ref HEAD refs/heads/main
    git init --quiet "$CASE_ROOT/seed"
    git -C "$CASE_ROOT/seed" symbolic-ref HEAD refs/heads/main
    printf 'fixture\n' > "$CASE_ROOT/seed/README.txt"
    git -C "$CASE_ROOT/seed" add README.txt
    git -C "$CASE_ROOT/seed" -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet -m fixture
    git -C "$CASE_ROOT/seed" push --quiet "$TEST_SERVER" main
    cat > "$CASE_ROOT/bin/ssh" <<'FAKE'
#!/usr/bin/env bash
set -eu
auth=no
last=''
for arg in "$@"; do
    [[ $arg != -T ]] || auth=yes
    last=$arg
done
if [[ $auth == yes ]]; then
    if [[ -n ${TEST_AUTH_ONCE_FILE:-} && -f $TEST_AUTH_ONCE_FILE ]]; then
        rm -f -- "$TEST_AUTH_ONCE_FILE"
        echo 'Permission denied (publickey).' >&2
        exit 255
    fi
    case ${TEST_AUTH_MODE:-gitea} in
        github) echo "Hi fixture! You've successfully authenticated, but GitHub does not provide shell access." >&2; exit 1 ;;
        failure) echo 'Permission denied (publickey).' >&2; exit 255 ;;
        github_bad_one) echo 'Something failed.' >&2; exit 1 ;;
        *) echo "Hi fixture! You've successfully authenticated with the key named fixture."; exit 0 ;;
    esac
fi
if [[ -n ${TEST_TRANSPORT_ONCE_FILE:-} && -f $TEST_TRANSPORT_ONCE_FILE ]]; then
    rm -f -- "$TEST_TRANSPORT_ONCE_FILE"
    exit 255
fi
[[ ${TEST_TRANSPORT_FAIL:-0} == 0 ]] || exit 255
[[ $last == git-upload-pack* ]] || { echo 'Unexpected SSH command' >&2; exit 2; }
exec git upload-pack "$TEST_SERVER"
FAKE
    chmod +x "$CASE_ROOT/bin/ssh"
}

url_mapping() {
    HOST=192.168.51.51 PORT=2222 SSH_USER=git ALIAS=gitea-test
    map_repo_url ssh://git@192.168.51.51:2222/nimbusking/repo.git
    eq "$MAPPED_URL" ssh://git@gitea-test:2222/nimbusking/repo.git
    map_repo_url git@192.168.51.51:nimbusking/repo.git
    eq "$MAPPED_URL" ssh://git@gitea-test:2222/nimbusking/repo.git
    HOST=github.com PORT=22 ALIAS=github-test
    map_repo_url git@GitHub.com:owner/repo.git
    eq "$MAPPED_URL" ssh://git@github-test:22/owner/repo.git
    map_repo_url ssh://git@github-test:22/owner/repo.git
}

invalid_urls() {
    HOST=github.com PORT=22 SSH_USER=git ALIAS=github-test
    local url
    for url in https://github.com/owner/repo.git git@evil.example:owner/repo.git ssh://git@github.com:443/owner/repo.git ssh://root@github.com/owner/repo.git git@github.com:../repo git@github.com:owner/./repo git@github.com:/absolute git@github.com:owner//repo 'git@github.com:$(touch_bad)' 'git@github.com:owner/repo;false' '--upload-pack=bad' 'git@github.com:owner/repo with spaces'; do reject map_repo_url "$url"; done
    reject valid_port 0; reject valid_port 65536; reject valid_port 999999999999999; reject valid_port -22
    valid_port 00022
    reject valid_host '-oProxyCommand=bad'
    reject valid_email 'bad value@example.com'
}

quoting() {
    local value='a b " c $() ` echo d \ e' quoted result
    quoted=$(quote_sh "$value")
    result=$(bash -c "printf '%s' $quoted")
    eq "$result" "$value"
}

empty_passphrase() {
    base_profile
    ssh-keygen -y -P '' -f "$KEY_PATH" > "$CASE_ROOT/derived.pub"
    eq "$(cut -d ' ' -f1-2 "$KEY_PATH.pub")" "$(cut -d ' ' -f1-2 "$CASE_ROOT/derived.pub")"
    reject ssh-keygen -y -P '""' -f "$KEY_PATH.nonexistent"
}

encrypted_key() {
    local key="$CASE_ROOT/encrypted"
    ssh-keygen -q -t ed25519 -N 'test-only pass phrase' -f "$key"
    reject ssh-keygen -y -P '' -f "$key"
    ssh-keygen -y -P 'test-only pass phrase' -f "$key" > /dev/null
}

mode_two() {
    COMMIT_EMAIL=fixture@example.invalid KEY_PATH="$CASE_ROOT/key"
    ssh-keygen() {
        local arg
        for arg in "$@"; do [[ $arg != -N ]] || die 'encrypted mode must delegate passphrase entry'; done
        touch "$KEY_PATH" "$KEY_PATH.pub"
    }
    generate_key 2
}

no_overwrite() {
    base_profile
    cp "$KEY_PATH" "$CASE_ROOT/key.before"
    reject generate_key 1
    cmp "$KEY_PATH" "$CASE_ROOT/key.before"
    reject write_profile
}

profile_data() {
    base_profile
    COMMIT_NAME='name $(do-not-execute) "quoted"'
    profile_set name "$COMMIT_NAME"
    load_profile "$ALIAS" yes
    eq "$COMMIT_NAME" 'name $(do-not-execute) "quoted"'
    reject load_profile ../escape yes
    reject load_profile "$ALIAS"
    profile_set status ready
    load_profile "$ALIAS"
    reject map_repo_url git@another.example:owner/repo.git
}

alias_preservation() {
    base_profile
    printf 'Host github.com\n    User git\n    IdentityFile ~/.ssh/original\nHost 192.168.51.51\n    Port 2222\n' > "$SSH_ROOT/config"
    cp "$SSH_ROOT/config" "$CASE_ROOT/config.before"
    publish_alias
    tail -n +3 "$SSH_ROOT/config" > "$CASE_ROOT/config.after-body"
    cmp "$CASE_ROOT/config.before" "$CASE_ROOT/config.after-body"
    cp "$SSH_ROOT/config" "$CASE_ROOT/once"
    publish_alias
    cmp "$SSH_ROOT/config" "$CASE_ROOT/once"
    local backups=("$SSH_ROOT"/config.bak.*)
    eq "${#backups[@]}" 1
    cmp "${backups[0]}" "$CASE_ROOT/config.before"
}

effective_config() {
    base_profile
    printf 'Host github.com\n    User git\n    IdentityFile ~/.ssh/original\nHost 192.168.51.51\n    Port 2222\n' > "$SSH_ROOT/config"
    publish_alias
    ssh -G -F "$SSH_ROOT/config" github.com > "$CASE_ROOT/github.effective"
    grep -qx 'hostname github.com' "$CASE_ROOT/github.effective"
    grep -qx 'identityfile ~/.ssh/original' "$CASE_ROOT/github.effective"
    ssh -G -F "$SSH_ROOT/config" "$ALIAS" > "$CASE_ROOT/alias.effective"
    grep -qx 'hostname 192.168.51.51' "$CASE_ROOT/alias.effective"
    grep -qx 'port 2222' "$CASE_ROOT/alias.effective"
    ssh -G -F "$PROFILE_SSH_CONFIG" "$ALIAS" > "$CASE_ROOT/dedicated.effective"
    eq "$(grep -c '^identityfile ' "$CASE_ROOT/dedicated.effective")" 1
}

tilde_include() {
    local test_home_root home_canonical native_ssh
    home_canonical=$(cd -- "$HOME" && pwd -P)
    test_home_root=$(mktemp -d "$home_canonical/.git-ssh-test.XXXXXXXX")
    cleanup_test_home() {
        local actual
        actual=$(cd -- "$test_home_root" && pwd -P) || return 1
        [[ ! -L $test_home_root && $actual == "$test_home_root" && $(dirname "$actual") == "$home_canonical" && $(basename "$actual") == .git-ssh-test.* ]] || return 1
        rm -rf -- "$actual"
    }
    # EXIT trap runs after this function's locals leave scope, so clean up here
    # explicitly on both success and failure.
    GIT_SSH_SETUP_HOME="$test_home_root"
    base_profile
    publish_alias
    grep -q '^Include "~/' "$SSH_ROOT/config" || { cleanup_test_home; return 1; }
    ssh -G -F "$SSH_ROOT/config" "$ALIAS" > "$CASE_ROOT/tilde.effective"
    grep -qx 'hostname 192.168.51.51' "$CASE_ROOT/tilde.effective" || { cleanup_test_home; return 1; }
    native_ssh=$(cygpath -u "${WINDIR:-C:/Windows}/System32/OpenSSH/ssh.exe")
    "$native_ssh" -G -F "$SSH_ROOT/config" "$ALIAS" | tr -d '\r' > "$CASE_ROOT/native.effective"
    grep -qx 'hostname 192.168.51.51' "$CASE_ROOT/native.effective" || { cleanup_test_home; return 1; }
    cleanup_test_home
}

config_lock() {
    base_profile
    printf 'Host github.com\n    User git\n' > "$SSH_ROOT/config"
    cp "$SSH_ROOT/config" "$CASE_ROOT/config.before"
    mkdir "$SSH_ROOT/.git-ssh-setup-config.lock"
    reject publish_alias
    cmp "$SSH_ROOT/config" "$CASE_ROOT/config.before"
}

github_auth() {
    fake_server; base_profile
    PLATFORM=github TEST_AUTH_MODE=github
    test_auth
    TEST_AUTH_MODE=github_bad_one
    reject test_auth
}

auth_failure() {
    fake_server; base_profile
    TEST_AUTH_MODE=failure
    reject test_auth
}

clone_roundtrip() {
    fake_server; base_profile
    map_repo_url ssh://git@192.168.51.51:2222/owner/repo.git
    run_git ls-remote -- "$MAPPED_URL" > "$CASE_ROOT/refs"
    grep refs/heads/main "$CASE_ROOT/refs"
    verify_clone
    eq "$VERIFY_TEMP" ''
    eq "$(find "$TMPDIR" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" 0
}

clone_failure_cleanup() {
    fake_server; base_profile
    map_repo_url git@192.168.51.51:owner/repo.git
    TEST_TRANSPORT_FAIL=1
    reject verify_clone
    eq "$VERIFY_TEMP" ''
    eq "$(find "$TMPDIR" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" 0
}

empty_repo() {
    fake_server; base_profile
    TEST_SERVER="$CASE_ROOT/empty.git"
    git init --quiet --bare "$TEST_SERVER"
    map_repo_url git@192.168.51.51:owner/empty.git
    verify_clone > "$CASE_ROOT/empty.log" 2>&1
    grep '没有分支可执行 pull' "$CASE_ROOT/empty.log"
    eq "$VERIFY_TEMP" ''
}

cleanup_guard() {
    mkdir "$CASE_ROOT/unrelated"
    touch "$CASE_ROOT/unrelated/.git-ssh-setup-owned" "$CASE_ROOT/unrelated/keep"
    VERIFY_TEMP="$CASE_ROOT/unrelated" VERIFY_PARENT="$CASE_ROOT"
    reject cleanup_owned_temp
    [[ -f $CASE_ROOT/unrelated/keep ]]
    VERIFY_TEMP=''
}

helper_clone() {
    fake_server; base_profile
    profile_set status ready
    bash "$APP_DIR/git-platform-clone.sh" "$ALIAS" git@192.168.51.51:owner/repo.git "$CASE_ROOT/development with spaces"
    local repo="$CASE_ROOT/development with spaces"
    eq "$(git -C "$repo" config --local user.name)" "$COMMIT_NAME"
    eq "$(git -C "$repo" config --local user.email)" "$COMMIT_EMAIL"
    eq "$(git -C "$repo" config --local core.sshCommand)" "$SSH_COMMAND"
    git -C "$repo" pull --ff-only
    [[ -z $(git -C "$repo" status --porcelain) ]]
    bash "$APP_DIR/git-platform-clone.sh" --list | grep "$ALIAS"
}

helper_reject_target() {
    fake_server; base_profile
    profile_set status ready
    mkdir "$CASE_ROOT/existing"; printf keep > "$CASE_ROOT/existing/keep"
    reject bash "$APP_DIR/git-platform-clone.sh" "$ALIAS" git@192.168.51.51:owner/repo.git "$CASE_ROOT/existing"
    eq "$(cat "$CASE_ROOT/existing/keep")" keep
    reject bash "$APP_DIR/git-platform-clone.sh" "$ALIAS" git@evil.example:owner/repo.git "$CASE_ROOT/new"
    [[ ! -e $CASE_ROOT/new ]]
}

menu_exit() {
    printf 'garbage\n0\n' | bash "$APP_DIR/setup-git-ssh.sh"
    [[ ! -e $GIT_SSH_SETUP_HOME && ! -e $GIT_SSH_SETUP_SSH_DIR ]]
}

main_gitea() {
    fake_server
    printf '1\n\n\n\nFixture Gitea\ngitea@example.invalid\n\n1\n\nssh://git@192.168.51.51:2222/owner/repo.git\n0\n' | bash "$APP_DIR/setup-git-ssh.sh" > "$CASE_ROOT/main.log" 2>&1
    grep '配置及实际 clone 验证全部完成' "$CASE_ROOT/main.log"
    local profiles=("$GIT_SSH_SETUP_HOME"/profiles/*.conf)
    eq "${#profiles[@]}" 1
    eq "$(git config --file "${profiles[0]}" --get setup.status)" ready
    eq "$(git config --file "${profiles[0]}" --get setup.email)" gitea@example.invalid
    eq "$(find "$TMPDIR" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" 0
}

main_github() {
    fake_server
    TEST_AUTH_MODE=github
    printf '2\n\n\n\nFixture GitHub\ngithub@example.invalid\n1\n\ngit@github.com:owner/repo.git\n0\n' | bash "$APP_DIR/setup-git-ssh.sh" > "$CASE_ROOT/main.log" 2>&1
    grep '配置及实际 clone 验证全部完成' "$CASE_ROOT/main.log"
    local profiles=("$GIT_SSH_SETUP_HOME"/profiles/*.conf)
    eq "$(git config --file "${profiles[0]}" --get setup.platform)" github
    eq "$(git config --file "${profiles[0]}" --get setup.status)" ready
}

auth_retry() {
    fake_server
    export TEST_AUTH_ONCE_FILE="$CASE_ROOT/auth-fail-once"
    touch "$TEST_AUTH_ONCE_FILE"
    printf '1\n\n\n\nFixture\nfixture@example.invalid\n\n1\n\n1\ngit@192.168.51.51:owner/repo.git\n0\n' | bash "$APP_DIR/setup-git-ssh.sh" > "$CASE_ROOT/main.log" 2>&1
    grep '认证未通过' "$CASE_ROOT/main.log"
    grep '配置及实际 clone 验证全部完成' "$CASE_ROOT/main.log"
}

repo_retry() {
    fake_server
    export TEST_TRANSPORT_ONCE_FILE="$CASE_ROOT/transport-fail-once"
    touch "$TEST_TRANSPORT_ONCE_FILE"
    printf '1\n\n\n\nFixture\nfixture@example.invalid\n\n1\n\ngit@192.168.51.51:owner/repo.git\ngit@192.168.51.51:owner/repo.git\n0\n' | bash "$APP_DIR/setup-git-ssh.sh" > "$CASE_ROOT/main.log" 2>&1
    grep '验证未通过，可修正' "$CASE_ROOT/main.log"
    grep '配置及实际 clone 验证全部完成' "$CASE_ROOT/main.log"
}

cancel_after_key() {
    fake_server
    printf '1\n\n\n\nFixture\nfixture@example.invalid\n\n1\nq\n0\n' | bash "$APP_DIR/setup-git-ssh.sh" > "$CASE_ROOT/main.log" 2>&1
    local profiles=("$GIT_SSH_SETUP_HOME"/profiles/*.conf)
    eq "${#profiles[@]}" 1
    eq "$(git config --file "${profiles[0]}" --get setup.status)" pending
    [[ ! -e $GIT_SSH_SETUP_SSH_DIR/config ]]
    reject bash "$APP_DIR/git-platform-clone.sh" "$(basename "${profiles[0]}" .conf)" git@192.168.51.51:owner/repo.git "$CASE_ROOT/cancelled"
}

repeated_setup() {
    fake_server
    local round
    for round in 1 2; do
        printf '1\n\n\n\nFixture\nfixture@example.invalid\n\n1\n\ngit@192.168.51.51:owner/repo.git\n0\n' | bash "$APP_DIR/setup-git-ssh.sh" > "$CASE_ROOT/round$round.log" 2>&1
        grep '配置及实际 clone 验证全部完成' "$CASE_ROOT/round$round.log"
    done
    local profiles=("$GIT_SSH_SETUP_HOME"/profiles/*.conf)
    eq "${#profiles[@]}" 2
    local key1 key2
    key1=$(git config --file "${profiles[0]}" --get setup.key)
    key2=$(git config --file "${profiles[1]}" --get setup.key)
    [[ $key1 != "$key2" && -f $key1 && -f $key2 ]]
    reject cmp -s "$key1.pub" "$key2.pub"
    eq "$(grep -c '^Include ' "$GIT_SSH_SETUP_SSH_DIR/config")" 2
}

eof_exit() {
    printf '1\n' | bash "$APP_DIR/setup-git-ssh.sh"
    [[ ! -d $GIT_SSH_SETUP_HOME/profiles ]] || eq "$(find "$GIT_SSH_SETUP_HOME/profiles" -type f | wc -l | tr -d ' ')" 0
}

case ${1:-} in
    url_mapping|invalid_urls|quoting|empty_passphrase|encrypted_key|mode_two|no_overwrite|profile_data|alias_preservation|effective_config|tilde_include|config_lock|github_auth|auth_failure|clone_roundtrip|clone_failure_cleanup|empty_repo|cleanup_guard|helper_clone|helper_reject_target|menu_exit|main_gitea|main_github|auth_retry|repo_retry|cancel_after_key|repeated_setup|eof_exit) "$1" ;;
    *) die 'unknown test case' ;;
esac
