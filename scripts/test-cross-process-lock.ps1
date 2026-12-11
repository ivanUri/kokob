$ErrorActionPreference = "Stop"

$bin = (Resolve-Path ".\zig-out\bin\kokob.exe").Path
$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("kokob-lock-" + [Guid]::NewGuid().ToString("N"))
$store = Join-Path $temp "store"
$stderr = Join-Path $temp "writer.stderr"
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    & $bin init $store
    if ($LASTEXITCODE -ne 0) { throw "initial store creation failed: $LASTEXITCODE" }

    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class KokoBFileLock {
    [StructLayout(LayoutKind.Sequential)]
    public struct OVERLAPPED {
        public UIntPtr Internal;
        public UIntPtr InternalHigh;
        public uint Offset;
        public uint OffsetHigh;
        public IntPtr hEvent;
    }
    [DllImport("kernel32.dll", SetLastError=true)]
    public static extern bool LockFileEx(SafeFileHandle handle, uint flags, uint reserved, uint lengthLow, uint lengthHigh, ref OVERLAPPED overlapped);
    [DllImport("kernel32.dll", SetLastError=true)]
    public static extern bool UnlockFileEx(SafeFileHandle handle, uint reserved, uint lengthLow, uint lengthHigh, ref OVERLAPPED overlapped);
}
"@

    $lockPath = Join-Path $store "state\writer.lock"
    $stream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
    $overlapped = New-Object KokoBFileLock+OVERLAPPED
    $lockLength = [uint32]::MaxValue
    if (-not [KokoBFileLock]::LockFileEx($stream.SafeFileHandle, 2, 0, $lockLength, $lockLength, [ref]$overlapped)) {
        $code = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        throw "LockFileEx failed: $code"
    }

    $quotedStore = '"' + $store + '"'
    $writer = Start-Process -FilePath $bin -ArgumentList "init $quotedStore" -PassThru -NoNewWindow -RedirectStandardError $stderr
    Start-Sleep -Milliseconds 400
    if ($writer.HasExited) {
        throw "second writer did not block (exit=$($writer.ExitCode)); stderr=$((Get-Content $stderr -Raw -ErrorAction SilentlyContinue))"
    }

    if (-not [KokoBFileLock]::UnlockFileEx($stream.SafeFileHandle, 0, $lockLength, $lockLength, [ref]$overlapped)) {
        $code = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        throw "UnlockFileEx failed: $code"
    }
    $stream.Dispose()
    if (-not $writer.WaitForExit(10000)) {
        Stop-Process -Id $writer.Id -Force
        throw "second writer did not finish after lock release"
    }
    if ($writer.ExitCode -ne 0) {
        throw "writer failed after lock release ($($writer.ExitCode)): $((Get-Content $stderr -Raw -ErrorAction SilentlyContinue))"
    }
    Write-Output "PASS Windows cross-process exclusive writer lock"
}
finally {
    if ($stream) { $stream.Dispose() }
    if (Test-Path $temp) { Remove-Item -Recurse -Force $temp }
}
