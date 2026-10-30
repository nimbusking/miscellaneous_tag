#!/usr/bin/env bash
set -u
set -o pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

main() {
    preflight || return 1
    if [[ ${1:-} == --list ]]; then
        local file
        for file in "$SETUP_ROOT"/profiles/*.conf; do
            [[ -f $file ]] || continue
            printf '%s\t%s\t%s\n' "$(basename -- "$file" .conf)" "$(git config --file "$file" --get setup.status)" "$(git config --file "$file" --get setup.email)"
        done
        return 0
    fi
    [[ $# == 3 ]] || { msg '用法：bash git-platform-clone.sh <配置ID> <仓库SSH地址> <目标目录>'; msg '查看配置：bash git-platform-clone.sh --list'; return 2; }
    local id=$1 url=$2 target=$3
    [[ -n $target && $target != -* && ! -e $target && ! -L $target ]] || { fail '目标目录必须尚不存在；不会覆盖或删除已有目录。'; return 1; }
    load_profile "$id" && map_repo_url "$url" || return 1
    msg "使用 $id 克隆：$MAPPED_URL"
    run_git clone -- "$MAPPED_URL" "$target" || { fail 'clone 失败；为保护数据，不自动删除目标目录。'; return 1; }
    configure_repo "$target" || { fail '仓库已克隆，但身份设置失败，请勿提交；检查目录权限后重试配置。'; return 1; }
    msg "clone 完成；仓库身份：$COMMIT_NAME <$COMMIT_EMAIL>"
    msg '该仓库已保存专用 SSH 配置，后续可直接 git pull / git push（仍受平台权限控制）。'
    if [[ -n ${GIT_SSH_COMMAND:-}${GIT_SSH:-} ]]; then msg '注意：父 shell 的 GIT_SSH_COMMAND/GIT_SSH 会优先影响后续普通 Git 命令；本脚本未修改这些变量。'; fi
}
main "$@"
