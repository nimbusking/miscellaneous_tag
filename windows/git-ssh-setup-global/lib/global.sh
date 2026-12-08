#!/usr/bin/env bash

global_storage() {
    init_storage || return 1
    mkdir -p -- "$SETUP_ROOT/active" "$SETUP_ROOT/identities" "$SETUP_ROOT/backups" "$SETUP_ROOT/reports" || return 1
    if [[ -n ${GIT_CONFIG_GLOBAL:-} ]]; then
        GLOBAL_FILE=$GIT_CONFIG_GLOBAL
        [[ $GLOBAL_FILE != /dev/null ]] || { fail 'GIT_CONFIG_GLOBAL=/dev/null，无法发布持久化规则。'; return 1; }
        if command -v cygpath >/dev/null 2>&1; then GLOBAL_FILE=$(cygpath -u "$GLOBAL_FILE"); fi
        GLOBAL_FILES=("$GLOBAL_FILE")
    else
        GLOBAL_FILE="$HOME/.gitconfig"
        GLOBAL_FILES=("$GLOBAL_FILE")
        if [[ -f ${XDG_CONFIG_HOME:-$HOME/.config}/git/config ]]; then GLOBAL_FILES+=("${XDG_CONFIG_HOME:-$HOME/.config}/git/config"); fi
    fi
    RULES_FILE="$SETUP_ROOT/global-rules.gitconfig"
    MANAGED_SSH="$SETUP_ROOT/managed-ssh.conf"
}

config_data() {
    local file=$1; shift
    MSYS2_ARG_CONV_EXCL='*' git config --file "$(ssh_path "$file")" "$@"
}

tx_begin() {
    [[ ${TX_ACTIVE:-no} != yes ]] || { fail '已有配置事务未结束。'; return 1; }
    TX_DIR=$(mktemp -d "$SETUP_ROOT/backups/transaction-$(date +%Y%m%d-%H%M%S).XXXXXXXX") || return 1
    TX_PATHS=(); TX_EXISTED=(); TX_ACTIVE=yes
}
tx_snapshot() {
    local file=$1 i=${#TX_PATHS[@]} existing
    for existing in "${TX_PATHS[@]}"; do [[ $existing != "$file" ]] || return 0; done
    [[ ! -L $file ]] || { fail "拒绝替换符号链接配置：$file"; return 1; }
    TX_PATHS+=("$file")
    if [[ -e $file ]]; then
        [[ -f $file ]] || return 1
        TX_EXISTED+=(yes)
        cp -p -- "$file" "$TX_DIR/$i.before" || return 1
    else TX_EXISTED+=(no); fi
    printf '%s\t%s\n' "${TX_EXISTED[i]}" "$file" >> "$TX_DIR/manifest.tsv"
}
tx_rollback() {
    [[ ${TX_ACTIVE:-no} == yes ]] || return 0
    local i rc=0
    for ((i=${#TX_PATHS[@]}-1; i>=0; i--)); do
        if [[ ${TX_EXISTED[i]} == yes ]]; then cp -p -- "$TX_DIR/$i.before" "${TX_PATHS[i]}" || rc=1
        else rm -f -- "${TX_PATHS[i]}" || rc=1; fi
    done
    if [[ $rc == 0 ]]; then TX_ACTIVE=no; msg "已回滚配置，备份保留：$TX_DIR"
    else fail "回滚未完全成功，请使用备份恢复：$TX_DIR"; fi
    return "$rc"
}
tx_commit() { TX_ACTIVE=no; msg "配置事务完成，原配置备份：$TX_DIR"; }

host_glob() {
    local input=$1 char i
    for ((i=0; i<${#input}; i++)); do
        char=${input:i:1}
        if [[ $char == [a-zA-Z] ]]; then printf '[%s%s]' "${char,,}" "${char^^}"
        else printf '%s' "$char"; fi
    done
}

emit_rule() { printf '[includeIf "hasconfig:remote.*.url:%s"]\n    path = "%s"\n' "$1" "$(ssh_path "$2")"; }
emit_profile_rules() {
    local id=$1 direct=$2 pattern host_pattern alias_pattern
    load_profile "$id" yes || return 1
    alias_pattern=$(host_glob "$ALIAS")
    emit_rule "$SSH_USER@$alias_pattern:*" "$IDENTITY_FILE"
    emit_rule "$SSH_USER@$alias_pattern:*/**" "$IDENTITY_FILE"
    emit_rule "ssh://$SSH_USER@$alias_pattern/**" "$IDENTITY_FILE"
    emit_rule "ssh://$SSH_USER@$alias_pattern:$PORT/**" "$IDENTITY_FILE"
    if [[ $direct == yes ]]; then
        host_pattern=$(host_glob "$HOST")
        for pattern in "$SSH_USER@$host_pattern:*" "$SSH_USER@$host_pattern:*/**" "ssh://$SSH_USER@$host_pattern/**" "ssh://$SSH_USER@$host_pattern:$PORT/**" \
            "https://$host_pattern/**" "https://$host_pattern:*/**" "http://$host_pattern/**" "http://$host_pattern:*/**"; do emit_rule "$pattern" "$IDENTITY_FILE" || return 1; done
    fi
}

emit_ssh_host() {
    local id=$1 direct=$2
    load_profile "$id" yes || return 1
    if [[ $direct == yes ]]; then printf 'Host %s %s\n' "$HOST" "$ALIAS"
    else printf 'Host %s\n' "$ALIAS"; fi
    emit_ssh_endpoint
    printf '    IdentityFile "%s"\n    IdentitiesOnly yes\n    StrictHostKeyChecking ask\n' "$(ssh_path "$KEY_PATH")"
    printf '    UserKnownHostsFile "%s"\n    ConnectTimeout 15\n' "$(ssh_path "$SSH_ROOT/known_hosts")"
}

rebuild_managed_rules() {
    local pointer id file active_ids='|'
    local rules_temp ssh_temp
    rules_temp=$(mktemp "$SETUP_ROOT/.rules.XXXXXXXX") && ssh_temp=$(mktemp "$SETUP_ROOT/.ssh.XXXXXXXX") || return 1
    : > "$rules_temp"; : > "$ssh_temp"
    for pointer in "$SETUP_ROOT"/active/*.conf; do
        [[ -f $pointer ]] || continue
        id=$(config_data "$pointer" --get active.profile) || return 1
        active_ids+="$id|"
        (emit_profile_rules "$id" yes) >> "$rules_temp" && (emit_ssh_host "$id" yes) >> "$ssh_temp" || { rm -f "$rules_temp" "$ssh_temp"; return 1; }
    done
    # Old explicit aliases keep their original identity; ordinary host URLs use
    # only the one active profile for that platform.
    for file in "$SETUP_ROOT"/profiles/*.conf; do
        [[ -f $file ]] || continue
        id=$(basename "$file" .conf)
        [[ $active_ids != *"|$id|"* ]] || continue
        [[ $(config_data "$file" --get setup.status) == ready && -f $SETUP_ROOT/identities/$id.gitconfig ]] || continue
        (emit_profile_rules "$id" no) >> "$rules_temp" && (emit_ssh_host "$id" no) >> "$ssh_temp" || return 1
    done
    # Initial clone/ls-remote/fetch can run before a repository has remote URLs.
    # A global SSH bootstrap chooses active platform keys even at that stage;
    # conditional identity files then select the fully isolated per-profile -F.
    printf 'Host *\n' >> "$ssh_temp"
    if [[ -f $SSH_ROOT/config ]]; then
        local own_line line
        own_line=$(managed_ssh_include_line)
        while IFS= read -r line || [[ -n $line ]]; do
            [[ $line != "$own_line" ]] || continue
            printf '%s\n' "$line" >> "$ssh_temp"
        done < "$SSH_ROOT/config"
    fi
    chmod 600 "$rules_temp" "$ssh_temp" && mv "$rules_temp" "$RULES_FILE" && mv "$ssh_temp" "$MANAGED_SSH"
}

managed_ssh_include_line() {
    local include_path=$MANAGED_SSH canonical_home
    canonical_home=$(cd "$HOME" && pwd -P) || return 1
    if [[ $include_path == "$canonical_home/"* ]]; then include_path="~/${include_path#"$canonical_home/"}"; fi
    printf 'Include "%s"\n' "$include_path"
}
ensure_ssh_include() {
    local config="$SSH_ROOT/config" line temp
    line=$(managed_ssh_include_line) || return 1
    if [[ -f $config ]] && grep -Fqx "$line" "$config"; then return 0; fi
    temp=$(mktemp "$SSH_ROOT/.config.global.XXXXXXXX") || return 1
    { printf '%s\nHost *\n' "$line"; if [[ -f $config ]]; then cat "$config"; fi; } > "$temp" || { rm -f "$temp"; return 1; }
    chmod 600 "$temp" && mv "$temp" "$config"
}

unset_direct_identity() {
    local file=$1 key rc
    [[ -f $file ]] || return 0
    for key in user.name user.email; do
        if config_data "$file" --unset-all "$key"; then :
        else rc=$?; [[ $rc == 5 ]] || return "$rc"; fi
    done
}

assert_no_fallback() {
    local repo="$TX_DIR/unmatched-probe"
    git init --quiet "$repo" || return 1
    if git -C "$repo" var GIT_AUTHOR_IDENT >/dev/null 2>&1; then
        fail '未匹配仓库仍获得身份，可能来自其他 include、系统配置或环境变量；拒绝发布并回滚，请先处理该来源。'; return 1
    fi
}

bootstrap_ssh_command() {
    if [[ -n "$WINDOWS_USER_SSH" ]]; then
        if [[ $WINDOWS_USER_SSH =~ ^[a-zA-Z0-9:/._-]+$ ]]; then printf '%s\n' "$WINDOWS_USER_SSH"
        else quote_sh "$WINDOWS_USER_SSH"; fi
    else
        printf '%s -F %s\n' "$(quote_sh "$(ssh_path "$SSH_BIN")")" "$(quote_sh "$(ssh_path "$MANAGED_SSH")")"
    fi
}

can_replace_bootstrap() {
    local existing=$1 desired=$2
    case "$existing" in ''|*"$(ssh_path "$MANAGED_SSH")"*) return 0 ;; esac
    [[ -n "$WINDOWS_USER_SSH" ]] || return 1
    [[ $existing == "$desired" ]] || [[ "$existing" -ef "$WINDOWS_USER_SSH" ]]
}

activate_candidate() {
    local id=$ALIAS platform=$PLATFORM file include_path found=no value
    global_storage && tx_begin || return 1
    for file in "${GLOBAL_FILES[@]}" "$RULES_FILE" "$MANAGED_SSH" "$SSH_ROOT/config" "$SETUP_ROOT/active/$platform.conf" "$IDENTITY_FILE"; do
        tx_snapshot "$file" || { tx_rollback; return 1; }
    done
    local probe_ssh existing_ssh bootstrap
    bootstrap=$(bootstrap_ssh_command) || { tx_rollback; return 1; }
    git init --quiet "$TX_DIR/preflight-probe" || { tx_rollback; return 1; }
    probe_ssh=$(git -C "$TX_DIR/preflight-probe" config --get core.sshCommand 2>/dev/null) || probe_ssh=''
    can_replace_bootstrap "$probe_ssh" "$bootstrap" || {
        fail '已有全局/系统自定义 SSH 命令，拒绝自动覆盖，请先确认原认证通道。'; tx_rollback; return 1;
    }
    config_data "$IDENTITY_FILE" user.name "$COMMIT_NAME" && config_data "$IDENTITY_FILE" user.email "$COMMIT_EMAIL" &&
        config_data "$IDENTITY_FILE" core.sshCommand "$SSH_COMMAND" && config_data "$SETUP_ROOT/active/$platform.conf" active.profile "$id" || { tx_rollback; return 1; }
    for file in "${GLOBAL_FILES[@]}"; do
        existing_ssh=$(config_data "$file" --get core.sshCommand 2>/dev/null) || existing_ssh=''
        can_replace_bootstrap "$existing_ssh" "$bootstrap" || {
            fail '存在自定义全局 core.sshCommand，拒绝自动替换；请先人工确认该 SSH 通道。'; tx_rollback; return 1;
        }
    done
    rebuild_managed_rules || { tx_rollback; return 1; }
    mkdir -p "$(dirname "$GLOBAL_FILE")" || { tx_rollback; return 1; }
    for file in "${GLOBAL_FILES[@]}"; do unset_direct_identity "$file" || { tx_rollback; return 1; }; done
    config_data "$GLOBAL_FILE" user.useConfigOnly true || { tx_rollback; return 1; }
    config_data "$GLOBAL_FILE" core.sshCommand "$bootstrap" || { tx_rollback; return 1; }
    include_path=$(ssh_path "$RULES_FILE")
    # Always place our managed include after the bootstrap and any existing
    # includes. Git config --add may insert into an earlier [include] section.
    if config_data "$GLOBAL_FILE" --fixed-value --unset-all include.path "$include_path"; then :
    else local remove_rc=$?; [[ $remove_rc == 5 ]] || { tx_rollback; return 1; }; fi
    printf '\n[include]\n    path = "%s"\n' "$include_path" >> "$GLOBAL_FILE" || { tx_rollback; return 1; }
    ensure_ssh_include && assert_no_fallback || { tx_rollback; return 1; }
    load_profile "$id" yes || { tx_rollback; return 1; }
}

# Transport must use the ordinary Git configuration, not an injected
# GIT_SSH_COMMAND; this is part of the global-rule acceptance test.
run_git() { git "$@"; }
configure_repo() {
    local repo=$1 key source expected
    for key in user.name user.email core.sshCommand; do
        if git -C "$repo" config --local --get "$key" >/dev/null 2>&1; then fail "发现局部 $key，会掩盖全局条件规则；请先使用迁移入口。"; return 1; fi
    done
    verify_commit_identity "$repo" || return 1
    expected="file:$(ssh_path "$IDENTITY_FILE")"
    for key in user.name user.email core.sshCommand; do
        source=$(git -C "$repo" config --show-origin --get "$key") || return 1
        [[ $source == "$expected"$'\t'* ]] || { fail "有效 $key 未来自所选全局身份文件。"; return 1; }
        if [[ $key == user.name ]]; then LAST_GLOBAL_NAME_SOURCE=$source; fi
        if [[ $key == user.email ]]; then LAST_GLOBAL_EMAIL_SOURCE=$source; fi
    done
}

profile_matches_url() {
    local id=$1 url=$2 direct=$3 url_host url_user='' url_port=''
    local host alias port user
    local p="$SETUP_ROOT/profiles/$id.conf"
    host=$(config_data "$p" --get setup.host); alias=$(config_data "$p" --get setup.alias)
    port=$(config_data "$p" --get setup.port); user=$(config_data "$p" --get setup.sshuser)
    if [[ $url =~ ^https?://([A-Za-z0-9.-]+)(:[0-9]+)?/ ]]; then
        [[ $direct == yes && ${BASH_REMATCH[1],,} == "${host,,}" ]]; return
    elif [[ $url =~ ^ssh://([A-Za-z0-9_.-]+)@([A-Za-z0-9.-]+)(:([0-9]+))?/ ]]; then
        url_user=${BASH_REMATCH[1]}; url_host=${BASH_REMATCH[2]}; url_port=${BASH_REMATCH[4]}
    elif [[ $url =~ ^([A-Za-z0-9_.-]+)@([A-Za-z0-9.-]+): ]]; then url_user=${BASH_REMATCH[1]}; url_host=${BASH_REMATCH[2]}
    else return 1; fi
    [[ $url_user == "$user" && ( -z $url_port || $url_port == "$port" ) ]] || return 1
    [[ ${url_host,,} == "${alias,,}" || ( $direct == yes && ${url_host,,} == "${host,,}" ) ]]
}

resolve_repo_profile() {
    local repo=$1 url pointer id file direct matches='|' count=0
    RESOLVED_ID=''
    while IFS= read -r url; do
        for file in "$SETUP_ROOT"/profiles/*.conf; do
            [[ -f $file ]] || continue
            id=$(basename "$file" .conf)
            [[ -f $SETUP_ROOT/identities/$id.gitconfig ]] || continue
            direct=no
            for pointer in "$SETUP_ROOT"/active/*.conf; do
                [[ -f $pointer ]] || continue
                [[ $(config_data "$pointer" --get active.profile) != "$id" ]] || direct=yes
            done
            if profile_matches_url "$id" "$url" "$direct" && [[ $matches != *"|$id|"* ]]; then matches+="$id|"; RESOLVED_ID=$id; count=$((count+1)); fi
        done
    done < <(git -C "$repo" config --get-regexp '^remote\..*\.url$' | while read -r _ url; do printf '%s\n' "$url"; done)
    [[ $count == 1 ]] || { if [[ $count == 0 ]]; then fail '没有匹配的平台规则。'; else fail '多个 remote 命中不同身份，拒绝自动选择；请使用明确的仓库级例外。'; fi; return 1; }
}
