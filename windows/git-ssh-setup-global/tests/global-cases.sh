#!/usr/bin/env bash
set -euo pipefail
TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
APP_DIR=$(cd "$TEST_DIR/.." && pwd -P)
source "$APP_DIR/lib/common.sh"
CASE_ROOT=$(mktemp -d "$TEST_WORK_ROOT/case.XXXXXXXX")
export GIT_SSH_SETUP_HOME="$CASE_ROOT/state with spaces" GIT_SSH_SETUP_SSH_DIR="$CASE_ROOT/ssh"
export GIT_CONFIG_GLOBAL="$CASE_ROOT/user.gitconfig" GIT_CONFIG_NOSYSTEM=1 TMPDIR="$CASE_ROOT/temp"
mkdir -p "$TMPDIR" "$CASE_ROOT/bin"
export PATH="$CASE_ROOT/bin:$PATH"
VERIFY_TEMP='' TX_ACTIVE=no
die() { printf 'ASSERTION FAILED: %s\n' "$*" >&2; exit 1; }
eq() { [[ $1 == "$2" ]] || die "expected <$2>, got <$1>"; }
reject() { if "$@"; then die "unexpected success: $*"; fi; }

storage() { preflight; global_storage; }
seed_profile() {
    local platform=$1 id=$2 name=$3 email=$4
    storage
    PLATFORM=$platform; ALIAS=$id; COMMIT_NAME=$name; COMMIT_EMAIL=$email; SSH_USER=git
    if [[ $platform == github ]]; then HOST=github.com; PORT=22; else HOST=192.168.51.51; PORT=2222; fi
    mkdir -p "$SSH_ROOT/git-ssh-setup/$id"
    KEY_PATH="$SSH_ROOT/git-ssh-setup/$id/id_ed25519"
    generate_key 1; write_profile; load_profile "$id" yes
}
activate() { activate_candidate; profile_set status ready; tx_commit; }
gitea() { seed_profile gitea gitea-account-b 'Account B' b@example.invalid; activate; }
github() { seed_profile github github-account-a 'Account A' a@example.invalid; activate; }
new_repo() { git init --quiet "$1"; git -C "$1" remote add origin "$2"; }
identity_is() {
    local repo=$1 name=$2 email=$3
    eq "$(git -C "$repo" config --get user.name)" "$name"
    eq "$(git -C "$repo" config --get user.email)" "$email"
    reject git -C "$repo" config --local --get user.name
    reject git -C "$repo" config --local --get user.email
    git -C "$repo" var GIT_AUTHOR_IDENT | grep -F "$name <$email>"
}

server() {
    export TEST_SERVER="$CASE_ROOT/remote.git" TEST_AUTH_MODE=gitea TEST_PUSH_FAIL=0 TEST_TRANSPORT_FAIL=0
    git init --quiet --bare "$TEST_SERVER"
    git --git-dir="$TEST_SERVER" symbolic-ref HEAD refs/heads/main
    git init --quiet "$CASE_ROOT/seed"
    git -C "$CASE_ROOT/seed" symbolic-ref HEAD refs/heads/main
    printf 'fixture\n' > "$CASE_ROOT/seed/README.md"
    git -C "$CASE_ROOT/seed" add README.md
    git -C "$CASE_ROOT/seed" -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet -m fixture
    git -C "$CASE_ROOT/seed" push --quiet "$TEST_SERVER" main
    cat > "$CASE_ROOT/bin/ssh" <<'MOCK'
#!/usr/bin/env bash
set -eu
last='' config='' auth=no need_config=no
for arg in "$@"; do
    if [[ $need_config == yes ]]; then config=$arg; need_config=no; fi
    [[ $arg != -F ]] || need_config=yes
    [[ $arg != -T ]] || auth=yes
    last=$arg
done
[[ -n $config ]] || { echo 'global SSH command missing -F' >&2; exit 88; }
if [[ -n ${TEST_EXPECTED_CONFIG:-} ]]; then
    actual=$(cygpath -m "$config")
    expected=$(cygpath -m "$TEST_EXPECTED_CONFIG")
    [[ $actual == "$expected" ]] || { echo "wrong account SSH configuration: $actual / $expected" >&2; exit 89; }
fi
if [[ $auth == yes ]]; then
    if [[ ${TEST_AUTH_MODE:-gitea} == github ]]; then echo "Hi fixture! You've successfully authenticated, but GitHub does not provide shell access."; exit 1; fi
    echo "Hi fixture! You've successfully authenticated."; exit 0
fi
[[ ${TEST_TRANSPORT_FAIL:-0} == 0 ]] || exit 255
if [[ $last == git-upload-pack* ]]; then exec git upload-pack "$TEST_SERVER"
elif [[ $last == git-receive-pack* ]]; then
    [[ ${TEST_PUSH_FAIL:-0} == 0 ]] || exit 1
    exec git receive-pack "$TEST_SERVER"
else exit 2; fi
MOCK
    chmod +x "$CASE_ROOT/bin/ssh"
}

url_validation() {
    HOST=github.com PORT=22 SSH_USER=git ALIAS=github-account-a
    map_repo_url git@github.com:owner/repo.git
    eq "$MAPPED_URL" ssh://git@github-account-a:22/owner/repo.git
    reject map_repo_url git@github.com.evil:owner/repo.git
    reject map_repo_url ssh://git@github.com:443/owner/repo.git
    reject map_repo_url git@github.com:../repo
    reject map_repo_url 'git@github.com:$(touch_bad)'
    reject valid_port 0; reject valid_port 65536; valid_port 00022
}
quoting() {
    local value='a b " $() ` \ end' quoted
    quoted=$(quote_sh "$value")
    eq "$(bash -c "printf '%s' $quoted")" "$value"
}
empty_key() {
    seed_profile gitea gitea-empty 'B' b@example.invalid
    ssh-keygen -y -P '' -f "$KEY_PATH" > "$CASE_ROOT/derived"
    eq "$(cut -d ' ' -f1-2 "$KEY_PATH.pub")" "$(cut -d ' ' -f1-2 "$CASE_ROOT/derived")"
    cp "$KEY_PATH" "$CASE_ROOT/key.before"
    reject generate_key 1
    cmp "$KEY_PATH" "$CASE_ROOT/key.before"
}
encrypted_key() {
    ssh-keygen -q -t ed25519 -N 'test-only pass phrase' -f "$CASE_ROOT/encrypted"
    reject ssh-keygen -y -P '' -f "$CASE_ROOT/encrypted"
    ssh-keygen -y -P 'test-only pass phrase' -f "$CASE_ROOT/encrypted" > /dev/null
}
mode_two() {
    COMMIT_EMAIL=b@example.invalid KEY_PATH="$CASE_ROOT/key"
    ssh-keygen() { local arg; for arg in "$@"; do [[ $arg != -N ]] || die 'passphrase was not delegated'; done; touch "$KEY_PATH" "$KEY_PATH.pub"; }
    generate_key 2
}
two_platforms() {
    if [[ ${TEST_REVERSE_ORDER:-no} == yes ]]; then github; gitea; else gitea; github; fi
    rebuild_managed_rules
    new_repo "$CASE_ROOT/b" ssh://git@192.168.51.51:2222/owner/repo.git
    new_repo "$CASE_ROOT/a" git@github.com:owner/repo.git
    identity_is "$CASE_ROOT/a" 'Account A' a@example.invalid
    identity_is "$CASE_ROOT/b" 'Account B' b@example.invalid
    git -C "$CASE_ROOT/a" -c commit.gpgsign=false commit --quiet --allow-empty -m A
    git -C "$CASE_ROOT/b" -c commit.gpgsign=false commit --quiet --allow-empty -m B
    eq "$(git -C "$CASE_ROOT/a" log -1 --format=%ae)" a@example.invalid
    eq "$(git -C "$CASE_ROOT/b" log -1 --format=%ae)" b@example.invalid
}
url_forms() {
    gitea; github
    local url i=0
    for url in git@github.com:o/r.git ssh://git@github.com/o/r.git ssh://git@github.com:22/o/r.git https://github.com/o/r.git https://github.com:443/o/r.git git@GitHub.COM:o/r.git git@github-account-a:o/r.git ssh://git@github-account-a:22/o/r.git; do
        i=$((i+1)); new_repo "$CASE_ROOT/a$i" "$url"; identity_is "$CASE_ROOT/a$i" 'Account A' a@example.invalid
    done
    for url in git@192.168.51.51:o/r.git ssh://git@192.168.51.51/o/r.git ssh://git@192.168.51.51:2222/o/r.git http://192.168.51.51:3000/o/r.git https://192.168.51.51/o/r.git git@gitea-account-b:o/r.git; do
        i=$((i+1)); new_repo "$CASE_ROOT/b$i" "$url"; identity_is "$CASE_ROOT/b$i" 'Account B' b@example.invalid
    done
}
no_fallback() {
    github
    git init --quiet "$CASE_ROOT/no-remote"
    reject git -C "$CASE_ROOT/no-remote" var GIT_AUTHOR_IDENT
    reject git -C "$CASE_ROOT/no-remote" -c commit.gpgsign=false commit --allow-empty -m forbidden
    local url i=0
    for url in git@github.com.evil:o/r.git https://evil.example/github.com/o/r.git ssh://git@github.com:2222/o/r.git git@other.example:o/r.git; do
        i=$((i+1)); new_repo "$CASE_ROOT/unmatched$i" "$url"; reject git -C "$CASE_ROOT/unmatched$i" var GIT_AUTHOR_IDENT
    done
}
inherited_fallback() {
    storage
    config_data "$CASE_ROOT/inherited.conf" user.name Hidden
    config_data "$CASE_ROOT/inherited.conf" user.email hidden@example.invalid
    config_data "$GLOBAL_FILE" include.path "$(ssh_path "$CASE_ROOT/inherited.conf")"
    cp "$GLOBAL_FILE" "$CASE_ROOT/original"
    seed_profile gitea gitea-rejected B b@example.invalid
    reject activate_candidate
    cmp "$GLOBAL_FILE" "$CASE_ROOT/original"
    [[ ! -e $SETUP_ROOT/active/gitea.conf ]]
}
rollback() {
    storage
    config_data "$GLOBAL_FILE" user.name Original; config_data "$GLOBAL_FILE" user.email original@example.invalid
    printf 'Host original\n    HostName original.example\n' > "$SSH_ROOT/config"
    cp "$GLOBAL_FILE" "$CASE_ROOT/git.before"; cp "$SSH_ROOT/config" "$CASE_ROOT/ssh.before"
    seed_profile gitea gitea-candidate B b@example.invalid
    activate_candidate
    tx_rollback
    cmp "$GLOBAL_FILE" "$CASE_ROOT/git.before"; cmp "$SSH_ROOT/config" "$CASE_ROOT/ssh.before"
    [[ ! -e $RULES_FILE && ! -e $MANAGED_SSH && -f $KEY_PATH ]]
}
platform_update() {
    gitea; local old_key=$KEY_PATH
    github
    seed_profile gitea gitea-account-c 'Account C' c@example.invalid; activate
    new_repo "$CASE_ROOT/current-b" git@192.168.51.51:o/r.git
    new_repo "$CASE_ROOT/old-b" git@gitea-account-b:o/r.git
    new_repo "$CASE_ROOT/current-a" git@github.com:o/r.git
    identity_is "$CASE_ROOT/current-b" 'Account C' c@example.invalid
    identity_is "$CASE_ROOT/old-b" 'Account B' b@example.invalid
    identity_is "$CASE_ROOT/current-a" 'Account A' a@example.invalid
    [[ -f $old_key ]]
    eq "$(config_data "$GLOBAL_FILE" --get-all include.path | wc -l | tr -d ' ')" 1
}
local_override() {
    github
    new_repo "$CASE_ROOT/r" git@github.com:o/r.git
    git -C "$CASE_ROOT/r" config --local user.name Local
    git -C "$CASE_ROOT/r" config --local user.email local@example.invalid
    reject configure_repo "$CASE_ROOT/r"
}
migrate_single() {
    github
    new_repo "$CASE_ROOT/r" https://github.com/o/r.git
    git -C "$CASE_ROOT/r" config --local user.name Local
    git -C "$CASE_ROOT/r" config --local user.email local@example.invalid
    cp "$CASE_ROOT/r/.git/config" "$CASE_ROOT/r.before"
    printf 'staged\n' > "$CASE_ROOT/r/file"
    git -C "$CASE_ROOT/r" add file
    local tree
    tree=$(git -C "$CASE_ROOT/r" write-tree)
    printf 'y\n' | bash "$APP_DIR/git-identity-migrate.sh" "$CASE_ROOT/r"
    identity_is "$CASE_ROOT/r" 'Account A' a@example.invalid
    eq "$(git -C "$CASE_ROOT/r" write-tree)" "$tree"
    eq "$(git -C "$CASE_ROOT/r" remote get-url origin)" https://github.com/o/r.git
    local backups=("$SETUP_ROOT"/backups/migrate-*/config.before)
    eq "${#backups[@]}" 1
    cmp "${backups[0]}" "$CASE_ROOT/r.before"
}
migrate_skip() {
    github; new_repo "$CASE_ROOT/r" git@github.com:o/r.git
    git -C "$CASE_ROOT/r" config user.name Local
    cp "$CASE_ROOT/r/.git/config" "$CASE_ROOT/before"
    printf 'n\n' | bash "$APP_DIR/git-identity-migrate.sh" "$CASE_ROOT/r"
    cmp "$CASE_ROOT/r/.git/config" "$CASE_ROOT/before"
}
migrate_custom_ssh() {
    github; new_repo "$CASE_ROOT/r" git@github.com:o/r.git
    git -C "$CASE_ROOT/r" config core.sshCommand custom-command
    cp "$CASE_ROOT/r/.git/config" "$CASE_ROOT/before"
    printf 'n\n' | bash "$APP_DIR/git-identity-migrate.sh" "$CASE_ROOT/r"
    cmp "$CASE_ROOT/r/.git/config" "$CASE_ROOT/before"
    printf 'y\ny\n' | bash "$APP_DIR/git-identity-migrate.sh" "$CASE_ROOT/r"
    identity_is "$CASE_ROOT/r" 'Account A' a@example.invalid
    reject git -C "$CASE_ROOT/r" config --local --get core.sshCommand
}
multi_remote() {
    gitea; github
    new_repo "$CASE_ROOT/r" git@github.com:o/r.git
    git -C "$CASE_ROOT/r" remote add upstream git@192.168.51.51:o/r.git
    cp "$CASE_ROOT/r/.git/config" "$CASE_ROOT/before"
    reject bash "$APP_DIR/git-identity-migrate.sh" "$CASE_ROOT/r"
    reject bash "$APP_DIR/git-identity-status.sh" "$CASE_ROOT/r"
    cmp "$CASE_ROOT/r/.git/config" "$CASE_ROOT/before"
}
scan_scope() {
    github
    mkdir "$CASE_ROOT/selected"
    local repo
    for repo in "$CASE_ROOT/selected/a" "$CASE_ROOT/selected/b" "$CASE_ROOT/outside"; do
        new_repo "$repo" git@github.com:o/r.git; git -C "$repo" config user.name Local
    done
    printf 'y\nn\n' | bash "$APP_DIR/git-identity-migrate.sh" --scan "$CASE_ROOT/selected"
    eq "$(git -C "$CASE_ROOT/outside" config --local user.name)" Local
    local count=0
    for repo in "$CASE_ROOT/selected/a" "$CASE_ROOT/selected/b"; do if git -C "$repo" config --local --get user.name >/dev/null; then count=$((count+1)); fi; done
    eq "$count" 1
}
migrate_lock() {
    github; new_repo "$CASE_ROOT/r" git@github.com:o/r.git
    git -C "$CASE_ROOT/r" config user.name Local
    printf 'owned by another process' > "$CASE_ROOT/r/.git/config.lock"
    if printf 'y\n' | bash "$APP_DIR/git-identity-migrate.sh" "$CASE_ROOT/r"; then die 'locked migration passed'; fi
    eq "$(git -C "$CASE_ROOT/r" config --local user.name)" Local
    eq "$(cat "$CASE_ROOT/r/.git/config.lock")" 'owned by another process'
}
ordinary_clone() {
    server; gitea
    export TEST_EXPECTED_CONFIG=$PROFILE_SSH_CONFIG
    git clone --quiet ssh://git@192.168.51.51:2222/o/r.git "$CASE_ROOT/plain"
    configure_repo "$CASE_ROOT/plain"
    identity_is "$CASE_ROOT/plain" 'Account B' b@example.invalid
    git -C "$CASE_ROOT/plain" -c commit.gpgsign=false commit --quiet --allow-empty -m normal
    eq "$(git -C "$CASE_ROOT/plain" log -1 --format=%ae)" b@example.invalid
}
clone_helper() {
    server; github
    bash "$APP_DIR/git-platform-clone.sh" "$ALIAS" git@github.com:o/r.git "$CASE_ROOT/helper"
    identity_is "$CASE_ROOT/helper" 'Account A' a@example.invalid
}
push_roundtrip() {
    server; gitea
    map_repo_url ssh://git@192.168.51.51:2222/o/r.git
    MAPPED_URL=$ORIGINAL_REPO_URL
    verify_clone
    eq "$LAST_PUSH_COMMIT" "$LAST_REMOTE_COMMIT"; eq "$LAST_PUSH_COMMIT" "$LAST_FETCH_COMMIT"
    eq "$LAST_README_BLOB" "$LAST_REMOTE_BLOB"; eq "$LAST_BASE_BEFORE" "$LAST_BASE_AFTER"
    eq "$VERIFY_TEMP" ''
    grep '结果：PASS' "$LAST_PUSH_REPORT"
}
push_reject() {
    server; gitea
    map_repo_url git@192.168.51.51:o/r.git
    MAPPED_URL=$ORIGINAL_REPO_URL; TEST_PUSH_FAIL=1
    reject verify_clone
    eq "$PUSH_SENT" no; eq "$VERIFY_TEMP" ''
    grep '结果：FAIL' "$LAST_PUSH_REPORT"
}
existing_branch() {
    server; gitea
    map_repo_url git@192.168.51.51:o/r.git
    VERIFY_BRANCH=verification/existing
    local sha
    sha=$(git --git-dir="$TEST_SERVER" rev-parse main)
    git --git-dir="$TEST_SERVER" update-ref "refs/heads/$VERIFY_BRANCH" "$sha"
    reject verify_clone
    eq "$(git --git-dir="$TEST_SERVER" rev-parse "refs/heads/$VERIFY_BRANCH")" "$sha"
}
readme_cases() {
    server
    prepare_readme_change "$CASE_ROOT/seed"
    eq "$README_CREATED" no
    printf 'fixture\n\n' > "$CASE_ROOT/expected"
    cmp "$CASE_ROOT/seed/README.md" "$CASE_ROOT/expected"
    rm "$CASE_ROOT/seed/README.md"
    git -C "$CASE_ROOT/seed" rm --cached README.md
    prepare_readme_change "$CASE_ROOT/seed"
    eq "$README_CREATED" yes
}
safe_cleanup() {
    mkdir "$CASE_ROOT/not-ours"; touch "$CASE_ROOT/not-ours/.git-ssh-setup-owned"
    VERIFY_TEMP="$CASE_ROOT/not-ours"; VERIFY_PARENT=$CASE_ROOT
    reject cleanup_owned_temp
    [[ -d $VERIFY_TEMP ]]; VERIFY_TEMP=''
}
menu_exit() {
    printf 'invalid\n0\n' | bash "$APP_DIR/setup-git-ssh.sh"
    [[ ! -e $GIT_SSH_SETUP_HOME && ! -e $GIT_CONFIG_GLOBAL ]]
}
main_gitea() {
    server
    printf '2\n\n\n\nMain B\nb@example.invalid\n\n1\n\ny\nssh://git@192.168.51.51:2222/o/r.git\n\n0\n' | bash "$APP_DIR/setup-git-ssh.sh" > "$CASE_ROOT/main.log" 2>&1
    grep '完整配置完成' "$CASE_ROOT/main.log"
    local files=("$GIT_SSH_SETUP_HOME"/profiles/*.conf)
    eq "$(config_data "${files[0]}" --get setup.status)" ready
    new_repo "$CASE_ROOT/future" http://192.168.51.51:3000/o/r.git
    identity_is "$CASE_ROOT/future" 'Main B' b@example.invalid
}
main_github() {
    server; TEST_AUTH_MODE=github
    printf '1\n\n\n\nMain A\na@example.invalid\n1\n\ny\ngit@github.com:o/r.git\n\n0\n' | bash "$APP_DIR/setup-git-ssh.sh" > "$CASE_ROOT/main.log" 2>&1
    grep '完整配置完成' "$CASE_ROOT/main.log"
    local config
    for config in "$GIT_SSH_SETUP_HOME"/ssh/*.conf "$GIT_SSH_SETUP_HOME/managed-ssh.conf"; do
        grep -Fx '    HostName ssh.github.com' "$config"
        grep -Fx '    Port 443' "$config"
    done
    new_repo "$CASE_ROOT/future" https://github.com/o/r.git
    identity_is "$CASE_ROOT/future" 'Main A' a@example.invalid
}
main_skip() {
    server
    printf '1\n\n\n\nMain A\na@example.invalid\n1\n\ny\nq\n0\n' | TEST_AUTH_MODE=github bash "$APP_DIR/setup-git-ssh.sh" > "$CASE_ROOT/main.log" 2>&1
    local files=("$GIT_SSH_SETUP_HOME"/profiles/*.conf)
    eq "$(config_data "${files[0]}" --get setup.status)" ready
    eq "$(config_data "${files[0]}" --get setup.verification)" not-run
    [[ -f $GIT_SSH_SETUP_HOME/active/github.conf ]]
    new_repo "$CASE_ROOT/future" https://github.com/o/r.git
    identity_is "$CASE_ROOT/future" 'Main A' a@example.invalid
}
main_cancel() {
    server
    printf '1\n\n\n\nMain A\na@example.invalid\n1\n\ny\ngit@github.com:o/r.git\nq\n0\n' | TEST_AUTH_MODE=github bash "$APP_DIR/setup-git-ssh.sh" > "$CASE_ROOT/main.log" 2>&1
    local files=("$GIT_SSH_SETUP_HOME"/profiles/*.conf)
    eq "$(config_data "${files[0]}" --get setup.status)" ready
    eq "$(config_data "${files[0]}" --get setup.verification)" not-run
    [[ -f $GIT_SSH_SETUP_HOME/active/github.conf ]]
}
main_failure_rollback() {
    server; storage
    config_data "$GLOBAL_FILE" user.name Before; config_data "$GLOBAL_FILE" user.email before@example.invalid
    cp "$GLOBAL_FILE" "$CASE_ROOT/before"
    TEST_PUSH_FAIL=1
    printf '2\n\n\n\nMain B\nb@example.invalid\n\n1\n\ny\ngit@192.168.51.51:o/r.git\n\nq\n0\n' | bash "$APP_DIR/setup-git-ssh.sh" > "$CASE_ROOT/main.log" 2>&1
    [[ -f $SETUP_ROOT/active/gitea.conf ]]
    local files=("$GIT_SSH_SETUP_HOME"/profiles/*.conf)
    eq "$(config_data "${files[0]}" --get setup.status)" ready
    eq "$(config_data "${files[0]}" --get setup.verification)" failed
}
cmd_commit() {
    github; new_repo "$CASE_ROOT/cmd" https://github.com/o/r.git
    local git_native repo_native cmd_native
    git_native=$(cygpath -m "$(command -v git)"); repo_native=$(cygpath -m "$CASE_ROOT/cmd"); cmd_native=$(cygpath -m "$CASE_ROOT/check.cmd")
    {
        printf '@echo off\r\n'
        printf '"%s" -C "%s" var GIT_AUTHOR_IDENT\r\nif errorlevel 1 exit /b 1\r\n' "$git_native" "$repo_native"
        printf '"%s" -C "%s" -c commit.gpgsign=false commit --allow-empty -m "identity from CMD"\r\nexit /b %%errorlevel%%\r\n' "$git_native" "$repo_native"
    } > "$CASE_ROOT/check.cmd"
    MSYS2_ARG_CONV_EXCL='*' cmd.exe /d /c "$cmd_native"
    eq "$(git -C "$CASE_ROOT/cmd" log -1 --format=%ae)" a@example.invalid
    reject git -C "$CASE_ROOT/cmd" config --local --get user.email
}
status_command() {
    github; new_repo "$CASE_ROOT/r" https://github.com/o/r.git
    bash "$APP_DIR/git-identity-status.sh" "$CASE_ROOT/r"
}

existing_include_order() {
    storage
    config_data "$CASE_ROOT/other.conf" core.editor harmless-editor
    config_data "$GLOBAL_FILE" include.path "$(ssh_path "$CASE_ROOT/other.conf")"
    config_data "$GLOBAL_FILE" core.autocrlf false
    github
    new_repo "$CASE_ROOT/r" https://github.com/o/r.git
    configure_repo "$CASE_ROOT/r"
    eq "$(git -C "$CASE_ROOT/r" config core.editor)" harmless-editor
    identity_is "$CASE_ROOT/r" 'Account A' a@example.invalid
}
custom_global_ssh() {
    storage
    config_data "$CASE_ROOT/other.conf" core.sshCommand custom-existing-transport
    config_data "$GLOBAL_FILE" include.path "$(ssh_path "$CASE_ROOT/other.conf")"
    cp "$GLOBAL_FILE" "$CASE_ROOT/original"
    seed_profile github github-rejected A a@example.invalid
    reject activate_candidate
    cmp "$GLOBAL_FILE" "$CASE_ROOT/original"
    [[ ! -e $SETUP_ROOT/active/github.conf ]]
}
environment_override() {
    seed_profile github github-rejected A a@example.invalid
    export GIT_AUTHOR_NAME=Override GIT_AUTHOR_EMAIL=override@example.invalid
    reject activate_candidate
    [[ ! -e $GLOBAL_FILE && ! -e $RULES_FILE ]]
}
alias_history() {
    server; gitea
    seed_profile gitea gitea-account-c 'Account C' c@example.invalid; activate
    git clone --quiet git@gitea-account-b:o/r.git "$CASE_ROOT/old"
    git clone --quiet git@192.168.51.51:o/r.git "$CASE_ROOT/current"
    identity_is "$CASE_ROOT/old" 'Account B' b@example.invalid
    identity_is "$CASE_ROOT/current" 'Account C' c@example.invalid
    load_profile gitea-account-b; configure_repo "$CASE_ROOT/old"
    load_profile gitea-account-c; configure_repo "$CASE_ROOT/current"
}
empty_remote() {
    server; gitea
    TEST_SERVER="$CASE_ROOT/empty.git"; git init --quiet --bare "$TEST_SERVER"
    map_repo_url git@192.168.51.51:o/empty.git; MAPPED_URL=$ORIGINAL_REPO_URL
    verify_clone
    eq "$LAST_PUSH_COMMIT" "$LAST_REMOTE_COMMIT"
    [[ -z $LAST_BASE_BRANCH ]]
}
multiple_readme() {
    server
    git -C "$CASE_ROOT/seed" rm -f README.md
    mkdir -p "$CASE_ROOT/seed/a" "$CASE_ROOT/seed/b"
    printf 'A\n' > "$CASE_ROOT/seed/a/README.md"; printf 'B\n' > "$CASE_ROOT/seed/b/readme.md"
    git -C "$CASE_ROOT/seed" add a b
    prepare_readme_change "$CASE_ROOT/seed" <<< '2'
    eq "$README_PATH" b/readme.md
    printf 'B\n\n' > "$CASE_ROOT/expected"
    cmp "$CASE_ROOT/seed/b/readme.md" "$CASE_ROOT/expected"
    eq "$(cat "$CASE_ROOT/seed/a/README.md")" A
}
cancel_before_activation() {
    server; storage
    config_data "$GLOBAL_FILE" user.name Before; config_data "$GLOBAL_FILE" user.email before@example.invalid
    cp "$GLOBAL_FILE" "$CASE_ROOT/before"
    printf '2\n\n\n\nB\nb@example.invalid\n\n1\n\nn\n0\n' | bash "$APP_DIR/setup-git-ssh.sh" > "$CASE_ROOT/main.log" 2>&1
    cmp "$GLOBAL_FILE" "$CASE_ROOT/before"
    [[ ! -e $SETUP_ROOT/active/gitea.conf ]]
    local files=("$SETUP_ROOT"/profiles/*.conf)
    eq "$(config_data "${files[0]}" --get setup.status)" pending
}
bootstrap_transport() {
    server; gitea
    local native="$CASE_ROOT/system/System32/OpenSSH/ssh.exe" userdir="$CASE_ROOT/user"
    mkdir -p "$(dirname "$native")" "$userdir/.ssh"
    touch "$native"; chmod +x "$native"
    (
        export SYSTEMROOT="$CASE_ROOT/system" USERPROFILE="$userdir" HOME="$userdir"
        SSH_ROOT="$userdir/.ssh"
        WINDOWS_USER_SSH=$(windows_user_ssh)
        eq "$WINDOWS_USER_SSH" "$(ssh_path "$native")"
        local desired
        desired=$(bootstrap_ssh_command)
        can_replace_bootstrap "$desired" "$desired"
        can_replace_bootstrap "$SSH_BIN -F $(ssh_path "$MANAGED_SSH")" "$desired"
        reject can_replace_bootstrap custom-command "$desired"
        SSH_ROOT="$CASE_ROOT/ssh"
        reject windows_user_ssh
    )
    export TEST_EXPECTED_CONFIG=$MANAGED_SSH
    git -C "$CASE_ROOT" ls-remote ssh://git@192.168.51.51:2222/o/r.git | grep refs/heads/main
}
original_ssh_preserved() {
    storage
    printf 'Host legacy.example\n    HostName keep.example\n    User original\n' > "$SSH_ROOT/config"
    cp "$SSH_ROOT/config" "$CASE_ROOT/original"
    gitea
    tail -n +3 "$SSH_ROOT/config" > "$CASE_ROOT/body"
    cmp "$CASE_ROOT/original" "$CASE_ROOT/body"
    ssh -G -F "$MANAGED_SSH" legacy.example > "$CASE_ROOT/effective"
    grep -qx 'hostname keep.example' "$CASE_ROOT/effective"
    grep -qx 'user original' "$CASE_ROOT/effective"
}

case ${1:-} in
    url_validation|quoting|empty_key|encrypted_key|mode_two|two_platforms|url_forms|no_fallback|inherited_fallback|rollback|platform_update|local_override|migrate_single|migrate_skip|migrate_custom_ssh|multi_remote|scan_scope|migrate_lock|ordinary_clone|clone_helper|push_roundtrip|push_reject|existing_branch|readme_cases|safe_cleanup|menu_exit|main_gitea|main_github|main_skip|main_cancel|main_failure_rollback|cmd_commit|status_command|existing_include_order|custom_global_ssh|environment_override|alias_history|empty_remote|multiple_readme|cancel_before_activation|bootstrap_transport|original_ssh_preserved) "$1" ;;
    *) die 'unknown case' ;;
esac
