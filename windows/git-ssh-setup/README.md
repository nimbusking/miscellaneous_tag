# GitHub / Gitea SSH 交互式初始化

## 场景与已确认的方案

在同一台 Windows 开发机上使用远程 GitHub 与内网 Gitea，要求两套 SSH 密钥、提交身份互相隔离，保留既有 GitHub 配置，并在新环境中通过一个脚本完成配置与实际 clone 验证。

本次原环境的 Gitea 网页是 `http://192.168.51.51:3000/`，SSH 服务是 `192.168.51.51:2222`，示例仓库为 `ssh://git@192.168.51.51:2222/nimbusking/omni-data-center-ui.git`。网页端口与 SSH 端口不是同一个端口。GitHub 使用 `github.com:22`。

按用户确认实现：

- 主菜单：`1` 配置 Gitea、`2` 配置 GitHub、`0` 退出。配置一个平台后回到菜单，可继续另一个。
- 每次进入完整配置流程都新建 Ed25519 密钥，不复用、不覆盖现有密钥；口令由用户选择。
- 每次使用独立 SSH 别名，原来的 `github.com`、Gitea IP 等 Host 块保持原文。
- 分别询问每个平台的提交用户名和邮箱，保存为数据；不写全局 `user.name` / `user.email`。
- 验证 clone 写入仓库级身份，验证结束后删除临时仓库。
- 提供配套 clone 命令：以后自动写入所选平台的仓库级身份，并保存专用 SSH 命令供该仓库后续 pull/push 使用。
- 公钥由用户在网站账号设置中登记。脚本不收集网站密码、访问令牌，也不自动代办账号授权。

## 文件

```text
git-ssh-setup/
  setup-git-ssh.sh            # 交互式入口
  git-platform-clone.sh      # 日后开发用的 clone 入口
  lib/common.sh              # 输入校验、配置、SSH 与 clone 验证
  tests/run-tests.sh         # 不访问真实服务器的自动测试
  tests/cases.sh             # 测试用例
  tests/run-live-tests.sh    # 复用既有密钥的真实服务器验收
  TEST-REPORT.md             # 检测报告
```

请一起保留这些文件，不要单独移动入口脚本而丢失 `lib/`。

## 环境准备

安装 Git for Windows，并在 **Git Bash** 中运行。需要 Bash 4+、Git、OpenSSH 及 Git Bash 自带的基础工具。脚本不会自动安装软件，也不调用 PowerShell。

```bash
cd /d/你的目录/git-ssh-setup
bash setup-git-ssh.sh
```

本交付针对 Windows Git Bash。源码使用 Bash 语法，并非可用 `sh script.sh` 启动的 POSIX sh 脚本；其他操作系统不在本次实际验收范围内。

在受限 Codex 执行环境中，MSYS/Bash 可能因创建运行对象被拒绝而根本无法启动，例如 `NtCreateDirectoryObject ... 0xC0000022`；这与远端仓库权限是不同问题。用户本机 Git Bash 与受限代理环境应分开判断，不能仅凭代理环境错误断言 D 盘不存在。

## 交互步骤

1. 选择平台。
2. 输入 SSH 主机、SSH 端口、SSH 服务用户。Gitea 默认 `192.168.51.51` / `2222`；GitHub 默认 `github.com` / `22`；服务用户默认 `git`，它不等于网站登录名。
3. 输入该平台的提交用户名、邮箱。GitHub 邮箱可使用你在 GitHub 设置中确认的 noreply 邮箱。
4. Gitea 额外询问网页地址，生成账号 SSH 密钥设置页面提示。
5. 选择新私钥是否设置口令。选择设置时由 `ssh-keygen` 自己交互读取口令，脚本不读取、打印或保存它。不设口令时实际传入 Bash 空参数 `-N ""`，并立即验证私钥可用空口令解锁，防止本次排障中发生过的“把引号误当成口令”。
6. 脚本显示新公钥和登记页面。在网站账号的 SSH 密钥设置中添加公钥，完成后回到 Git Bash 按回车。若希望访问账号有权限的多个仓库，应添加账号级 SSH 密钥，而非单仓库 deploy key。
7. 首次连接时核对服务器主机指纹，再由你确认 `yes`。私服指纹请向管理员核实；GitHub 指纹可参见 [GitHub 官方指纹](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints)。脚本保留 `StrictHostKeyChecking ask`，不自动信任扫描到的主机。
8. 脚本认证 SSH。GitHub 的成功消息通常伴随退出码 `1`，代码结合平台、退出码和成功消息判断，不把所有退出码 `1` 当成成功。参见 [GitHub 官方认证说明](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/testing-your-ssh-connection)。
9. 输入一个你有权限的 SSH 仓库地址。脚本检查主机、用户和显式端口与本配置一致，然后转换成新别名。
10. 运行 `git ls-remote`，在专属临时目录执行浅 clone，写入仓库级身份，检查配置读回值、工作区与对象连通性，有提交时执行 `git pull --ff-only`。
11. 删除且仅删除本次创建、有标记、路径校验通过的临时目录。删除失败不记为验证成功。
12. 验证通过后，备份原 SSH config，再增加独立别名的 Include；最后将配置状态记为 `ready`。未完成的配置保持 `pending`，配套 clone 入口拒绝使用它。

输入字段可用 `q` 返回菜单；标准输入结束会退出，不会无限重试。认证失败可原地重试；仓库验证失败可修改地址后继续，或用 `q` 返回。

若有口令的密钥未加载到你自己的 ssh-agent，SSH 可能在各次连接时重复询问口令。脚本不会保存口令，也不会为了无人值守验证擅自去掉用户选择的口令。

## 日常 clone 和提交身份

查看已有配置：

```bash
bash git-platform-clone.sh --list
```

配置成功时向导会显示实际配置 ID。使用它克隆开发仓库：

```bash
bash git-platform-clone.sh gitea-xxxxxxxx \
  ssh://git@192.168.51.51:2222/nimbusking/omni-data-center-ui.git \
  /d/projects/omni-data-center-ui

bash git-platform-clone.sh github-xxxxxxxx \
  git@github.com:nimbusking/auto_voice_script.git \
  /d/projects/auto_voice_script
```

目标目录必须不存在，含空格时请加引号。配套 clone 使用完整 clone；仅验证步骤使用 `--depth 1`。

完成后可以：

```bash
cd /d/projects/auto_voice_script
git config --local --get user.name
git config --local --get user.email
git pull
```

只有通过配套入口克隆的仓库会自动写入对应身份。自行使用原始地址 `git clone` 不会凭空获得仓库级身份；使用独立别名直接 clone 也只解决密钥选择，不会自动写入提交身份。这是用户选择“仓库级隔离”而非全局身份的结果。[Git 配置作用域说明](https://git-scm.com/docs/git-config)

配套入口在本次进程中指定 `GIT_SSH_COMMAND` 以选中专用配置，并在新仓库保存 `core.sshCommand`。它不修改父 shell、Git Bash 启动文件或全局 SSH 环境变量。如果你原来导出了 `GIT_SSH_COMMAND` / `GIT_SSH`，这些变量仍可能影响之后手动执行的 Git 命令；脚本会提示，不会擅自修改已有环境。

## 数据存储与原配置保留

默认目录：

```text
~/.ssh/git-ssh-setup/<本次唯一目录>/id_ed25519       # 私钥
~/.ssh/git-ssh-setup/<本次唯一目录>/id_ed25519.pub   # 公钥
~/.git-ssh-setup/profiles/<配置ID>.conf             # 平台身份数据
~/.git-ssh-setup/ssh/<配置ID>.conf                  # 专用SSH配置
~/.ssh/config.bak.<时间>.<进程号>.<随机数>           # 发布别名前的备份
```

配置文件通过 `git config --file` 读写，作为数据处理，绝不 `source` 或 `eval`。只有共享脚本库由入口加载。

原 SSH config 的字节内容保留在新增 Include 后面；`Host *` 用于重置 Include 后的匹配上下文。若文件是符号链接或存在配置锁，脚本停止自动发布，避免改坏人工管理的配置。私钥、全局 Git 配置和 shell 启动文件不被覆盖。

专用 SSH 操作使用 `ssh -F <专用配置>`，防止既有通配符 Host 块或其他平台密钥干扰验证和配套 clone。Git Bash 下把 IdentityFile 和 UserKnownHostsFile 路径写成 `C:/...`；默认配置目录的 Include 使用 `~/.git-ssh-setup/...`，以兼容两种 OpenSSH。Include 对绝对路径的解析与 IdentityFile 不同，不能把 `C:/...` 直接套用到 Include。

验证中主动退出或失败时，已生成的私钥与 `pending` 数据保留用于排查，不自动删除或覆盖。重复配置会按要求再生成一把新密钥。若不再使用，请先确认用途，再自行删除网站上的对应公钥和本机对应文件；脚本不会自动撤销服务器授权。

`GIT_SSH_SETUP_HOME` 与 `GIT_SSH_SETUP_SSH_DIR` 可指定独立存储位置，测试用例使用它们隔离测试，不修改用户 `HOME`。自定义目录必须是 Git Bash 绝对路径；支持空格，不支持换行、双引号、`%`、`$` 等会干扰 OpenSSH 路径解释的字符。存储目录位于 HOME 之外时，Include 使用 Git Bash 绝对路径，此类自定义布局仅承诺 Git Bash 客户端支持；正常使用建议保留默认目录。

## 输入范围与失败处理

- SSH 主机支持 IPv4、DNS 主机名；当前不支持 IPv6 字面地址。
- 接受 SCP 风格或 `ssh://` 风格地址。HTTPS、本地路径、跨主机、跨用户或显式端口不匹配的地址会被拒绝。
- 仓库路径接受当前语言环境下的字母、数字、下划线、点、横线与目录分隔符；不接受空格、shell 元字符、`.` / `..` 路径段或重复斜杠。
- 配套 clone 失败后保留目标目录，不自动删除用户指定的开发目录。临时验证则按所有权标记安全清理。
- 空远端支持 clone 和身份验证；不存在提交时没有可 pull 的分支，脚本明确提示该项不适用，不虚报 pull 成功。
- 不执行 push，不证明写入或管理权限；clone/pull 成功只证明当时对所提供仓库的读取权限。其他仓库仍由平台 ACL 决定。
- 出错后修复网络、账号权限、公钥或路径，再按提示重试；不会以关闭主机校验、替换已有密钥等方式掩盖错误。

## 自动检测

不联网的自动化测试：

```bash
bash tests/run-tests.sh
```

测试用专属临时目录、隔离 Git 配置、真实 Git 裸仓库及受控 SSH 传输替身验证逻辑；不会注册真实网站公钥或改动现有配置。测试输出逐项 PASS/FAIL，汇总 `failed=0` 才通过。替身服务器用于逻辑覆盖，不等于真实 GitHub/Gitea 验收。

真实联网验收（复用已有密钥，不改动它们）：

```bash
bash tests/run-live-tests.sh \
  ssh://git@192.168.51.51:2222/nimbusking/omni-data-center-ui.git \
  ~/.ssh/id_ed25519_gitea_192_168_51_51 \
  git@github.com:nimbusking/auto_voice_script.git \
  ~/.ssh/id_ed25519
```

此脚本读取现有公钥指纹记录到独立测试目录，用已有私钥执行认证、仓库读取、临时 clone、身份读回、对象检查、pull 与清理；不修改原 `~/.ssh/config`，也不新增网站密钥。真实验收不等于自动验证“网站公钥登记 UI”；登记新公钥仍是正式向导中的人工交接点。

最终测试状态、实际运行环境、发现的问题与修复记录见 [TEST-REPORT.md](TEST-REPORT.md)。只有真实执行且通过的项目才能标记 PASS。

## 本次实际验收结果

2026-10-30：34 项自动测试和 Gitea/GitHub 两个平台的真实 SSH clone/pull 验收全部通过。测试前已备份原配置，测试后确认原 SSH 配置逐字节未变。详细证据与覆盖边界见检测报告。
