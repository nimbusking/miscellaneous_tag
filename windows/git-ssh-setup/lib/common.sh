#!/usr/bin/env bash
# Shared functions. Profiles are Git-config data, never executable shell code.

msg() { printf '%s\n' "$*" >&2; }
fail() { msg "错误：$*"; return 1; }

preflight() {
    [[ ${BASH_VERSINFO[0]:-0} -ge 4 ]] || { fail '需要 Bash 4+，Windows 请使用 Git Bash。'; return 1; }
    local tool
    for tool in git ssh ssh-keygen mktemp mkdir chmod cat cp mv rm rmdir date dirname basename grep cmp; do
        command -v "$tool" >/dev/null 2>&1 || { fail "缺少命令：$tool，请先安装 Git for Windows。"; return 1; }
    done
    [[ -n ${HOME:-} ]] || { fail 'HOME 未设置。'; return 1; }
    SETUP_ROOT=${GIT_SSH_SETUP_HOME:-"$HOME/.git-ssh-setup"}
    SSH_ROOT=${GIT_SSH_SETUP_SSH_DIR:-"$HOME/.ssh"}
    # OpenSSH performs token/environment expansion in configuration paths.
    case "$SETUP_ROOT$SSH_ROOT" in
        *$'\n'*|*$'\r'*|*'"'*|*'%'*|*'$'*) fail '配置路径不能含换行、双引号、% 或 $。'; return 1 ;;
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
    SSH_BIN=$(command -v ssh) || return 1
    SSH_COMMAND="$(quote_sh "$SSH_BIN") -F $(quote_sh "$PROFILE_SSH_CONFIG")"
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

write_profile() {
    PROFILE_SSH_CONFIG="$SETUP_ROOT/ssh/$ALIAS.conf"
    PROFILE="$SETUP_ROOT/profiles/$ALIAS.conf"
    [[ ! -e $PROFILE && ! -e $PROFILE_SSH_CONFIG ]] || { fail '配置 ID 冲突。'; return 1; }
    {
        printf 'Host %s\n' "$ALIAS"
        printf '    HostName %s\n    User %s\n    Port %s\n' "$HOST" "$SSH_USER" "$PORT"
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
    cleanup_owned_temp || return 1
    [[ $rc == 0 ]] || { fail 'clone、仓库身份或拉取验证失败。'; return 1; }
    msg '临时 clone / 仓库身份 / 对象完整性验证通过，临时目录已删除。'
}
