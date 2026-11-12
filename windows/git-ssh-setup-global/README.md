# GitHub / Gitea SSH 与全局条件身份配置

本工具面向 Windows Git Bash。GitHub 和 Gitea 各有独立的提交身份及 SSH 密钥；配置完成后，普通 `git clone`、`git commit`、`git pull`、`git push` 会按仓库远端地址选择对应平台，无需每次设置仓库级名字和邮箱。未匹配的平台不设兜底身份。

## 1. 开始使用

安装较新的 Git for Windows，在 Git Bash 中进入解压目录，执行：

```bash
bash setup-git-ssh.sh
```

菜单：`1` 配置 GitHub，`2` 配置 Gitea，`3` 迁移已有仓库，`4` 查看身份来源，`0` 退出。配置完一个平台可继续另一个。提示中的 `q` 返回；口令输入交由 ssh-keygen 自己处理。

默认服务器：

| 平台 | SSH 主机 | 端口 | SSH 用户 | 公钥登记页面 |
| --- | --- | --- | --- | --- |
| GitHub | github.com | 22 | git | https://github.com/settings/keys |
| Gitea | 192.168.51.51 | 2222 | git | http://192.168.51.51:3000/user/settings/keys |

向导询问主机、端口、SSH 服务用户、提交用户名与邮箱（GitHub/Gitea 分开填写），Gitea 还询问网页地址。SSH 的 `git` 是服务用户，网站账号由公钥识别；提交名字与邮箱是 Git 作者元数据，不决定网站登录账号。GitHub 建议填写账号已验证邮箱或对应 noreply 邮箱。

每次完整配置都会新建独立 Ed25519 密钥，可以选择空口令或自行设置口令，不覆盖既有密钥。脚本显示公钥和登记链接，你在对应网站添加后回车。脚本不接收网站密码、令牌或密钥口令；首次 SSH 连接须自行核对服务器指纹。带口令密钥可能在后续操作中重复提示，可按本机习惯使用 ssh-agent。

## 2. 一次完整配置怎样完成

1. 检查 Bash 4+、Git、OpenSSH 和基础工具，创建专属配置目录。条件包含使用 Git 的 `hasconfig:remote.*.url`，需支持该功能的现代 Git；本次验证版本见检测报告。
2. 新建平台密钥和随机唯一 SSH 别名，保存 pending 配置，等待手工登记公钥，执行 SSH 认证。
3. 明确提示并确认：先备份，再移除直接写在全局文件中的通用 `user.name/email`，启用 `user.useConfigOnly=true`，试运行该平台条件规则。不会悄悄选一个平台作为所有仓库的默认身份。
4. 询问一个有写权限的 SSH 仓库地址和全新的验证分支。GitHub 示例：`git@github.com:nimbusking/auto_voice_script.git`；Gitea 示例：`ssh://git@192.168.51.51:2222/nimbusking/omni-data-center-ui.git`。
5. 用普通 Git 命令临时 clone、检查全局身份文件来源且没有仓库级名字/邮箱/SSH 命令；已有提交的仓库执行 pull。
6. 新建验证分支，优先选择根目录 README.md（大小写不敏感）；只有一个嵌套 README 时选它，多个时交互选择，没有时创建根目录 README.md。已有文件末尾添加一个空行，必要时先补行尾换行。仅暂存这个文件，真实 commit 和 push。
7. 用 ls-remote 比对远端 SHA，再创建独立临时 Git 仓库 fetch，比较提交 SHA、README blob、作者、提交者和连通性，并核对默认分支前后相同。远端分支使用仅允许新建的 push 约束，拒绝覆盖既有同名分支。
8. 配置发布成功即标记 ready；后续写入验收可输入 q 跳过。验收成功记录 verification=passed，固化 Markdown 报告并删除临时仓库，远端新分支保留。

失败时可以修正地址或权限重试；发布阶段失败或正常捕获中断会回滚本次全局/SSH 配置；发布成功后的可选验收取消或失败保留配置。已登记的公钥、新密钥和已经推到远端的验证分支保留，不自动删除。断电或强制结束进程无法保证 trap 执行，需根据备份清单人工恢复。

## 3. 全局隔离原理

`~/.gitconfig` 只保存严格身份开关、SSH 初次传输入口和受管理 include。`~/.git-ssh-setup/global-rules.gitconfig` 使用条件 include，将 remote URL 匹配到对应的 `identities/<配置ID>.gitconfig`；名字、邮箱以及专用 `core.sshCommand` 同时来自该文件。

普通主机地址的 SCP/SSH/HTTP(S) 形式均有匹配规则；SSH 支持配置端口和无显式端口的形式，主机名大小写兼容。条件规则负责 HTTP(S) 仓库的提交身份，HTTP(S) 登录认证本身不在这个 SSH 工具的配置范围内。首次 clone 或 ls-remote 还没有仓库 remote 元数据时，通过受管理的全局 SSH 配置按主机选密钥；仓库有远端后再由条件文件选择专用 SSH 命令。

默认结构：

```text
~/.gitconfig                           全局入口、严格身份开关、SSH bootstrap
~/.ssh/config                         新增受管理 Include，原有正文保留
~/.ssh/known_hosts                    主机信任记录
~/.ssh/git-ssh-setup/<配置ID>/         每次新建的私钥与公钥
~/.git-ssh-setup/
  profiles/<配置ID>.conf               平台、身份、密钥路径、验证状态
  ssh/<配置ID>.conf                    平台专用 SSH 配置
  identities/<配置ID>.gitconfig        该账号的名字、邮箱、SSH 命令
  active/github.conf、gitea.conf       每个平台当前普通主机账号
  global-rules.gitconfig               条件 include
  managed-ssh.conf                     初次传输、当前主机及历史别名
  backups/transaction-*/               改动前快照与 manifest.tsv
  backups/migrate-*/                   逐仓库迁移前后配置、报告
  reports/*.md                        真实提交及远端核验报告
```

GitHub A 与 Gitea B 同时存在全局配置体系中，各自生效。重配同一平台后，普通主机地址只使用最新账号；旧密钥文件保留，曾经成功配置的旧别名仍使用对应旧身份。需要明确选择历史账号时使用别名地址，可通过配套 clone 工具生成。当前菜单支持一个 GitHub 和一个 Gitea 的活动普通主机账号，并不是任意数量服务实例的管理器。

如果原本已有通用全局名字和邮箱，确认后会从 `~/.gitconfig` 以及存在的 XDG Git 全局文件中移除直接配置，备份先行。其他 include 或系统文件如果继续提供兜底身份，检测会拒绝发布并回滚，不擅自修改它们。已有未知的全局/系统 `core.sshCommand` 也会拒绝自动覆盖，避免破坏原认证通道。非平台规则和原 SSH 正文保留。

## 4. 以后怎样 clone 和提交

完整设置两个平台后，可以直接在 Git Bash 或 CMD 使用：

```bash
git clone git@github.com:nimbusking/auto_voice_script.git
git clone ssh://git@192.168.51.51:2222/nimbusking/omni-data-center-ui.git
cd auto_voice_script
git config --show-scope --show-origin --get user.name
git config --show-scope --show-origin --get user.email
git var GIT_AUTHOR_IDENT
```

身份来自 global 条件文件，不需要给每个新仓库再次执行 `git config user.name/email`。只有已匹配的远端才启用平台身份；本地刚 init 尚未添加 remote 或其他平台仓库需要明确的仓库级身份。`git config --global user.name` 在仓库外没有值是预期行为，应在仓库里查看有效身份与来源。

可选便利工具：

```bash
bash git-platform-clone.sh --list
bash git-platform-clone.sh <配置ID> git@github.com:owner/repo.git /e/github/new-repo
bash git-identity-status.sh /e/github/new-repo
```

便利 clone 入口转换为所选配置的独立别名并核验全局来源，不再写仓库级身份。目标目录必须不存在；失败后不会自动删除用户指定目标目录。

## 5. 已有仓库迁移

旧仓库内的 `user.name/email` 或 `core.sshCommand` 优先级更高，会盖过全局规则。用菜单 3，或：

```bash
bash git-identity-migrate.sh /e/github/existing-repo
bash git-identity-migrate.sh --scan /e/github
```

只扫描指定目录，不跟随子目录符号链接，不扫描整盘；每个仓库显示对应平台、新身份及局部覆盖，默认跳过，逐一输入 y 才处理。存在局部 SSH 命令还会单独确认。先备份完整仓库配置，再通过配置锁和原文件比较安装修改，核验来源，失败安全回滚。工作区、暂存区、远端和历史提交均不变；迁移不会帮既有项目自动 commit/push。

关联 worktree、启用 worktreeConfig、没有规则或命中多个身份、并发配置锁等情况拒绝自动迁移，保留配置供人工判断。本次交付没有扫描你机器上的开发仓库；待你指定目录后再运行。

## 6. 冲突与恢复

- Git 条件 include 匹配任意 remote URL。同一个仓库同时包含 GitHub 和 Gitea（或不同账号别名）的 remote 时，普通 Git 可能按配置顺序选到最后的身份。状态和迁移工具会报告冲突并拒绝自动选择；本工具没有安装全局提交 hook，不能宣称会拦截所有普通 commit。此类仓库应明确设置仓库级例外，或调整 remote 方案。
- 仓库级配置、环境 `GIT_AUTHOR_*` / `GIT_COMMITTER_*`、命令行 `git -c` 可覆盖全局身份；`GIT_SSH_COMMAND/GIT_SSH` 可覆盖认证通道。向导会拒绝影响验收的 SSH/作者环境变量，不修改父 shell；状态工具帮助检查身份与来源。
- 配置事务备份的 `manifest.tsv` 按行记录“原先存在与否”和原路径，编号 `0.before`、`1.before` 与行顺序对应。恢复时先停止配置进程，核对目标路径，将原存在文件从对应 before 恢复；原不存在的文件只移除清单内本工具新增项。请勿整目录删除 `.ssh` 或 Git 配置。
- 迁移备份中的 `config.before` 是原仓库完整配置。恢复前确认没有并发 Git 配置操作，将它恢复到对应仓库 `.git/config`；不要覆盖后续自行作出的配置改动。
- 若出现 `.configure.lock` 或 `.git/config.lock`，先确认没有相关进程，再决定清理遗留锁；脚本不会擅自删除别的进程的锁。
- 新机器要重新运行向导并登记新公钥。不要把私钥随脚本目录分发，旧机器公钥是否撤销由你在网站决定。

## 7. 自检与本次验收

```bash
bash tests/run-tests.sh
```

隔离回归使用独立全局配置、临时 Git 服务和模拟 SSH；包含真实本地 commit/push/fetch 以及普通 CMD 提交，不改你的主目录配置。真实联网验收入口会推送并保留新分支，仅对你明确授权的仓库执行：

```bash
bash tests/run-live-global.sh \
  ssh://git@192.168.51.51:2222/nimbusking/omni-data-center-ui.git ~/.ssh/你的Gitea密钥 \
  git@github.com:nimbusking/auto_voice_script.git ~/.ssh/你的GitHub密钥
```

真实验收复用指定已有密钥，不等同于替你在网站登记新公钥。测试会读取原全局提交身份（或显式提供 `GIT_SSH_SETUP_TEST_NAME`、`GIT_SSH_SETUP_TEST_EMAIL`），随后在子进程隔离配置两个平台；不会给本机自动安装新版规则。本次测试证据及限制见 [TEST-REPORT.md](TEST-REPORT.md)。

开发实现分为：主菜单编排（setup）、通用密钥与远端验收（common）、全局规则和事务（global）、迁移/状态/clone 工具、隔离与真实测试。脚本保持 LF 行尾。配置目录路径暂不支持换行、制表符、双引号、百分号、美元符等会触发 SSH 展开的字符；SSH 仓库输入仅接受经过校验的 SCP 或 ssh:// 地址，不接受任意远程命令。

配置发布与可选写入验收分离：认证通过并确认发布后立即保存配置；仓库地址处输入 q 可跳过。验收失败不回滚配置。setup.status=ready 表示配置已发布；setup.verification 为 not-run/passed/failed，旧配置缺失字段表示未记录。
