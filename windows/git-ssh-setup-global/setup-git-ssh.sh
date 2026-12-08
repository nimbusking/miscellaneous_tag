#!/usr/bin/env bash
set -u
set -o pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
source "$SCRIPT_DIR/lib/common.sh"
VERIFY_TEMP='' TX_ACTIVE=no CONFIG_LOCK=''
release_lock() { if [[ -n $CONFIG_LOCK ]]; then rmdir "$CONFIG_LOCK" || return 1; CONFIG_LOCK=''; fi; }
finish() {
    local rc=$?
    cleanup_owned_temp || rc=1
    tx_rollback || rc=1
    release_lock || rc=1
    trap - EXIT
    exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

configure_inner() {
    PLATFORM=$1
    local default_host default_port key_mode key_dir page url file
    preflight && global_storage || return 1
    if [[ -n ${GIT_SSH_COMMAND:-}${GIT_SSH:-}${GIT_AUTHOR_NAME:-}${GIT_AUTHOR_EMAIL:-}${GIT_COMMITTER_NAME:-}${GIT_COMMITTER_EMAIL:-} ]]; then
        fail '当前环境有 SSH 或作者身份覆盖变量。为验证普通 Git 行为，请在新会话自行清除这些覆盖变量后再运行；脚本不修改父 shell。'; return 1
    fi
    if [[ $PLATFORM == github ]]; then default_host=github.com; default_port=443
    else default_host=192.168.51.51; default_port=2222; fi
    while :; do ask 'SSH 主机' "$default_host" || return 0; HOST=${REPLY,,}; valid_host "$HOST" && break; done
    while :; do ask 'SSH 端口' "$default_port" || return 0; PORT=$REPLY; valid_port "$PORT" && break; done
    while :; do ask 'SSH 服务用户（不是网站登录名）' git || return 0; SSH_USER=$REPLY; valid_user "$SSH_USER" && break; done
    while :; do ask '该平台提交用户名' || return 0; COMMIT_NAME=$REPLY; single_line "$COMMIT_NAME" && break; done
    while :; do ask '该平台提交邮箱' || return 0; COMMIT_EMAIL=$REPLY; valid_email "$COMMIT_EMAIL" && break; done
    if [[ $PLATFORM == github ]]; then page=https://github.com/settings/keys
    else ask 'Gitea 网页地址' "http://$HOST:3000" || return 0; [[ $REPLY =~ ^https?://[^[:space:]]+$ ]] || return 1; page="${REPLY%/}/user/settings/keys"; fi
    while :; do ask '新密钥：1=空口令；2=交互设置口令' 2 || return 0; key_mode=$REPLY; [[ $key_mode == 1 || $key_mode == 2 ]] && break; done
    key_dir=$(mktemp -d "$SSH_ROOT/git-ssh-setup/$PLATFORM-XXXXXXXX") || return 1
    ALIAS=$(basename "$key_dir"); ALIAS=${ALIAS,,}; KEY_PATH="$key_dir/id_ed25519"
    generate_key "$key_mode" && write_profile && load_profile "$ALIAS" yes || return 1
    msg "请将公钥添加到对应网站账号：$page"; cat "$KEY_PATH.pub" || return 1
    msg '首次连接请核对主机指纹；GitHub 官方指纹：https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints'
    ask '登记完成后回车继续' || return 0
    while ! test_auth; do ask '1=重试；其他=返回' 1 || return 0; [[ $REPLY == 1 ]] || return 0; done
    msg '接下来将备份全局 Git/SSH 配置，移除通用全局名字和邮箱，只为匹配平台启用身份。'
    msg '将更新该平台当前生效账号，保留旧密钥及明确使用旧别名的配置；没有匹配规则的仓库不得猜测身份。'
    ask '输入 y 发布配置，发布失败会回滚' n || return 0
    [[ $REPLY == y || $REPLY == Y ]] || return 0
    CONFIG_LOCK="$SETUP_ROOT/.configure.lock"
    mkdir "$CONFIG_LOCK" 2>/dev/null || { CONFIG_LOCK=''; fail '另一配置进程或遗留配置锁存在，请检查。'; return 1; }
    activate_candidate || return 1
    tx_snapshot "$PROFILE" || return 1
    profile_set status ready && profile_set authentication passed && profile_set verification not-run || return 1
    tx_commit || return 1
    release_lock || return 1
    msg "配置已保存并激活：$ALIAS；跳过或取消验收不会撤销配置。"
    while :; do
        ask '用于真实提交/push 验收的 SSH 仓库地址（q 跳过；须有写权限）' || return 0; url=$REPLY
        map_repo_url "$url" || continue
        ask '新建并保留的验证分支' "verification/git-global-identity-$PLATFORM-$(date +%Y%m%d-%H%M%S)-$RANDOM" || return 0
        VERIFY_BRANCH=$REPLY
        git check-ref-format --branch "$VERIFY_BRANCH" >/dev/null || continue
        msg '即将用普通 Git 命令进行 clone、全局身份解析、commit、push 与独立 fetch；不写仓库级身份。'
        # Verify the user-supplied raw address, not just the generated alias.
        MAPPED_URL=$url
        if run_git ls-remote -- "$url" </dev/null && verify_clone; then
            profile_set verifiedurl "$url" && profile_set verifiedbranch "$LAST_PUSH_BRANCH" &&
                profile_set verifiedcommit "$LAST_PUSH_COMMIT" && profile_set verificationreport "$LAST_PUSH_REPORT" &&
                profile_set verifiedat "$(date '+%Y-%m-%d %H:%M:%S %z')" && profile_set verification passed || return 1

            msg "完整配置完成：$ALIAS；以后可普通 git clone/commit，按远端自动使用此平台身份。"
            msg '已有仓库若有局部身份仍会覆盖规则，请用迁移菜单处理。'
            return 0
        fi
        profile_set verification failed || return 1
        msg '未完成验证：可修正地址/权限后重试，q 返回并保留已发布配置。已推送的新分支不会自动删除。'
        [[ -z $VERIFY_TEMP ]] || return 1
    done
}

configure_platform() {
    local rc=0
    configure_inner "$1" || rc=$?
    cleanup_owned_temp || rc=1
    tx_rollback || rc=1
    release_lock || rc=1
    return "$rc"
}
main() {
    local choice
    while :; do
        msg ''; msg '1) 配置 GitHub 全局条件身份'; msg '2) 配置 Gitea 全局条件身份'
        msg '3) 迁移已有仓库（单仓库或指定目录扫描）'; msg '4) 查看仓库有效身份与冲突'; msg '0) 退出'
        printf '请选择 [0]: ' >&2; IFS= read -r choice || return 0
        case ${choice:-0} in
            1) configure_platform github || msg '配置失败，未记为完成。' ;;
            2) configure_platform gitea || msg '配置失败，未记为完成。' ;;
            3) bash "$SCRIPT_DIR/git-identity-migrate.sh" ;;
            4) bash "$SCRIPT_DIR/git-identity-status.sh" ;;
            0|q|Q) return 0 ;;
            *) msg '请输入 0～4。' ;;
        esac
    done
}
main "$@"
