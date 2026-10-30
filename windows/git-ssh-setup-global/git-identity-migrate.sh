#!/usr/bin/env bash
set -u
set -o pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
source "$SCRIPT_DIR/lib/common.sh"

install_config_cas() {
    local config=$1 expected=$2 replacement=$3
    [[ ! -L $config && ! -e $config.lock ]] || return 1
    (set -o noclobber; : > "$config.lock") 2>/dev/null || return 1
    if ! cmp -s "$config" "$expected"; then rm -f "$config.lock"; return 1; fi
    if ! { cp -p "$replacement" "$config.lock" && mv "$config.lock" "$config"; }; then rm -f "$config.lock"; return 1; fi
}

migrate_one() {
    local repo=$1 config backup before after key rc local_name local_email local_ssh
    [[ $(git -C "$repo" rev-parse --is-inside-work-tree 2>/dev/null) == true ]] || { fail "不是工作区：$repo"; return 1; }
    if [[ $(git -C "$repo" rev-parse --is-bare-repository) != false ]]; then return 1; fi
    local dir common
    dir=$(git -C "$repo" rev-parse --absolute-git-dir) && common=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir) || return 1
    [[ $dir == "$common" ]] || { fail "关联 worktree 共享配置，拒绝自动迁移：$repo"; return 1; }
    if [[ $(git -C "$repo" config --get extensions.worktreeConfig 2>/dev/null) == true ]]; then fail '启用了 worktreeConfig，须人工检查两级身份，未修改。'; return 1; fi
    resolve_repo_profile "$repo" && load_profile "$RESOLVED_ID" || return 1
    local_name=$(git -C "$repo" config --local --get-all user.name 2>/dev/null) || local_name=''
    local_email=$(git -C "$repo" config --local --get-all user.email 2>/dev/null) || local_email=''
    local_ssh=$(git -C "$repo" config --local --get core.sshCommand 2>/dev/null) || local_ssh=''
    msg "仓库：$repo"; msg "平台：$PLATFORM；将使用全局身份：$COMMIT_NAME <$COMMIT_EMAIL>"
    if [[ -z $local_name$local_email$local_ssh ]]; then configure_repo "$repo" || return 1; msg '已使用正确全局身份，无需迁移。'; return 0; fi
    msg "当前局部名字：${local_name:-未设置}；邮箱：${local_email:-未设置}"
    if [[ -n $local_ssh ]]; then
        msg '存在局部 core.sshCommand，它会覆盖平台密钥选择。'
        ask '是否也移除此局部 SSH 命令？输入 y 才继续' n || return 2
        [[ $REPLY == y || $REPLY == Y ]] || return 2
    fi
    ask '先备份，再移除上述局部覆盖并切换全局规则？输入 y 确认' n || return 2
    [[ $REPLY == y || $REPLY == Y ]] || { msg '已跳过，原配置保留。'; return 2; }
    config=$(git -C "$repo" rev-parse --path-format=absolute --git-path config) || return 1
    if command -v cygpath >/dev/null 2>&1; then config=$(cygpath -u "$config"); fi
    [[ -f $config && ! -L $config && ! -e $config.lock ]] || { fail '配置不是普通文件或已被锁定。'; return 1; }
    backup=$(mktemp -d "$SETUP_ROOT/backups/migrate-$(date +%Y%m%d-%H%M%S).XXXXXXXX") || return 1
    before="$backup/config.before"; after="$backup/config.after"
    cp -p "$config" "$before" && cp -p "$config" "$after" || return 1
    msg "迁移前备份：$before"
    for key in user.name user.email core.sshCommand; do
        if config_data "$after" --unset-all "$key"; then :
        else rc=$?; [[ $rc == 5 ]] || return "$rc"; fi
    done
    install_config_cas "$config" "$before" "$after" || { fail '配置被并发修改或加锁，未覆盖。'; return 1; }
    if ! configure_repo "$repo"; then
        install_config_cas "$config" "$after" "$before" || { fail "无法安全回滚，请使用备份：$before"; return 1; }
        fail '有效身份验证失败，已恢复仓库原配置。'; return 1
    fi
    {
        printf '# 仓库全局身份迁移\n\n结果：PASS\n\n仓库：%s\n\n身份：%s <%s>\n\n备份：%s\n' "$repo" "$COMMIT_NAME" "$COMMIT_EMAIL" "$before"
        git -C "$repo" config --show-scope --show-origin --get-regexp '^user\.(name|email)$'
    } > "$backup/REPORT.md" || return 1
    msg '迁移完成：无局部身份，来源与平台全局文件一致。没有改工作区、暂存区、远端或历史提交。'
}

main() {
    preflight && global_storage || return 1
    local mode=single path='' marker repo rc failures=0 migrated=0 skipped=0
    if [[ ${1:-} == --scan ]]; then [[ $# == 2 ]] || return 2; mode=scan; path=$2
    elif [[ $# == 1 ]]; then path=$1
    elif [[ $# == 0 ]]; then
        ask '1=单仓库；2=只扫描指定目录' 1 || return 0; [[ $REPLY != 2 ]] || mode=scan
        ask '仓库或扫描目录' || return 0; path=$REPLY
    else return 2; fi
    [[ -d $path ]] || { fail '目录不存在。'; return 1; }
    path=$(cd "$path" && pwd -P) || return 1
    if [[ $mode == single ]]; then migrate_one "$path"; rc=$?; [[ $rc == 0 || $rc == 2 ]]; return; fi
    msg "只扫描明确指定目录：$path；每个仓库独立询问，不跟随子目录符号链接。"
    while IFS= read -r -d '' marker <&3; do
        repo=$(dirname "$marker")
        if migrate_one "$repo"; then migrated=$((migrated+1))
        else rc=$?; if [[ $rc == 2 ]]; then skipped=$((skipped+1)); else failures=$((failures+1)); fi; fi
    done 3< <(find -P "$path" \( -type d -name .git -prune -print0 \) -o \( -type f -name .git -print0 \))
    msg "扫描结束：通过/已迁移=$migrated；用户跳过=$skipped；需人工处理=$failures。"
    [[ $failures == 0 ]]
}
main "$@"
