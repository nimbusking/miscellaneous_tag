#!/usr/bin/env bash
# Shared functions. Profiles are Git-config data, never executable shell code.

msg() { printf '%s\n' "$*" >&2; }
fail() { msg "错误：$*"; return 1; }

preflight() {
    [[ ${BASH_VERSINFO[0]:-0} -ge 4 ]] || { fail '需要 Bash 4+，Windows 请使用 Git Bash。'; return 1; }
    local tool
    for tool in git ssh ssh-keygen mktemp mkdir chmod cat cp mv rm rmdir date dirname basename grep cmp tail find; do
        command -v "$tool" >/dev/null 2>&1 || { fail "缺少命令：$tool，请先安装 Git for Windows。"; return 1; }
    done
    [[ -n ${HOME:-} ]] || { fail 'HOME 未设置。'; return 1; }
    SETUP_ROOT=${GIT_SSH_SETUP_HOME:-"$HOME/.git-ssh-setup"}
    SSH_ROOT=${GIT_SSH_SETUP_SSH_DIR:-"$HOME/.ssh"}
    # OpenSSH performs token/environment expansion in configuration paths.
    case "$SETUP_ROOT$SSH_ROOT" in
        *$'\n'*|*$'\r'*|*$'\t'*|*'"'*|*'%'*|*'$'*) fail '配置路径不能含换行、制表符、双引号、% 或 $。'; return 1 ;;
    esac
    [[ $SETUP_ROOT == /* && $SSH_ROOT == /* ]] || { fail '配置目录必须使用 Git Bash 绝对路径（例如 /c/Users/name/...）。'; return 1; }
    return 0
}

init_storage() {
    umask 077
    mkdir -p -- "$SETUP_ROOT/profiles" "$SETUP_ROOT/ssh" "$SSH_ROOT/git-ssh-setup" || return 1
    SETUP_ROOT=$(cd -- "$SETUP_ROOT" && pwd -P) || return 1
    SSH_ROOT=$(cd -- "$SSH_ROOT" && pwd -P) || return 1
    chmod 700 "$SETUP_ROOT" "$SETUP_ROOT/profiles" "$SETUP_ROOT/ssh" "$SSH_ROOT/git-ssh-setup" || return 1
}

ask() {
    local label=$1 default=${2:-} reply
    if [[ -n $default ]]; then printf '%s [%s]（q 返回）: ' "$label" "$default" >&2
    else printf '%s（q 返回）: ' "$label" >&2; fi
    IFS= read -r reply || return 1
    [[ $reply != q && $reply != Q ]] || return 1
    REPLY=${reply:-$default}
}

valid_host() {
    [[ $1 =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ && $1 != *..* && ${#1} -le 253 ]]
}
valid_port() { [[ $1 =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }
valid_user() { [[ $1 =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]; }
single_line() { [[ -n $1 && $1 != *$'\n'* && $1 != *$'\r'* && $1 != *$'\t'* ]]; }
valid_email() { single_line "$1" && [[ $1 == ?*@?* && $1 != *' '* ]]; }

quote_sh() {
    local value=$1
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//\$/\\\$}
    value=${value//\`/\\\`}
    printf '"%s"' "$value"
}

ssh_path() {
    # C:/... works in both Git Bash OpenSSH and Windows-native OpenSSH.
    if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"
    else printf '%s\n' "$1"; fi
}

# Windows OpenSSH reads the managed Include from %USERPROFILE%/.ssh/config.
# Alternate HOME/SSH roots need the explicit -F bootstrap instead.
windows_user_ssh() {
    local root=${SYSTEMROOT:-${SystemRoot:-${WINDIR:-}}} profile=${USERPROFILE:-} native
    [[ -n $root && -n $profile ]] || return 1
    profile=${profile//\\//}
    native="${root//\\//}/System32/OpenSSH/ssh.exe"
    [[ -x $native && $HOME -ef $profile && $SSH_ROOT -ef "$profile/.ssh" ]] || return 1
    ssh_path "$native"
}

profile_set() {
    # Native Windows Git otherwise rewrites POSIX-looking data values as paths.
    MSYS2_ARG_CONV_EXCL='*' git config --file "$(ssh_path "$PROFILE")" "setup.$1" "$2"
}
profile_get() { git config --file "$PROFILE" --get "setup.$1"; }

load_profile() {
    local id=$1 allow_pending=${2:-no}
    [[ $id =~ ^(github|gitea)-[a-z0-9.-]+$ ]] || { fail '无效的配置 ID。'; return 1; }
    PROFILE="$SETUP_ROOT/profiles/$id.conf"
    [[ -f $PROFILE && ! -L $PROFILE ]] || { fail "配置不存在：$id"; return 1; }
    ALIAS=$(profile_get alias) && HOST=$(profile_get host) && PORT=$(profile_get port) && SSH_USER=$(profile_get sshuser) &&
        COMMIT_NAME=$(profile_get name) && COMMIT_EMAIL=$(profile_get email) && KEY_PATH=$(profile_get key) &&
        PROFILE_SSH_CONFIG=$(profile_get sshconfig) && PLATFORM=$(profile_get platform) || { fail '配置文件字段不完整。'; return 1; }
    [[ $ALIAS == "$id" && $PROFILE_SSH_CONFIG == "$SETUP_ROOT/ssh/$id.conf" && -f $PROFILE_SSH_CONFIG && -f $KEY_PATH ]] || { fail '配置路径或密钥不完整。'; return 1; }
    valid_host "$HOST" && valid_port "$PORT" && valid_user "$SSH_USER" && single_line "$COMMIT_NAME" && valid_email "$COMMIT_EMAIL" || { fail '配置字段无效。'; return 1; }
    [[ $PLATFORM == github || $PLATFORM == gitea ]] || return 1
    [[ $allow_pending == yes || $(profile_get status) == ready ]] || { fail '该配置尚未通过全部验证，请重新运行配置向导。'; return 1; }
    WINDOWS_USER_SSH=$(windows_user_ssh) || WINDOWS_USER_SSH=''
    if [[ -n $WINDOWS_USER_SSH ]]; then SSH_BIN=$WINDOWS_USER_SSH
    else SSH_BIN=$(command -v ssh) || return 1; fi
    SSH_COMMAND="$(quote_sh "$(ssh_path "$SSH_BIN")") -F $(quote_sh "$(ssh_path "$PROFILE_SSH_CONFIG")")"
    IDENTITY_FILE="$SETUP_ROOT/identities/$ALIAS.gitconfig"
}

map_repo_url() {
    local url=$1 raw_host raw_user raw_port='' path
    if [[ $url =~ ^ssh://([A-Za-z0-9_.-]+)@([A-Za-z0-9.-]+)(:([0-9]+))?/(.+)$ ]]; then
        raw_user=${BASH_REMATCH[1]}; raw_host=${BASH_REMATCH[2]}; raw_port=${BASH_REMATCH[4]}; path=${BASH_REMATCH[5]}
    elif [[ $url =~ ^([A-Za-z0-9_.-]+)@([A-Za-z0-9.-]+):(.+)$ ]]; then
        raw_user=${BASH_REMATCH[1]}; raw_host=${BASH_REMATCH[2]}; path=${BASH_REMATCH[3]}
    else fail '只接受 SSH 地址：git@host:owner/repo.git 或 ssh://git@host:port/owner/repo.git。'; return 1; fi
    [[ ${raw_host,,} == "${HOST,,}" || ${raw_host,,} == "${ALIAS,,}" ]] || { fail '仓库主机与所选配置不一致。'; return 1; }
    [[ $raw_user == "$SSH_USER" ]] || { fail 'SSH 用户与所选配置不一致。'; return 1; }
    if [[ -n $raw_port ]]; then
        valid_port "$raw_port" && (( 10#$raw_port == 10#$PORT )) || { fail '仓库端口与所选配置不一致。'; return 1; }
    fi
    [[ $path =~ ^[[:alnum:]_./-]+$ && $path != /* && $path != -* && $path != */ && $path != *//* ]] || { fail '仓库路径包含不支持的字符或格式。'; return 1; }
    case "/$path/" in */../*|*/./*) fail '仓库路径不能包含 . 或 .. 段。'; return 1 ;; esac
    MAPPED_URL="ssh://$SSH_USER@$ALIAS:$PORT/$path"
    ORIGINAL_REPO_URL=$url
}

run_git() { GIT_SSH_COMMAND="$SSH_COMMAND" GIT_SSH_VARIANT=ssh git "$@"; }

generate_key() {
    local mode=$1
    [[ ! -e $KEY_PATH && ! -e $KEY_PATH.pub ]] || { fail '拒绝覆盖已有密钥。'; return 1; }
    if [[ $mode == 1 ]]; then
        # A real empty Bash argument, not literal quote characters.
        ssh-keygen -q -t ed25519 -f "$KEY_PATH" -C "$COMMIT_EMAIL" -N "" </dev/null || return 1
        ssh-keygen -y -P "" -f "$KEY_PATH" >/dev/null 2>&1 || { fail '空口令密钥自检失败。'; return 1; }
    elif [[ $mode == 2 ]]; then
        msg '请在 ssh-keygen 提示中输入并确认密钥口令（脚本不读取或保存口令）。'
        ssh-keygen -q -t ed25519 -f "$KEY_PATH" -C "$COMMIT_EMAIL" || return 1
    else return 1; fi
    chmod 600 "$KEY_PATH" && chmod 644 "$KEY_PATH.pub"
}

emit_ssh_endpoint() {
    local hostname=$HOST
    if [[ $PLATFORM == github && $HOST == github.com && $PORT == 443 ]]; then
        hostname=ssh.github.com
    fi
    printf '    HostName %s\n    User %s\n    Port %s\n' "$hostname" "$SSH_USER" "$PORT"
}

write_profile() {
    PROFILE_SSH_CONFIG="$SETUP_ROOT/ssh/$ALIAS.conf"
    PROFILE="$SETUP_ROOT/profiles/$ALIAS.conf"
    [[ ! -e $PROFILE && ! -e $PROFILE_SSH_CONFIG ]] || { fail '配置 ID 冲突。'; return 1; }
    {
        printf 'Host %s %s\n' "$ALIAS" "$HOST"
        emit_ssh_endpoint
        printf '    IdentityFile "%s"\n' "$(ssh_path "$KEY_PATH")"
        printf '    UserKnownHostsFile "%s"\n' "$(ssh_path "$SSH_ROOT/known_hosts")"
        printf '    IdentitiesOnly yes\n    StrictHostKeyChecking ask\n    ConnectTimeout 15\n'
        printf '    ServerAliveInterval 15\n    ServerAliveCountMax 2\n'
    } > "$PROFILE_SSH_CONFIG" || return 1
    chmod 600 "$PROFILE_SSH_CONFIG" || return 1
    local pair
    for pair in alias host port sshuser name email key sshconfig platform status; do
        case $pair in
            alias) profile_set "$pair" "$ALIAS" ;; host) profile_set "$pair" "$HOST" ;;
            port) profile_set "$pair" "$PORT" ;; sshuser) profile_set "$pair" "$SSH_USER" ;;
            name) profile_set "$pair" "$COMMIT_NAME" ;; email) profile_set "$pair" "$COMMIT_EMAIL" ;;
            key) profile_set "$pair" "$KEY_PATH" ;; sshconfig) profile_set "$pair" "$PROFILE_SSH_CONFIG" ;;
            platform) profile_set "$pair" "$PLATFORM" ;; status) profile_set "$pair" pending ;;
        esac || return 1
    done
    chmod 600 "$PROFILE"
}

publish_alias() {
    local config="$SSH_ROOT/config" lock="$SSH_ROOT/.git-ssh-setup-config.lock" temp backup line include_path canonical_home
    include_path=$PROFILE_SSH_CONFIG
    canonical_home=$(cd -- "$HOME" && pwd -P) || return 1
    if [[ $include_path == "$canonical_home/"* ]]; then include_path="~/${include_path#"$canonical_home/"}"; fi
    # Unlike IdentityFile, MSYS OpenSSH Include does not treat C:/... as
    # absolute. Tilde works for both clients in the default home directory;
    # custom directories outside HOME use the Git Bash absolute form.
    line="Include \"$include_path\""
    [[ ! -L $config ]] || { fail 'SSH config 是符号链接，拒绝自动替换，请人工检查。'; return 1; }
    mkdir -- "$lock" 2>/dev/null || { fail "配置锁已存在：$lock，请确认没有其他向导正在运行。"; return 1; }
    if [[ -f $config ]] && grep -Fqx -- "$line" "$config"; then rmdir -- "$lock"; return 0; fi
    temp=$(mktemp "$SSH_ROOT/.config.git-ssh-setup.XXXXXXXX") || { rmdir -- "$lock"; return 1; }
    if [[ -e $config ]]; then
        backup="$config.bak.$(date +%Y%m%d-%H%M%S).$$.$RANDOM"
        cp -p -- "$config" "$backup" || { rm -f -- "$temp"; rmdir -- "$lock"; return 1; }
        msg "原 SSH 配置已备份：$backup"
    fi
    if ! { printf '%s\nHost *\n' "$line"; if [[ -f $config ]]; then cat -- "$config"; fi; } > "$temp"; then
        rm -f -- "$temp"; rmdir -- "$lock"; return 1
    fi
    chmod 600 "$temp" && mv -- "$temp" "$config"
    local rc=$?
    [[ $rc == 0 ]] || rm -f -- "$temp"
    rmdir -- "$lock" || return 1
    return "$rc"
}

test_auth() {
    local output rc
    if output=$("$SSH_BIN" -F "$PROFILE_SSH_CONFIG" -T "$ALIAS" </dev/null 2>&1); then rc=0
    else rc=$?; fi
    msg "$output"
    if [[ $rc == 0 ]] || { [[ $PLATFORM == github && $rc == 1 ]] && [[ $output == *'successfully authenticated'* ]]; }; then return 0; fi
    fail "SSH 认证未通过（退出码 $rc）。请检查公钥登记、主机/端口、网络和密钥口令。"
}

configure_repo() {
    local target=$1
    local native_target
    native_target=$(ssh_path "$target") || return 1
    MSYS2_ARG_CONV_EXCL='*' git -C "$native_target" config --local user.name "$COMMIT_NAME" &&
        MSYS2_ARG_CONV_EXCL='*' git -C "$native_target" config --local user.email "$COMMIT_EMAIL" &&
        MSYS2_ARG_CONV_EXCL='*' git -C "$native_target" config --local core.sshCommand "$SSH_COMMAND" || return 1
    [[ $(git -C "$target" config --local --get user.name) == "$COMMIT_NAME" &&
       $(git -C "$target" config --local --get user.email) == "$COMMIT_EMAIL" &&
       $(git -C "$target" config --local --get core.sshCommand) == "$SSH_COMMAND" ]] || return 1
    verify_commit_identity "$target"
}

verify_commit_identity() {
    local target=$1 author committer
    author=$(git -C "$target" var GIT_AUTHOR_IDENT) && committer=$(git -C "$target" var GIT_COMMITTER_IDENT) || return 1
    [[ $author == "$COMMIT_NAME <$COMMIT_EMAIL> "* && $committer == "$COMMIT_NAME <$COMMIT_EMAIL> "* ]] || {
        fail '有效作者/提交者身份与所选身份不一致，请检查 GIT_AUTHOR_*、GIT_COMMITTER_* 或更高优先级配置。'; return 1;
    }
}

# Only delete a canonical, marker-owned directory created by this process.
cleanup_owned_temp() {
    [[ -n ${VERIFY_TEMP:-} ]] || return 0
    local actual parent
    [[ -d $VERIFY_TEMP && ! -L $VERIFY_TEMP && -f $VERIFY_TEMP/.git-ssh-setup-owned ]] || { fail '临时目录所有权校验失败，拒绝删除。'; return 1; }
    actual=$(cd -- "$VERIFY_TEMP" && pwd -P) || return 1
    parent=$(dirname -- "$actual")
    [[ $actual == "$VERIFY_TEMP" && $parent == "$VERIFY_PARENT" && $(basename -- "$actual") == git-ssh-verify.* ]] || { fail '临时目录路径校验失败，拒绝删除。'; return 1; }
    rm -rf -- "$actual" || return 1
    VERIFY_TEMP=''
}

verify_clone() {
    local tmp_parent=${TMPDIR:-/tmp} rc=0 repo
    VERIFY_PARENT=$(cd -- "$tmp_parent" && pwd -P) || return 1
    VERIFY_TEMP=$(mktemp -d "$VERIFY_PARENT/git-ssh-verify.XXXXXXXX") || return 1
    VERIFY_TEMP=$(cd -- "$VERIFY_TEMP" && pwd -P) || return 1
    : > "$VERIFY_TEMP/.git-ssh-setup-owned" || return 1
    repo="$VERIFY_TEMP/repo"
    msg "临时 clone：$repo"
    run_git clone --depth 1 -- "$MAPPED_URL" "$repo" </dev/null || rc=1
    if [[ $rc == 0 ]]; then
        configure_repo "$repo" &&
            [[ $(git -C "$repo" rev-parse --is-inside-work-tree) == true ]] &&
            git -C "$repo" fsck --connectivity-only &&
            [[ -z $(git -C "$repo" status --porcelain) ]] || rc=1
    fi
    if [[ $rc == 0 ]]; then
        if git -C "$repo" rev-parse --verify HEAD >/dev/null 2>&1; then
            run_git -C "$repo" pull --ff-only </dev/null || rc=1
        else
            msg '远端为空仓库：clone 和身份验证通过；没有分支可执行 pull。'
        fi
    fi
    if [[ $rc == 0 ]]; then verify_commit_push "$repo" || rc=1; fi
    cleanup_owned_temp || return 1
    [[ $rc == 0 ]] || { fail 'clone、仓库身份或拉取验证失败。'; return 1; }
    msg '临时 clone / commit / push / 远端核验通过，临时目录已删除；远端验证分支已保留。'
}

prepare_readme_change() {
    local repo=$1 path root_match='' last_byte
    local candidates=()
    while IFS= read -r -d '' path; do
        if [[ ${path##*/} == [Rr][Ee][Aa][Dd][Mm][Ee].[Mm][Dd] ]]; then
            candidates+=("$path")
            [[ $path == */* ]] || root_match=$path
        fi
    done < <(git -C "$repo" ls-files -z)
    README_CREATED=no
    if [[ -n $root_match ]]; then README_PATH=$root_match
    elif [[ ${#candidates[@]} == 1 ]]; then README_PATH=${candidates[0]}
    elif [[ ${#candidates[@]} == 0 ]]; then README_PATH=README.md; README_CREATED=yes
    else
        local i selection
        msg '找到多个 README，请选择本次验证文件：'
        for ((i=0; i<${#candidates[@]}; i++)); do msg "$((i+1))) ${candidates[i]}"; done
        ask 'README 序号' || return 1; selection=$REPLY
        [[ $selection =~ ^[0-9]{1,4}$ ]] && ((10#$selection >= 1 && 10#$selection <= ${#candidates[@]})) || return 1
        README_PATH=${candidates[10#$selection-1]}
    fi
    [[ ! -L $repo/$README_PATH ]] || { fail 'README 是符号链接，拒绝修改。'; return 1; }
    if [[ $README_CREATED == yes ]]; then
        [[ ! -e $repo/$README_PATH ]] || { fail '同名未跟踪文件已存在，拒绝覆盖。'; return 1; }
        printf '# Git SSH verification\n\n' > "$repo/$README_PATH" || return 1
    else
        [[ -f $repo/$README_PATH ]] || return 1
        last_byte=$(tail -c 1 -- "$repo/$README_PATH") || return 1
        if [[ -n $last_byte ]]; then printf '\n\n' >> "$repo/$README_PATH"
        else printf '\n' >> "$repo/$README_PATH"; fi || return 1
    fi
}

write_push_report() {
    local status=$1 report_root=${GIT_SSH_SETUP_REPORT_DIR:-"$SETUP_ROOT/reports"}
    mkdir -p -- "$report_root" || return 1
    LAST_PUSH_REPORT="$report_root/$ALIAS-$(date +%Y%m%d-%H%M%S)-$RANDOM.md"
    {
        printf '# Git commit / push 远端验证报告\n\n'
        printf '结果：%s\n\n' "$status"
        printf -- '- 时间：%s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
        printf -- '- 平台：`%s`\n- 仓库：`%s`\n' "$PLATFORM" "${ORIGINAL_REPO_URL:-$MAPPED_URL}"
        printf -- '- 验证分支（保留）：`%s`\n' "$LAST_PUSH_BRANCH"
        printf -- '- 提交身份：%s <%s>\n' "$COMMIT_NAME" "$COMMIT_EMAIL"
        printf -- '- 全局名字来源：%s\n- 全局邮箱来源：%s\n- 仓库级身份：未写入（已检查）\n' "${LAST_GLOBAL_NAME_SOURCE:-未核验}" "${LAST_GLOBAL_EMAIL_SOURCE:-未核验}"
        printf -- '- README：`%s`；新建：%s\n' "${README_PATH:-未选择}" "${README_CREATED:-未执行}"
        printf -- '- 本地 commit：`%s`\n- 远端 ls-remote：`%s`\n- 独立 fetch commit：`%s`\n' "$LAST_PUSH_COMMIT" "$LAST_REMOTE_COMMIT" "$LAST_FETCH_COMMIT"
        printf -- '- 本地 README blob：`%s`\n- 独立 fetch README blob：`%s`\n' "$LAST_README_BLOB" "$LAST_REMOTE_BLOB"
        printf -- '- 原默认分支：`%s`\n- 默认分支核验前：`%s`\n- 核验后：`%s`\n' "$LAST_BASE_BRANCH" "$LAST_BASE_BEFORE" "$LAST_BASE_AFTER"
        printf -- '- push 已执行：%s\n- 远端哈希/内容/作者一致：%s\n' "$PUSH_SENT" "$REMOTE_VERIFIED"
        printf '\n验证只推送新分支，未修改默认分支；不包含私钥或口令。失败报告不代表配置完成。\n'
    } > "$LAST_PUSH_REPORT" || return 1
    msg "远端验证报告：$LAST_PUSH_REPORT"
}

verify_push_steps() {
    local repo=$1 ref existing rc readme_file staged base_ref remote_line fresh
    ref="refs/heads/$LAST_PUSH_BRANCH"
    git check-ref-format --branch "$LAST_PUSH_BRANCH" >/dev/null || return 1
    [[ $LAST_PUSH_BRANCH != -* ]] || return 1
    if existing=$(run_git -C "$repo" ls-remote --exit-code --heads origin "$ref"); then
        fail '远端验证分支已存在，拒绝覆盖；请使用新分支名。'; return 1
    else rc=$?; [[ $rc == 2 ]] || return 1; fi
    base_ref=$(git -C "$repo" symbolic-ref -q refs/remotes/origin/HEAD) || base_ref=''
    if [[ -n $base_ref ]]; then
        LAST_BASE_BRANCH=${base_ref#refs/remotes/origin/}
        remote_line=$(run_git -C "$repo" ls-remote --heads origin "refs/heads/$LAST_BASE_BRANCH") || return 1
        read -r LAST_BASE_BEFORE _ <<< "$remote_line"
    fi
    if git -C "$repo" rev-parse --verify HEAD >/dev/null 2>&1; then git -C "$repo" checkout -b "$LAST_PUSH_BRANCH" || return 1
    else git -C "$repo" checkout --orphan "$LAST_PUSH_BRANCH" || return 1; fi
    verify_commit_identity "$repo" && prepare_readme_change "$repo" || return 1
    git -C "$repo" add -- "$README_PATH" || return 1
    staged=()
    while IFS= read -r -d '' readme_file; do staged+=("$readme_file"); done < <(git -C "$repo" diff --cached --name-only -z)
    [[ ${#staged[@]} == 1 && ${staged[0]} == "$README_PATH" ]] || { fail '暂存区不止目标 README，拒绝提交。'; return 1; }
    git -C "$repo" commit -m "test: verify $PLATFORM Git SSH commit and push" || return 1
    LAST_PUSH_COMMIT=$(git -C "$repo" rev-parse HEAD) && LAST_README_BLOB=$(git -C "$repo" rev-parse "HEAD:$README_PATH") || return 1
    [[ $(git -C "$repo" log -1 --format='%an <%ae>') == "$COMMIT_NAME <$COMMIT_EMAIL>" &&
       $(git -C "$repo" log -1 --format='%cn <%ce>') == "$COMMIT_NAME <$COMMIT_EMAIL>" ]] || return 1
    # An empty expected old value makes this create-only, even if another
    # process creates the same branch after the precheck. Never overwrite it.
    run_git -C "$repo" push --porcelain --force-with-lease="$ref:" origin "HEAD:$ref" || return 1
    PUSH_SENT=yes
    remote_line=$(run_git -C "$repo" ls-remote --heads origin "$ref") || return 1
    read -r LAST_REMOTE_COMMIT _ <<< "$remote_line"
    [[ $LAST_REMOTE_COMMIT == "$LAST_PUSH_COMMIT" ]] || return 1
    fresh="$VERIFY_TEMP/remote-check"
    git init --quiet "$fresh" || return 1
    git -C "$fresh" remote add origin "$MAPPED_URL" || return 1
    run_git -C "$fresh" fetch --depth 1 --no-tags origin "$ref:refs/heads/verified-remote" || return 1
    git -C "$fresh" symbolic-ref HEAD refs/heads/verified-remote || return 1
    LAST_FETCH_COMMIT=$(git -C "$fresh" rev-parse FETCH_HEAD) && LAST_REMOTE_BLOB=$(git -C "$fresh" rev-parse "FETCH_HEAD:$README_PATH") || return 1
    [[ $LAST_FETCH_COMMIT == "$LAST_PUSH_COMMIT" && $LAST_REMOTE_BLOB == "$LAST_README_BLOB" &&
       $(git -C "$fresh" log -1 FETCH_HEAD --format='%an <%ae>') == "$COMMIT_NAME <$COMMIT_EMAIL>" &&
       $(git -C "$fresh" log -1 FETCH_HEAD --format='%cn <%ce>') == "$COMMIT_NAME <$COMMIT_EMAIL>" ]] || return 1
    git -C "$fresh" fsck --connectivity-only || return 1
    if [[ -n $LAST_BASE_BRANCH ]]; then
        remote_line=$(run_git -C "$repo" ls-remote --heads origin "refs/heads/$LAST_BASE_BRANCH") || return 1
        read -r LAST_BASE_AFTER _ <<< "$remote_line"
        [[ $LAST_BASE_AFTER == "$LAST_BASE_BEFORE" ]] || { fail '默认分支在验证期间发生变化，报告保留，请检查并重试。'; return 1; }
    fi
    REMOTE_VERIFIED=yes
}

verify_commit_push() {
    local repo=$1 rc=0
    LAST_PUSH_BRANCH=${VERIFY_BRANCH:-"verification/git-global-identity-$PLATFORM-$(date +%Y%m%d-%H%M%S)-$RANDOM"}
    LAST_PUSH_COMMIT='' LAST_REMOTE_COMMIT='' LAST_FETCH_COMMIT='' LAST_README_BLOB='' LAST_REMOTE_BLOB=''
    LAST_BASE_BRANCH='' LAST_BASE_BEFORE='' LAST_BASE_AFTER='' PUSH_SENT=no REMOTE_VERIFIED=no
    README_PATH='' README_CREATED=''
    msg "将真实 commit/push 到新分支并保留：$LAST_PUSH_BRANCH"
    if verify_push_steps "$repo"; then write_push_report PASS || return 1
    else rc=$?; write_push_report FAIL || true; return "$rc"; fi
}

# Global conditional-identity implementation overrides the old local writer.
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/global.sh"
