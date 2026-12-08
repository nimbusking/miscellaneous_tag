#requires -Version 5.1
[CmdletBinding()]
param([string]$Drive, [switch]$Preview)

$ErrorActionPreference = 'Stop'
if (-not $Drive) { $Drive = Read-Host '请输入目标盘符（例如 D）' }
if ($Drive.Trim() -notmatch '^([A-Za-z])(?::[\\/]?)?$') { throw '请输入单个盘符，例如 D 或 D:。' }
$root = $Matches[1].ToUpperInvariant() + ':\'
if (-not [IO.Directory]::Exists($root)) { throw "目标驱动器不可用：$root" }
$base = Join-Path $root 'profiles'

if (-not ('ProfileMove.KnownFolder' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace ProfileMove {
    [ComImport, Guid("8BE2D872-86AA-4D47-B776-32CCA40C7018"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IKnownFolderManager {
        // 保留原生 COM 接口的方法顺序；脚本只调用 Redirect。
        void FolderIdFromCsidl(int csidl, out Guid id);
        void FolderIdToCsidl(ref Guid id, out int csidl);
        void GetFolderIds(out IntPtr ids, out uint count);
        void GetFolder(ref Guid id, out IntPtr folder);
        void GetFolderByName([MarshalAs(UnmanagedType.LPWStr)] string name, out IntPtr folder);
        void RegisterFolder(ref Guid id, IntPtr definition);
        void UnregisterFolder(ref Guid id);
        void FindFolderFromPath([MarshalAs(UnmanagedType.LPWStr)] string path, uint mode, out IntPtr folder);
        void FindFolderFromIDList(IntPtr pidl, out IntPtr folder);
        [PreserveSig] int Redirect(ref Guid id, IntPtr owner, uint flags,
            [MarshalAs(UnmanagedType.LPWStr)] string path, uint count, IntPtr exclusions, out IntPtr error);
    }

    public static class KnownFolder {
        [DllImport("shell32.dll", ExactSpelling = true)]
        static extern int SHGetKnownFolderPath(ref Guid id, uint flags, IntPtr token, out IntPtr path);

        public static string PathOf(Guid id) {
            IntPtr path;
            int result = SHGetKnownFolderPath(ref id, 0x4000, IntPtr.Zero, out path); // DONT_VERIFY
            try {
                Marshal.ThrowExceptionForHR(result);
                return Marshal.PtrToStringUni(path);
            } finally { Marshal.FreeCoTaskMem(path); }
        }

        public static void Move(Guid id, string target) {
            Guid clsid = new Guid("4DF0C730-DF9D-4AE3-9153-AA6B82E9795A");
            var manager = (IKnownFolderManager)Activator.CreateInstance(Type.GetTypeFromCLSID(clsid));
            IntPtr error = IntPtr.Zero;
            try {
                const uint WithUI = 0x20, CopyContents = 0x200, DeleteCopiedSource = 0x400;
                int result = manager.Redirect(ref id, IntPtr.Zero, WithUI | CopyContents | DeleteCopiedSource,
                    target, 0, IntPtr.Zero, out error);
                if (result != 0)
                    throw new COMException(String.Format("Windows 返回 0x{0:X8}。{1}", result,
                        Marshal.PtrToStringUni(error)), result);
            } finally {
                Marshal.FreeCoTaskMem(error);
                Marshal.ReleaseComObject(manager);
            }
        }
    }
}
'@
}

$folders = [ordered]@{
    Desktop   = 'B4BFCC3A-DB2C-424C-B029-7FE99A87C641'
    Downloads = '374DE290-123F-4565-9164-39C4925E467B'
    Documents = 'FDD39AD0-238F-46AF-ADB4-6C85480369C7'
    Pictures  = '33E28130-4E1E-4676-835A-98395C3BC3BB'
    Music     = '4BD8D571-6D19-48D3-BE97-422220080E43'
    Videos    = '18989B1D-99B5-455B-841C-AB7C74E4DDFC'
}
$plan = foreach ($entry in $folders.GetEnumerator()) {
    $source = [IO.Path]::GetFullPath([ProfileMove.KnownFolder]::PathOf($entry.Value))
    [pscustomobject]@{
        Name = $entry.Key
        Id = [guid]$entry.Value
        Source = $source.TrimEnd('\')
        Target = Join-Path $base $entry.Key
    }
}

function Test-Overlap([string]$a, [string]$b) {
    $comparison = [StringComparison]::OrdinalIgnoreCase
    return $a -eq $b -or $a.StartsWith($b + '\', $comparison) -or $b.StartsWith($a + '\', $comparison)
}
foreach ($item in $plan) {
    Write-Host ("{0,-10} {1}  →  {2}" -f $item.Name, $item.Source, $item.Target)
    if ($item.Source -eq $item.Target) { continue }
    if (Test-Overlap $item.Source $env:USERPROFILE.TrimEnd('\')) {
        if (-not $item.Source.StartsWith($env:USERPROFILE.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
            throw "当前位置包含整个用户目录，已停止：$($item.Source)"
        }
    }
    if ($item.Source -eq [IO.Path]::GetPathRoot($item.Source + '\').TrimEnd('\')) {
        throw "当前位置是驱动器根目录，已停止：$($item.Source)"
    }
    foreach ($other in $plan) {
        if ((Test-Overlap $item.Target $other.Source) -or
            ($item.Id -ne $other.Id -and (Test-Overlap $item.Source $other.Source))) {
            throw "文件夹位置重叠，无法安全地单独移动：$($item.Name) / $($other.Name)"
        }
    }
    foreach ($path in @($base, $item.Target)) {
        if (Test-Path -LiteralPath $path) {
            $existing = Get-Item -Force -LiteralPath $path
            if (-not $existing.PSIsContainer -or ($existing.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "目标路径已被文件或重解析点占用：$path"
            }
        }
    }
}
if ($Preview) { return }

foreach ($item in $plan) {
    if ($item.Source -eq $item.Target) {
        Write-Host "已在目标位置：$($item.Target)"
        continue
    }
    Write-Host "正在移动 $($item.Name)…"
    try {
        [void][IO.Directory]::CreateDirectory($item.Target)
        [ProfileMove.KnownFolder]::Move($item.Id, $item.Target)
        if ([ProfileMove.KnownFolder]::PathOf($item.Id).TrimEnd('\') -ne $item.Target) {
            throw 'Windows 回读的位置与目标不一致。'
        }
        Write-Host "已完成：$($item.Target)"
    } catch {
        throw "迁移在 $($item.Name) 处停止。请核对 $($item.Source) 和 $($item.Target) 中的文件。$($_.Exception.GetBaseException().Message)"
    }
}
