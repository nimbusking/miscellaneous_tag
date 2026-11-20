#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    从 Windows 11 x64 官方 ISO 重新打包启动安装镜像。
.DESCRIPTION
    在 boot.wim 的启动映像中设置 LabConfig，供从新 ISO 启动全新安装时跳过
    TPM、安全启动和最低内存检查。需要安装 Windows ADK 的部署工具。
    输出目录应位于本地 NTFS 卷，并有空间容纳安装文件副本和成品 ISO。
.PARAMETER InputIso
    原版 ISO 路径。省略时弹出文件选择窗口。
.PARAMETER OutputIso
    成品 ISO 路径。默认在原镜像旁生成 <原文件名>-Custom.iso。
.PARAMETER OscdimgPath
    Oscdimg.exe 的完整路径。默认先查找 Windows ADK 的标准安装位置，再查找 PATH。
.EXAMPLE
    .\New-Win11Iso.ps1
.EXAMPLE
    .\New-Win11Iso.ps1 -InputIso 'D:\ISO\Win11.iso' -OutputIso 'D:\ISO\Win11-Custom.iso'
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$InputIso,

    [Parameter(Position = 1)]
    [string]$OutputIso,

    [string]$OscdimgPath
)

$ErrorActionPreference = 'Stop'
# Interpret native exit codes below, including Robocopy's nonzero copy status.
$PSNativeCommandUseErrorActionPreference = $false

function Invoke-NativeTool {
    param(
        [string]$Executable,
        [string[]]$Arguments,
        [int]$MaxSuccessCode = 0,
        [switch]$PassThru
    )

    if ($PassThru) {
        $commandOutput = & $Executable @Arguments
    }
    else {
        & $Executable @Arguments | Out-Host
    }
    $exitCode = $LASTEXITCODE
    if ($exitCode -lt 0 -or $exitCode -gt $MaxSuccessCode) {
        throw ('{0} 执行失败，退出码 {1}。' -f [IO.Path]::GetFileName($Executable), $exitCode)
    }
    if ($PassThru) { $commandOutput }
}

function Get-WimBootIndex {
    param([string]$ImagePath)

    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($ImagePath))
    try {
        $signature = [Text.Encoding]::ASCII.GetString($reader.ReadBytes(8))
        if ($reader.BaseStream.Length -lt 124 -or $signature -cne "MSWIM`0`0`0") {
            throw 'boot.wim 的文件头无效。'
        }

        # WIM header fields dwImageCount (0x2C) and dwBootIndex (0x78).
        $reader.BaseStream.Position = 0x2C
        $imageCount = $reader.ReadUInt32()
        $reader.BaseStream.Position = 0x78
        $bootIndex = $reader.ReadUInt32()
        if ($bootIndex -eq 0 -or $bootIndex -gt $imageCount) {
            throw 'boot.wim 未指定有效的启动映像。'
        }
        return $bootIndex
    }
    finally {
        $reader.Dispose()
    }
}

function Assert-IsoBootCatalog {
    param([string]$ImagePath, [bool]$RequireBios)

    # El Torito uses 2,048-byte ISO blocks and 32-byte catalog entries.
    $blockSize = 2048
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($ImagePath))
    try {
        $stream = $reader.BaseStream
        $catalogOffset = [long]0
        $ascii = [Text.Encoding]::ASCII
        # Oscdimg writes the boot record at the start of the volume descriptor set.
        for ($block = 16; $block -lt 272; $block++) {
            $offset = $block * $blockSize
            if ($offset + $blockSize -gt $stream.Length) { break }
            $stream.Position = $offset
            $descriptor = $reader.ReadBytes($blockSize)
            if ($ascii.GetString($descriptor, 1, 5) -cne 'CD001' -or $descriptor[0] -eq 255) { break }
            if ($descriptor[0] -eq 0 -and $descriptor[6] -eq 1 -and
                $ascii.GetString($descriptor, 7, 32).TrimEnd([char]0) -ceq 'EL TORITO SPECIFICATION') {
                $catalogOffset = [long][BitConverter]::ToUInt32($descriptor, 71) * $blockSize
                break
            }
        }
        if ($catalogOffset -lt 16 * $blockSize -or $catalogOffset + $blockSize -gt $stream.Length) {
            throw 'ISO 缺少有效的 El Torito 启动目录。'
        }

        $stream.Position = $catalogOffset
        $catalog = $reader.ReadBytes($blockSize)
        $checksum = 0
        for ($offset = 0; $offset -lt 32; $offset += 2) {
            $checksum += [BitConverter]::ToUInt16($catalog, $offset)
        }
        if ($catalog[0] -ne 1 -or $catalog[30] -ne 0x55 -or $catalog[31] -ne 0xAA -or
            ($checksum -band 0xFFFF) -ne 0) {
            throw 'ISO 启动目录校验失败。'
        }

        $bootPlatforms = [Collections.Generic.HashSet[int]]::new()
        $readBootEntry = {
            param([int]$EntryOffset, [int]$Platform)

            # The generated images use bootable, no-emulation entries only.
            if ($catalog[$EntryOffset] -ne 0x88 -or ($catalog[$EntryOffset + 1] -band 0x0F) -ne 0) { return }
            $imageOffset = [long][BitConverter]::ToUInt32($catalog, $EntryOffset + 8) * $blockSize
            $sectorCount = [BitConverter]::ToUInt16($catalog, $EntryOffset + 6)
            $imageEnd = $imageOffset + [Math]::Max(1, [int]$sectorCount) * 512
            if ($imageOffset -lt 16 * $blockSize -or $imageEnd -gt $stream.Length) {
                throw 'ISO 启动映像超出文件范围。'
            }
            [void]$bootPlatforms.Add($Platform)
        }

        & $readBootEntry 32 $catalog[1]
        if ($RequireBios -and -not $bootPlatforms.Contains(0x00)) {
            throw 'ISO 缺少默认的 BIOS 启动项。'
        }

        # One catalog sector is enough for the one- and two-entry Oscdimg layouts.
        $offset = 64
        $hasMoreSections = $false
        while ($offset -lt $catalog.Length -and $catalog[$offset] -ne 0) {
            $indicator = $catalog[$offset]
            if ($indicator -ne 0x90 -and $indicator -ne 0x91) { throw 'ISO 启动目录分节无效。' }
            $platform = $catalog[$offset + 1]
            $entries = [BitConverter]::ToUInt16($catalog, $offset + 2)
            $offset += 32
            $sectionEnd = $offset + $entries * 32
            if ($entries -eq 0 -or $sectionEnd -gt $catalog.Length) { throw 'ISO 启动目录分节长度无效。' }
            while ($offset -lt $sectionEnd) {
                & $readBootEntry $offset $platform
                $offset += 32
            }
            $hasMoreSections = $indicator -eq 0x90
            if (-not $hasMoreSections) { break }
        }
        if ($hasMoreSections) { throw 'ISO 启动目录分节不完整。' }
        if (-not $bootPlatforms.Contains(0xEF)) { throw 'ISO 缺少 UEFI 启动项。' }
    }
    finally {
        $reader.Dispose()
    }
}

function Get-IsoDriveRoot {
    param($DiskImage)

    for ($attempt = 0; $attempt -lt 40; $attempt++) {
        $volume = $DiskImage | Get-Volume -ErrorAction SilentlyContinue |
            Where-Object DriveLetter | Select-Object -First 1
        if ($volume) { return ('{0}:\' -f $volume.DriveLetter) }
        Start-Sleep -Milliseconds 250
    }
    throw "未能为 ISO 获取盘符。$($DiskImage.ImagePath)"
}

if (-not $InputIso) {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    try {
        $dialog.Title = '选择 Windows 11 x64 原版 ISO'
        $dialog.Filter = 'ISO 镜像 (*.iso)|*.iso'
        $dialog.CheckFileExists = $true
        if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $InputIso = $dialog.FileName
    }
    finally {
        $dialog.Dispose()
    }
}

$source = Get-Item -LiteralPath $InputIso -Force
if ($source -isnot [IO.FileInfo] -or $source.Extension -ne '.iso') {
    throw '请选择一个 .iso 文件。'
}
if (-not $OutputIso) {
    $OutputIso = Join-Path $source.DirectoryName ($source.BaseName + '-Custom.iso')
}
$outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputIso)
if ([IO.Path]::GetExtension($outputPath) -ne '.iso') {
    throw '输出路径必须以 .iso 结尾。'
}
if (Test-Path -LiteralPath $outputPath) {
    throw "输出路径已存在。请通过 -OutputIso 指定另一个文件名。`n$outputPath"
}
$outputDirectory = [IO.Path]::GetDirectoryName($outputPath)
if (-not [IO.Directory]::Exists($outputDirectory)) {
    throw "输出目录不存在。`n$outputDirectory"
}

if (-not $OscdimgPath) {
    if (${env:ProgramFiles(x86)}) {
        $adkTools = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Assessment and Deployment Kit\Deployment Tools'
        $architecture = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
        foreach ($arch in (@($architecture, 'amd64', 'x86') | Select-Object -Unique)) {
            $candidate = Join-Path $adkTools "$arch\Oscdimg\oscdimg.exe"
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $OscdimgPath = $candidate
                break
            }
        }
    }
    if (-not $OscdimgPath) {
        $command = Get-Command oscdimg.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command) { $OscdimgPath = $command.Path }
    }
}
if (-not $OscdimgPath -or -not (Test-Path -LiteralPath $OscdimgPath -PathType Leaf)) {
    throw '找不到 oscdimg.exe。请安装 Windows ADK 的部署工具，或通过 -OscdimgPath 指定该工具。'
}
$oscdimg = (Get-Item -LiteralPath $OscdimgPath -Force).FullName
$systemDirectoryName = 'System32'
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    $systemDirectoryName = 'Sysnative'
}
$systemDirectory = Join-Path $env:SystemRoot $systemDirectoryName
$dism = Join-Path $systemDirectory 'dism.exe'
$reg = Join-Path $systemDirectory 'reg.exe'
$robocopy = Join-Path $systemDirectory 'robocopy.exe'
$oscdimgDirectory = Split-Path -Parent $oscdimg
if ((Split-Path -Leaf $oscdimgDirectory) -eq 'Oscdimg') {
    $adkDism = Join-Path (Split-Path -Parent $oscdimgDirectory) 'DISM\dism.exe'
    if (Test-Path -LiteralPath $adkDism -PathType Leaf) {
        $inboxVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($dism)
        $adkVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($adkDism)
        if ($adkVersion.FileBuildPart -gt $inboxVersion.FileBuildPart -or
            ($adkVersion.FileBuildPart -eq $inboxVersion.FileBuildPart -and
                $adkVersion.FilePrivatePart -ge $inboxVersion.FilePrivatePart)) {
            $dism = $adkDism
        }
    }
}

$buildId = [guid]::NewGuid().ToString('N')
$workDirectory = Join-Path $outputDirectory ('.win11iso-' + $buildId.Substring(0, 12))
$mediaDirectory = Join-Path $workDirectory 'media'
$mountDirectory = Join-Path $workDirectory 'mount'
$stagedIso = Join-Path $workDirectory 'result.iso'
$hiveKey = 'HKLM\Win11Iso_' + $buildId
$labConfig = "$hiveKey\Setup\LabConfig"
$bypassNames = @('BypassTPMCheck', 'BypassSecureBootCheck', 'BypassRAMCheck')
$systemHivePath = 'Windows\System32\config\SYSTEM'
$biosBootFile = 'boot\etfsboot.com'
$efiBootFile = 'efi\microsoft\boot\efisys.bin'
$efiLoader = 'efi\boot\bootx64.efi'
$bootWimPath = 'sources\boot.wim'
$expectedHashes = [ordered]@{}
$stagedIsoMountAttempted = $false
$wimMountAttempted = $false
$loadedHive = $false
$createdWorkDirectory = $false

try {
    Write-Host '[1/4] 挂载并复制原版 ISO'
    # Windows shares a mounted ISO between processes. Keep the source mounted
    # until this script has finished reading it, including overlapping runs.
    $sourceLock = [Threading.Mutex]::new($false, 'Global\New-Win11Iso-SourceMount')
    $sourceLockHeld = $false
    $sourceMountAttempted = $false
    try {
        try { $sourceLockHeld = $sourceLock.WaitOne([TimeSpan]::FromMinutes(10)) }
        catch [Threading.AbandonedMutexException] { $sourceLockHeld = $true }
        if (-not $sourceLockHeld) { throw '等待其他封装进程释放原版 ISO 超时。' }

        $diskImage = Get-DiskImage -ImagePath $source.FullName
        if (-not $diskImage.Attached) {
            $sourceMountAttempted = $true
            $diskImage = Mount-DiskImage -ImagePath $source.FullName -StorageType ISO -PassThru
        }
        $sourceRoot = Get-IsoDriveRoot -DiskImage $diskImage
        foreach ($required in @($bootWimPath, $efiLoader, $efiBootFile, 'boot\boot.sdi')) {
            if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot $required) -PathType Leaf)) {
                throw "镜像缺少 $required。请使用 Windows 11 x64 官方 ISO。"
            }
        }
        $installFiles = @('sources\install.wim', 'sources\install.esd') | Where-Object {
            Test-Path -LiteralPath (Join-Path $sourceRoot $_) -PathType Leaf
        }
        if (-not $installFiles) {
            throw '镜像缺少 install.wim 或 install.esd。请使用 Windows 11 x64 官方 ISO。'
        }
        $includeBios = Test-Path -LiteralPath (Join-Path $sourceRoot $biosBootFile) -PathType Leaf
        $bootFiles = @($efiBootFile, $efiLoader, 'boot\boot.sdi', 'bootmgr', 'bootmgr.efi',
            'boot\bcd', 'efi\microsoft\boot\bcd', $biosBootFile,
            'setup.exe', 'sources\setup.exe', 'sources\setuphost.exe') | Where-Object {
            Test-Path -LiteralPath (Join-Path $sourceRoot $_) -PathType Leaf
        }

        if (Test-Path -LiteralPath $workDirectory) { throw "临时目录已存在。$workDirectory" }
        [void][IO.Directory]::CreateDirectory($workDirectory)
        $createdWorkDirectory = $true
        [void][IO.Directory]::CreateDirectory($mediaDirectory)
        [void][IO.Directory]::CreateDirectory($mountDirectory)
        # A fresh destination should report copied files without extras or mismatches.
        Invoke-NativeTool -Executable $robocopy -MaxSuccessCode 1 -Arguments @(
            $sourceRoot, $mediaDirectory, '/E', '/R:1', '/W:1', '/XJ', '/NFL', '/NDL', '/NP'
        )
        foreach ($relativePath in (@($bootFiles) + @($installFiles))) {
            $originalFile = Join-Path $sourceRoot $relativePath
            $expectedHashes[$relativePath] = (Get-FileHash -LiteralPath $originalFile -Algorithm SHA256).Hash
        }
    }
    finally {
        if ($sourceMountAttempted) {
            try {
                if ((Get-DiskImage -ImagePath $source.FullName).Attached) {
                    Dismount-DiskImage -ImagePath $source.FullName | Out-Null
                }
            }
            catch { Write-Warning "无法卸载原版 ISO。$($_.Exception.Message)" }
        }
        if ($sourceLockHeld) { $sourceLock.ReleaseMutex() }
        $sourceLock.Dispose()
    }

    Write-Host '[2/4] 修改并重新检查 boot.wim 的离线注册表'
    $bootWim = Get-Item -LiteralPath (Join-Path $mediaDirectory $bootWimPath) -Force
    $bootWim.IsReadOnly = $false
    $bootIndex = Get-WimBootIndex -ImagePath $bootWim.FullName
    Write-Host "启动映像索引 $bootIndex"

    $wimMountAttempted = $true
    Invoke-NativeTool -Executable $dism -Arguments @(
        '/Mount-Image', "/ImageFile:$($bootWim.FullName)", "/Index:$bootIndex", "/MountDir:$mountDirectory", '/CheckIntegrity'
    )
    $systemHive = Join-Path $mountDirectory $systemHivePath
    if (-not (Test-Path -LiteralPath $systemHive -PathType Leaf)) {
        throw '启动映像中找不到 SYSTEM 注册表配置单元。'
    }
    Invoke-NativeTool -Executable $reg -Arguments @('load', $hiveKey, $systemHive)
    $loadedHive = $true
    foreach ($name in $bypassNames) {
        Invoke-NativeTool -Executable $reg -Arguments @(
            'add', $labConfig, '/v', $name, '/t', 'REG_DWORD', '/d', '1', '/f'
        )
    }
    Invoke-NativeTool -Executable $reg -Arguments @('unload', $hiveKey)
    $loadedHive = $false
    Invoke-NativeTool -Executable $dism -Arguments @('/Unmount-Image', "/MountDir:$mountDirectory", '/Commit', '/CheckIntegrity')
    $wimMountAttempted = $false

    if ((Get-WimBootIndex -ImagePath $bootWim.FullName) -ne $bootIndex) {
        throw '提交后的 boot.wim 启动索引发生了变化。'
    }
    $wimMountAttempted = $true
    Invoke-NativeTool -Executable $dism -Arguments @(
        '/Mount-Image', "/ImageFile:$($bootWim.FullName)", "/Index:$bootIndex", "/MountDir:$mountDirectory", '/ReadOnly', '/CheckIntegrity'
    )
    # File.Copy preserves hidden and system attributes on the hive and its logs.
    $verificationHive = Join-Path $workDirectory 'SYSTEM-verify'
    foreach ($suffix in @('', '.LOG1', '.LOG2')) {
        $sourceHiveFile = $systemHive + $suffix
        if ($suffix -and -not [IO.File]::Exists($sourceHiveFile)) { continue }
        $verificationFile = [IO.FileInfo]::new($verificationHive + $suffix)
        [IO.File]::Copy($sourceHiveFile, $verificationFile.FullName)
        $verificationFile.IsReadOnly = $false
    }
    Invoke-NativeTool -Executable $reg -Arguments @('load', $hiveKey, $verificationHive)
    $loadedHive = $true
    foreach ($name in $bypassNames) {
        $query = Invoke-NativeTool -Executable $reg -Arguments @('query', $labConfig, '/v', $name) -PassThru
        $pattern = '^\s*{0}\s+REG_DWORD\s+0x0*1\s*$' -f [regex]::Escape($name)
        if (-not ($query -match $pattern)) { throw "提交后的 boot.wim 未通过注册表核验。$name" }
    }
    Invoke-NativeTool -Executable $reg -Arguments @('unload', $hiveKey)
    $loadedHive = $false
    Invoke-NativeTool -Executable $dism -Arguments @('/Unmount-Image', "/MountDir:$mountDirectory", '/Discard')
    $wimMountAttempted = $false
    $expectedHashes[$bootWimPath] = (Get-FileHash -LiteralPath $bootWim.FullName -Algorithm SHA256).Hash

    Write-Host '[3/4] 生成可启动 ISO'
    $bootOrder = @(
        'bootmgr', 'bootmgr.efi', 'boot\bcd', 'boot\boot.sdi', 'boot\bootfix.bin',
        'efi\microsoft\boot\bcd', 'efi\boot\bootx64.efi', 'sources\boot.wim'
    ) | Where-Object { Test-Path -LiteralPath (Join-Path $mediaDirectory $_) -PathType Leaf }
    [IO.File]::WriteAllLines((Join-Path $workDirectory 'bootorder.txt'), [string[]]$bootOrder, [Text.Encoding]::ASCII)
    $bootArguments = if ($includeBios) {
        @("-bootdata:2#p0,e,bmedia\$biosBootFile#pEF,e,bmedia\$efiBootFile")
    }
    else {
        @("-bmedia\$efiBootFile", '-pEF', '-e')
    }

    # Relative boot paths avoid spaces in Oscdimg's boot options.
    Push-Location -LiteralPath $workDirectory
    try {
        $isoArguments = @('-m', '-h', '-o', '-u2', '-udfver102', '-yobootorder.txt') + $bootArguments + @('media', 'result.iso')
        Invoke-NativeTool -Executable $oscdimg -Arguments $isoArguments
    }
    finally {
        Pop-Location
    }
    Write-Host '[4/4] 验证 ISO 启动目录和关键文件'
    Assert-IsoBootCatalog -ImagePath $stagedIso -RequireBios $includeBios
    $stagedIsoMountAttempted = $true
    $resultImage = Mount-DiskImage -ImagePath $stagedIso -StorageType ISO -PassThru
    $resultRoot = Get-IsoDriveRoot -DiskImage $resultImage
    foreach ($relativePath in $expectedHashes.Keys) {
        $resultFile = Join-Path $resultRoot $relativePath
        if (-not (Test-Path -LiteralPath $resultFile -PathType Leaf)) {
            throw "生成的 ISO 缺少文件。$relativePath"
        }
        if ((Get-FileHash -LiteralPath $resultFile -Algorithm SHA256).Hash -ne $expectedHashes[$relativePath]) {
            throw "生成的 ISO 文件校验失败。$relativePath"
        }
    }
    Dismount-DiskImage -ImagePath $stagedIso | Out-Null
    $stagedIsoMountAttempted = $false

    # File.Move refuses to overwrite another build's output.
    [IO.File]::Move($stagedIso, $outputPath)
    Write-Host "完成。成品 ISO 位于 $outputPath"
}
finally {
    if ($loadedHive) {
        try {
            Invoke-NativeTool -Executable $reg -Arguments @('unload', $hiveKey)
            $loadedHive = $false
        }
        catch { Write-Warning "无法卸载离线注册表配置单元 $hiveKey。$($_.Exception.Message)" }
    }
    if ($wimMountAttempted -and -not $loadedHive) {
        try {
            Invoke-NativeTool -Executable $dism -Arguments @('/Unmount-Image', "/MountDir:$mountDirectory", '/Discard')
            $wimMountAttempted = $false
        }
        catch {
            $discardError = $_.Exception.Message
            try {
                # A failed mount may never have been registered with DISM.
                $remainingMount = Get-WindowsImage -Mounted | Where-Object {
                    $_.Path -and ($_.Path.TrimEnd('\', '/') -eq $mountDirectory.TrimEnd('\', '/'))
                }
                $remainingMountFiles = Get-ChildItem -LiteralPath $mountDirectory -Force | Select-Object -First 1
                if (-not $remainingMount -and -not $remainingMountFiles) { $wimMountAttempted = $false }
            }
            catch { Write-Warning "无法确认 WIM 的挂载状态。$($_.Exception.Message)" }
            if ($wimMountAttempted) { Write-Warning "无法卸载 WIM 挂载目录 $mountDirectory。$discardError" }
        }
    }
    if ($stagedIsoMountAttempted) {
        try {
            if ((Get-DiskImage -ImagePath $stagedIso).Attached) {
                Dismount-DiskImage -ImagePath $stagedIso | Out-Null
            }
            $stagedIsoMountAttempted = $false
        }
        catch { Write-Warning "无法卸载待验证的 ISO。$($_.Exception.Message)" }
    }
    if ($createdWorkDirectory) {
        if ($wimMountAttempted -or $loadedHive -or $stagedIsoMountAttempted) {
            Write-Warning "工作目录已保留，便于处理尚未卸载的映像。$workDirectory"
        }
        else {
            try { Remove-Item -LiteralPath $workDirectory -Recurse -Force }
            catch { Write-Warning "未能清理工作目录 $workDirectory。$($_.Exception.Message)" }
        }
    }
}
