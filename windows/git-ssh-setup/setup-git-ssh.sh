#!/usr/bin/env bash
set -u
set -o pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
VERIFY_TEMP=''
trap 'cleanup_owned_temp || true' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

configure_platform() {
    PLATFORM=$1
    local default_host default_port key_mode key_dir action keys_page url
    preflight && init_storage || return 1
    if [[ $PLATFORM == github ]]; then default_host=github.com; default_port=22
    else default_host=192.168.51.51; default_port=2222; fi
    while :; do
        ask 'SSH 主机（不含协议和端口）' "$default_host" || return 0; HOST=$REPLY
        valid_host "$HOST" && break; msg '请输入 IPv4 或 DNS 主机名。'
    done
    while :; do
        ask 'SSH 端口' "$default_port" || return 0; PORT=$REPLY
        valid_port "$PORT" && break; msg '端口范围为 1～65535。'
    done
    while :; do
        ask 'SSH 服务用户（通常为 git，不是网站账号）' git || return 0; SSH_USER=$REPLY
        valid_user "$SSH_USER" && break; msg 'SSH 用户格式无效。'
    done
    while :; do
        ask '该平台的提交用户名 user.name' || return 0; COMMIT_NAME=$REPLY
        single_line "$COMMIT_NAME" && break; msg '提交用户名不能为空。'
    done
    while :; do
        ask '该平台的提交邮箱 user.email' || return 0; COMMIT_EMAIL=$REPLY
        valid_email "$COMMIT_EMAIL" && break; msg '请输入包含 @ 且不含空白的邮箱地址。'
    done
    if [[ $PLATFORM == github ]]; then keys_page=https://github.com/settings/keys
    else
        while :; do
            ask 'Gitea 网页地址（用于提示添加公钥的位置）' "http://$HOST:3000" || return 0
            if [[ $REPLY =~ ^https?://[^[:space:]]+$ ]]; then keys_page="${REPLY%/}/user/settings/keys"; break; fi
            msg '网页地址应以 http:// 或 https:// 开头。'
        done
    fi
    while :; do
        ask '新密钥口令：1=不设口令；2=通过 ssh-keygen 交互设置' 2 || return 0; key_mode=$REPLY
        [[ $key_mode == 1 || $key_mode == 2 ]] && break
    done
    key_dir=$(mktemp -d "$SSH_ROOT/git-ssh-setup/$PLATFORM-XXXXXXXX") || return 1
    ALIAS=$(basename -- "$key_dir"); ALIAS=${ALIAS,,}
    KEY_PATH="$key_dir/id_ed25519"
    generate_key "$key_mode" && write_profile && load_profile "$ALIAS" yes || { msg '配置未完成；已生成的文件保留用于排查，不会覆盖旧密钥。'; return 1; }
    msg "新 SSH 别名：$ALIAS"
    msg "请在账号级 SSH 密钥页面添加以下公钥（不要添加为仅限单仓库的 deploy key）：$keys_page"
    cat -- "$KEY_PATH.pub" || return 1
    msg '首次连接时请核对主机指纹后再输入 yes；脚本不会关闭主机校验。'
    if [[ $PLATFORM == github ]]; then msg 'GitHub 官方指纹：https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints'; fi
    ask '添加完成后按回车继续' || return 0
    while :; do
        if test_auth; then break; fi
        ask '认证失败：1=重试；其他=返回主菜单' 1 || return 0
        [[ $REPLY == 1 ]] || return 0
    done
    while :; do
        ask '输入一个你有权限的仓库 SSH 地址' || return 0; url=$REPLY
        map_repo_url "$url" || continue
        msg "本次使用：$MAPPED_URL"
        if run_git ls-remote -- "$MAPPED_URL" </dev/null && verify_clone; then
            publish_alias && profile_set verifiedurl "$MAPPED_URL" &&
                profile_set verifiedat "$(date '+%Y-%m-%d %H:%M:%S %z')" && profile_set status ready || { fail '验证已通过，但保存配置失败，未标记为完成。'; return 1; }
            msg "配置及实际 clone 验证全部完成。配置 ID：$ALIAS"
            msg '今后使用配套脚本 clone（自动写入本仓库身份，不修改全局身份）：'
            printf 'bash %q %q %q %q\n' "$SCRIPT_DIR/git-platform-clone.sh" "$ALIAS" "$url" './my-project' >&2
            return 0
        fi
        msg '验证未通过，可修正仓库地址/服务权限后重试；q 返回主菜单。'
        if [[ -n $VERIFY_TEMP ]]; then fail '临时目录未能安全清理，停止重试，请检查上面的路径。'; return 1; fi
    done
}

main() {
    local choice
    msg 'Git SSH 初始化向导（Git Bash）'
    msg '原有 GitHub/Gitea 密钥、全局 Git 身份和 shell 环境变量均保留。每次配置生成新密钥。'
    while :; do
        msg ''; msg '1) 配置本地 Gitea'; msg '2) 配置远程 GitHub'; msg '0) 不配置，退出'
        printf '请选择 [0]: ' >&2
        IFS= read -r choice || return 0
        case ${choice:-0} in
            1) configure_platform gitea || msg '本次配置失败，未标记完成。' ;;
            2) configure_platform github || msg '本次配置失败，未标记完成。' ;;
            0|q|Q) return 0 ;;
            *) msg '请输入 1、2 或 0。' ;;
        esac
    done
}
main "$@"
