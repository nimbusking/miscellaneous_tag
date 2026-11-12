#!/usr/bin/env bash
set -u
set -o pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
source "$SCRIPT_DIR/lib/common.sh"
preflight && global_storage || exit 1
repo=${1:-}
if [[ -z $repo ]]; then ask '仓库目录' . || exit 0; repo=$REPLY; fi
[[ $(git -C "$repo" rev-parse --is-inside-work-tree 2>/dev/null) == true ]] || { fail '不是 Git 工作区。'; exit 1; }
resolve_repo_profile "$repo" || exit 1
load_profile "$RESOLVED_ID" || exit 1
msg "配置状态：$(profile_get status)；SSH 认证：$(profile_get authentication || printf 未记录)；可选验收：$(profile_get verification || printf 未记录)"
msg "匹配配置：$ALIAS / $PLATFORM；期望身份：$COMMIT_NAME <$COMMIT_EMAIL>"
git -C "$repo" config --show-scope --show-origin --get-regexp '^(user\.(name|email|useConfigOnly)|core\.sshCommand)$' || true
verify_commit_identity "$repo" || exit 1
if ! configure_repo "$repo"; then msg '存在局部覆盖或来源不符，请按迁移工具提示检查。'; exit 1; fi
msg 'PASS：有效身份来自匹配的全局文件，仓库级身份为空。'
