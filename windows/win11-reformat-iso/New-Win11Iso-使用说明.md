# New-Win11Iso.ps1 使用说明

`New-Win11Iso.ps1` 将微软官方 Windows 11 x64 ISO 重新封装为可启动的安装镜像。从成品 ISO 启动并执行全新安装时，脚本写入的设置会跳过安装程序的 **TPM 2.0、安全启动和 4 GB 内存**检查。此流程适用于从安装介质启动，已有 Windows 中运行 `setup.exe` 的就地升级有单独的兼容性检查。[Rufus FAQ](https://github.com/pbatard/rufus/wiki/FAQ)

## 运行前准备

1. 准备微软官方的 **Windows 11 x64 ISO**，以及最新版 `New-Win11Iso.ps1`。[下载 Windows 11](https://www.microsoft.com/zh-cn/software-download/windows11)
2. 在制作镜像的 Windows 电脑上运行 `adksetup.exe`，在功能列表中勾选 **部署工具（Deployment Tools）**。该组件包含打包所需的 `oscdimg.exe`。脚本使用原版 ISO 自带的 WinPE，WinPE 加载项可以跳过。[下载 Windows ADK](https://learn.microsoft.com/zh-cn/windows-hardware/get-started/adk-install) · [微软部署工具说明](https://learn.microsoft.com/en-us/windows/deployment/customize-boot-image#step-1-download-and-install-adk)
3. 以**管理员身份**打开 Windows PowerShell。脚本要求 PowerShell 5.1 或更高版本，以下示例使用系统自带的 `powershell.exe`。
4. 将输出位置设在**本地 NTFS 卷上已存在的目录**。脚本会在该目录下同时存放安装文件副本和待验证的 ISO。建议预留原版 ISO 大小的两倍，再多留几 GB 给映像修改和临时文件。

## 按当前电脑的路径运行

以下示例使用脚本所在的 `F:\Downloads` 和已确认的 `G:` 盘 ADK 安装位置。先运行两行命令，确认 `Test-Path` 返回 `True`。

```powershell
$oscdimg = 'G:\Program Files (x86)\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe'
Test-Path -LiteralPath $oscdimg -PathType Leaf
```

在**同一个管理员 PowerShell 窗口**运行以下命令，然后在弹出的窗口中选择原版 ISO。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File 'F:\Downloads\New-Win11Iso.ps1' -OscdimgPath $oscdimg
```

默认把成品保存到**原版 ISO 所在目录**，文件名为 `<原文件名去掉扩展名>-Custom.iso`。例如选中 `F:\Downloads\Win11.iso`，成品路径就是 `F:\Downloads\Win11-Custom.iso`。`$oscdimg` 是当前窗口的变量，换窗口后需要重新赋值，并通过 `-OscdimgPath` 传给脚本。

### 直接指定原版 ISO 和成品路径

修改下面的示例路径后整段执行。适合重复封装，也适合把成品放到另一块 NTFS 磁盘。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass `
  -File 'F:\Downloads\New-Win11Iso.ps1' `
  -OscdimgPath $oscdimg `
  -InputIso 'F:\Downloads\Win11.iso' `
  -OutputIso 'F:\Downloads\Win11-Custom.iso'
```

| 参数 | 用途 | 省略时的行为 |
| --- | --- | --- |
| `-InputIso` | 原版 `.iso` 文件路径 | 弹出文件选择窗口 |
| `-OutputIso` | 成品 `.iso` 文件路径 | 在原版 ISO 旁生成 `-Custom.iso` 文件 |
| `-OscdimgPath` | `oscdimg.exe` 的完整路径 | 先查找 Windows ADK 的标准安装位置，再查找 `PATH` |

## 如何确认封装成功

1. 挂载并复制原版 ISO 的安装文件。
2. 从 `sources\boot.wim` 读取启动映像索引，写入三项安装检查设置。提交后重新挂载并读回注册表，确认设置已保存。
3. 用 `oscdimg.exe` 生成待验证的 ISO。镜像包含 UEFI 启动项，原版介质带有传统 BIOS 启动文件时也会生成 BIOS 启动项。
4. 检查成品 ISO 的启动目录，重新挂载并用 SHA-256 核对 `boot.wim`、安装映像和关键启动文件。通过检查后才保存到指定路径。

看到 **`完成。成品 ISO 位于`** 以及输出路径，表示脚本已生成并验证成品。原版 ISO 不会被改写，已有同名成品也不会被覆盖。

### 从成品 ISO 启动安装

1. 在 UEFI 虚拟机中，把 `-Custom.iso` 挂到虚拟光驱并从光驱启动。要验证跳过检查的效果，可关闭测试虚拟机的虚拟 TPM 和安全启动。
2. 使用空白虚拟磁盘完成全新安装，确认能进入磁盘选择界面，并且首次重启后安装能继续。
3. 在实体机上使用时，把成品 ISO 写入可启动 U 盘，再从目标电脑的启动菜单选择该 U 盘。写入镜像会清除目标 U 盘上的数据。

脚本已通过 PowerShell 语法检查和 14 项模拟回归，包括隐藏注册表日志修复。最新修复的 Windows 实际封装和成品启动仍需验证。

Windows 11 24H2 起的 x64 版本还需要处理器支持 `POPCNT` 和 `SSE4.2`。微软对不符合要求的设备不保证提供更新。[Rufus FAQ](https://github.com/pbatard/rufus/wiki/FAQ) · [微软关于不符合最低要求的设备的说明](https://support.microsoft.com/zh-cn/windows/experience/compatibility/windows-11-on-devices-that-don-t-meet-minimum-system-requirements)

## 常见问题

| 现象 | 处理方法 |
| --- | --- |
| `找不到 oscdimg.exe` | 确认 ADK 已安装「部署工具」。若装在 `G:` 等自定义位置，先用 `Test-Path` 核对工具路径，再在运行脚本的命令里传 `-OscdimgPath $oscdimg`。 |
| `Get-Item` 找不到 `SYSTEM-verify.LOG1` | 这是旧版处理隐藏注册表日志时的错误。用修复后的 `New-Win11Iso.ps1` 替换实际运行路径下的旧文件，再重新封装。 |
| `输出路径已存在` | 用 `-OutputIso` 指定一个新的文件名，例如 `F:\Downloads\Win11-Custom-v2.iso`。 |
| `输出目录不存在`、磁盘空间不足或 DISM 挂载失败 | 确认目标目录已创建，并位于空间足够的本地 NTFS 卷上。查看 DISM 原始报错，保留失败阶段和退出码。 |
| 提示镜像缺少 `bootx64.efi`、`boot.wim` 或 `install.wim` / `install.esd` | 重新选择微软官方 Windows 11 x64 ISO。 |
| 校验失败或提示工作目录已保留 | 查看终端最先出现的错误，记录文件名和报错阶段。如果保留了 `.win11iso-*` 工作目录并提示尚未卸载，先检查挂载状态，避免直接删除仍在使用的目录。 |

检查 `F:` 盘的文件系统和剩余空间时，可运行以下命令。如果输出盘是其他盘符，把 `F` 换成对应字母。

```powershell
Get-Volume -DriveLetter F | Select-Object DriveLetter, FileSystem,
  @{Name = 'FreeGiB'; Expression = { [math]::Round($_.SizeRemaining / 1GB, 1) }}
```
