# Git SSH 初始化脚本检测报告

检测时间：2026-10-30 23:50:37 +0800（Asia/Shanghai）。

**结论：本次约定的自动测试与真实联网验收全部通过。34 项自动测试通过、0 项失败；2 个真实平台验收通过、0 项失败。**

## 实际运行环境与方法

- Windows 原生环境，Git Bash / Bash 5.3.15，Git 2.56.0.windows.4。
- 使用 Git Bash 的真实 Bash、Git、OpenSSH 执行。CMD 仅用于启动解释器，没有使用 PowerShell。
- 用户临时切换 Full access 后，先备份原配置，再运行测试。此前沙箱中的 MSYS 启动失败不计入脚本验收通过项。
- 语法检查实际执行 `bash -n`；逻辑测试使用真实临时 Git 裸仓库、真实密钥生成及受控 SSH 传输替身；真实平台测试使用现有已登记密钥。

## 自动测试：34 / 34 PASS

| 范围 | 结果 | 实际覆盖 |
|---|---|---|
| 6 个 Shell 文件语法 | PASS | 两个入口、共享库、三个测试文件 |
| 地址与输入校验 | PASS | SSH / SCP 地址转换、大小写、端口、错主机/用户、HTTPS 拒绝、路径穿越、shell 元字符拒绝 |
| 参数与数据保存 | PASS | 空格与引号、特殊字符不执行、配置文件只作为数据、Windows 路径自动转换回归 |
| 密钥生成 | PASS | 真正的空口令、加密密钥正确/错误口令、新文件生成、不覆盖旧密钥；交互设口令分支委托 ssh-keygen |
| SSH 配置保留 | PASS | 原文保留、备份一致、重复发布幂等、配置锁、Git Bash 实际别名解析 |
| 默认目录兼容 | PASS | `~/...` Include 同时通过 Git Bash OpenSSH 和 Windows OpenSSH 的实际 `ssh -G` 解析 |
| 认证判定 | PASS | Gitea 成功、GitHub 成功退出码 1、普通退出码 1 拒绝、认证失败 |
| clone / pull | PASS | 真实 Git 对象传输、仓库身份读回、core.sshCommand 保存、工作区干净、对象检查、pull |
| 失败与清理 | PASS | clone 失败清理、禁止删除非专属目录、空仓库明确无分支可 pull |
| 交互状态机 | PASS | Gitea/GitHub 完整流程、认证重试、仓库地址重试、生成后取消保持 pending、EOF 退出、无配置退出 |
| 重复运行与配套入口 | PASS | 每次不同新密钥、保留多个配置、正确身份、目标已存在时不覆盖、跨主机拒绝 |

逐项原始输出：[logic-tests.txt](test-results/logic-tests.txt)。

## 真实服务器验收：2 / 2 PASS

| 平台 | 仓库 | 检测到的 HEAD | 结果 |
|---|---|---|---|
| Gitea | `ssh://git@192.168.51.51:2222/nimbusking/omni-data-center-ui.git` | `50791a2d8673051bbc52bf25de14ce847caeacb9` | PASS |
| GitHub | `git@github.com:nimbusking/auto_voice_script.git` | `8f70088eb3559ea474c4763bdf24c5a5b4b9a13c` | PASS |

两边均完成：SSH 认证、`ls-remote`、临时浅 clone、仓库级用户名/邮箱与 SSH 命令读回、`git fsck --connectivity-only`、工作区检查、`git pull --ff-only`、临时仓库及测试配置清理。

实际认证账号为 `nimbusking`。GitHub 的成功退出码 1 已被正确处理。两次 pull 均返回 `Already up to date.`。没有执行 push，也没有改写远端数据。

逐项真实结果：[live-tests.txt](test-results/live-tests.txt)。

## 发现的问题与完成的修复

1. **Git Bash 自动改写配置数据。** 原实现调用 Windows Git 写入路径形态的数据时，MSYS 自动转换路径，导致配置读回不一致。修复：仅在配置写入命令中关闭参数自动转换，同时显式转换真正的配置文件/仓库路径。已通过回归和真实 clone。
2. **SSH Include 的 Windows 路径语义。** `C:/...` 在 Git Bash OpenSSH 的 Include 中未被当作绝对路径，别名未生效。修复：默认目录改用 `~/...`；HOME 之外的自定义测试目录用 Git Bash 绝对路径。已分别通过两种 OpenSSH 实际解析。IdentityFile / UserKnownHostsFile 仍使用兼容路径。
3. **GitHub 成功退出码与严格错误处理。** 成功退出码 1 在启用 errexit 的测试中可能提前中断。修复：通过显式 if 捕获退出码，再结合平台和成功消息判定。已覆盖成功、拒绝、普通错误码 1。
4. **完成状态顺序。** 将 ready 状态放在别名发布及验证记录保存全部成功之后，避免保存途中失败却标记完成。

扩充用例期间的中间结果不作为交付依据；此报告只使用文件固定后最终整轮重跑的 `34/34` 与真实联网 `2/2` 结果。

## 原配置备份与完整性

- 测试前备份：`work/original-config-backup-20261030-234004/.ssh/config`。
- 另存用户可查看的备份：`../git-ssh-config-backup/ssh-config.before-validation`（不包含私钥）。
- 测试后 `cmp` 确认原 `~/.ssh/config` 与备份逐字节相同。
- SHA-256：`7e2aceefba58e8ff166141d83f517eb20c8757e6647d001882113d13e85ec75c`。
- 原本不存在的 `~/.gitconfig`、`~/.config/git/config` 测试后仍不存在。
- 本次真实验收只让 SSH 读取既有私钥，没有覆盖、修改、上传它们；没有登记或撤销网站密钥，没有更改原有 GitHub/Gitea Host 块。
- 实际环境与原配置检查输出：[environment-and-config-check.txt](test-results/environment-and-config-check.txt)。

## 验收边界

- 新公钥的网站登记需要账号持有人手动完成；测试没有自动登录网站或代办账号授权。新密钥生成和流程由隔离测试覆盖，远端认证与传输由现有已登记密钥完成真实验收。
- 用户选择设置口令时，真实交互输入交给 ssh-keygen；自动测试检查该委托分支，并另行实际验证加密密钥解锁。未把自动填充口令声称为真实人工输入测试。
- 真实验收证明上述两个仓库当时可读，不证明其他仓库 ACL、写权限或未来网络始终可用。
- 本次验收平台是 Windows Git Bash。其他操作系统、IPv6、含空格或特殊元字符的仓库远端路径不在支持范围内，脚本会明确拒绝相关输入。
- 空仓库在逻辑测试中通过 clone 与身份验证；因无分支，其 pull 不适用。两个真实验收仓库均非空，pull 已实际通过。

## 运行

```bash
bash setup-git-ssh.sh
```

完整步骤见 [README.md](README.md)。文件摘要见 [SHA256SUMS.txt](SHA256SUMS.txt)。
