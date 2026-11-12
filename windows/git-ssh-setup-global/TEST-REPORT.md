# 全局条件身份版检测报告

验收日期：2026-10-31（Asia/Shanghai）。结论：本次定义的全部自动化回归和两个授权远端的真实写入验收通过。报告针对本目录新版，不借用旧版的测试结果。

## 验证环境与隔离

Windows；Git Bash 5.3.15(2)-release；Git 2.56.0.windows.4；OpenSSH 10.6p1。通过 CMD 启动 Git Bash 脚本，未使用 PowerShell 执行开发命令。

测试使用临时 `GIT_CONFIG_GLOBAL`、独立配置存储和 SSH 目录；不替换 HOME。真实远端验收同时加载两个平台规则，复用现有授权密钥，不向仓库写入局部身份，不注入 GIT_SSH_COMMAND 强行绕过全局通道。全局身份来源检查要求实际命中对应的 identities 文件。

## 隔离回归：50/50

10 个 Shell 文件语法检查、40 个行为用例全部通过，失败 0。详见 [完整回归日志](test-results/global-logic-results.txt)。

| 覆盖范围 | 通过内容 |
| --- | --- |
| 输入与密钥 | SSH URL 校验、引号/特殊字符、空口令、加密密钥和口令模式入口 |
| 平台身份 | A/B 不同名字邮箱并存、SSH/SCP/HTTP(S) URL、无兜底、外部兜底拒绝、平台更新 |
| 现有配置保护 | 旧 include 顺序、未知自定义全局 SSH 拒绝、原 SSH 正文保留、环境覆盖拒绝 |
| 迁移 | 单仓库、跳过、局部 SSH 单独确认、指定目录扫描、锁冲突、多 remote 冲突拒绝 |
| 普通 Git | 原始地址普通 clone、实际普通 CMD commit、可选 clone 入口、身份来源查询 |
| 写入验收 | 本地真实提交/push/fetch、push 拒绝、已存在分支拒绝、空远端 |
| README | 已有文件追加空行、无文件创建、多个嵌套文件交互选择 |
| 状态与回滚 | 两个平台完整向导、失败回滚、取消不激活、菜单退出、临时目录删除防护 |
| 历史与初次传输 | 旧别名保留账号身份、无 remote 时的 SSH bootstrap |

初轮测试发现并修正 SCP 匹配跨斜杠、扫描输入被吞、首次传输缺少 remote、独立 fetch 的 remote 规则、include 排序与 MSYS 参数转换问题；最终候选代码整轮 50 项通过后未再修改 Shell 源文件。模拟 SSH 仅用于隔离行为测试，下面的远端测试走实际网络 SSH。

## 真实 GitHub / Gitea 验收：2/2

两个测试都完成：SSH 认证 → 普通原始地址 clone → 全局身份及无局部身份检查 → pull → 新分支 README 变更 → commit → push → ls-remote → 独立 fetch → 内容/身份核验 → 删除临时仓库。

真实提交身份均为 `nimbusking <kemivong@hotmail.com>`，沿用本机已知身份；平台隔离使用不同身份的证明来自上面的 Account A/B 回归，不将真实测试中的同名身份误作区分证据。

### gitea

- 仓库：`ssh://git@192.168.51.51:2222/nimbusking/omni-data-center-ui.git`
- 保留分支：`verification/git-global-identity-gitea-20261031-013846-15603`
- [真实提交 dd43e0d](http://192.168.51.51:3000/nimbusking/omni-data-center-ui/commit/dd43e0d598822753a993c4f0802bac4ddc81a032)
- 本地 commit / 远端 ls-remote / 独立 fetch：均为 `dd43e0d598822753a993c4f0802bac4ddc81a032`
- 本地及远端 README blob：均为 `36ebd8d4804c58196ab096ab8a576a10f1787eeb`
- 默认分支验证前后：均为 `50791a2d8673051bbc52bf25de14ce847caeacb9`
- 全局名字来源：`file:C:/Users/kemiv/AppData/Local/Temp/git-global-live.ZvNpQn4x/state/identities/gitea-global-live-11496.gitconfig`
- [逐项远端报告](test-results/live-push/gitea-global-live-11496-20261031-013852-22482.md)

### github

- 仓库：`git@github.com:nimbusking/auto_voice_script.git`
- 保留分支：`verification/git-global-identity-github-20261031-013853-10655`
- [真实提交 5709faf](https://github.com/nimbusking/auto_voice_script/commit/5709fafa28fdad0f506f982e0a24529b434c518c)
- 本地 commit / 远端 ls-remote / 独立 fetch：均为 `5709fafa28fdad0f506f982e0a24529b434c518c`
- 本地及远端 README blob：均为 `dd22ad1d4b9ed37f0fc782d7a22a4b4d34db8463`
- 默认分支验证前后：均为 `8f70088eb3559ea474c4763bdf24c5a5b4b9a13c`
- 全局名字来源：`file:C:/Users/kemiv/AppData/Local/Temp/git-global-live.ZvNpQn4x/state/identities/github-global-live-11496.gitconfig`
- [逐项远端报告](test-results/live-push/github-global-live-11496-20261031-013935-22408.md)

提交及 README SHA、作者/提交者全部一致，两个远端默认分支未改变，新验证分支保留供检查；没有创建 PR。远端命令原始输出见 [真实验收日志](test-results/global-live-results.txt)。测试结束后额外验证无匹配仓库不能获得兜底身份。全局来源中的临时路径为实际检查时位置，测试后已删除，不是需要用户补建的文件。

## 原配置和清理

本轮开始前备份位于同级 `git-ssh-config-backup/global-rewrite-20261031-011233`，包含存在性清单。最终对 `.gitconfig`、`.ssh/config`、`.ssh/known_hosts` 与备份逐字节比较均一致；原本不存在的 `.config/git/config` 仍不存在。详见 [完整性检查 JSON](test-results/original-config-integrity.json)。

隔离回归及真实验收的临时目录按各自所属路径校验后删除；两个额外 smoke/条件验证目录也校验规范路径、临时父目录及专属前缀后删除。未删除已有密钥、既有开发仓库或远端验证分支。备份不打入脚本 ZIP，避免分发个人配置。

## 验收边界与交付状态

- 本机原来的全局名字/邮箱仍保留，尚未自动切换到新版。运行向导、完成公钥登记和每个平台真实写入验证后才安装该平台规则。
- 未获得已有开发目录的扫描路径，所以没有对本机开发仓库做迁移。迁移流程和逐仓库确认已在隔离环境验证。
- 公钥网站登记、首次指纹核对、真实人工口令输入仍需用户完成；自动测试不伪装成已经替新环境登记公钥。实际联网验收复用已有密钥。
- 同仓库多个远端若命中不同身份，Git 原生 includeIf 可能按配置顺序覆盖。工具检测冲突并拒绝自动迁移/选择；没有全局 hook 拦截任意普通 commit。需明确仓库级例外。
- 自动化测试覆盖上述环境与场景，不能保证任意 Git 版本、网络、系统策略或异常断电下均成功。严格失败时不标记 ready，并保留备份及报告。

打包前核验源文件 LF、日志结论和证据一致性；交付 ZIP 另做 CRC、文件清单与解压字节对比。文件校验值见 SHA256SUMS；ZIP 的 SHA-256 在旁边的 `.sha256` 文件。

2026-11-12：配置发布提前提交；写入验收状态单独记录。Git Bash 隔离回归运行中，已通过语法检查、two_platforms、rollback、platform_update。测试 inherited_fallback 的断言编辑错误已修复，尚需重跑确认。未执行本机 pending 迁移和真实网络验收。

## 2026-11-12 配置发布分离复验

完整隔离回归共 52 项：50 项通过，新增 main_skip/main_cancel 因测试变量 SETUP_ROOT 未初始化失败；修正为导出的 GIT_SSH_SETUP_HOME 后，两个用例及 main_failure_rollback 均重跑通过，语法检查通过。此前运行期间修改文件导致的结果不计入本次结论。未再次完整运行 52 项。

真实只读验证：GitHub SSH 返回账号 nimbusking；GitHub auto_voice_script 的 HEAD 为 8f70088eb3559ea474c4763bdf24c5a5b4b9a13c，Gitea omni-data-center-ui 的 HEAD 为 d7bc12c04ed83cd67e10d890e2b3e7ada70cb61f；均通过普通 git ls-remote 获取。本次未创建远端提交或分支。

限制：本机 GitHub 源状态仍为 pending，managed-ssh.conf 仍含临时规则；本次只读验证不代表源状态迁移完成。继续配置入口、全平台状态总览及本机持久迁移仍待实现。
