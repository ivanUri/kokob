[CmdletBinding()]
param(
    [int]$Files = 120,
    [int]$BytesPerFile = 16384
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$ProjectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = (Resolve-Path (Join-Path $ProjectRoot '..\..')).Path
$RunRoot = Join-Path $ProjectRoot 'run'
$Workspace = Join-Path $RunRoot 'workspace'
$Store = Join-Path $RunRoot 'store'
$Stage = Join-Path $RunRoot 'stage'
$Restored = Join-Path $RunRoot 'restored-final'
$ReportPath = Join-Path $RunRoot 'results.json'
$BState = Join-Path $RepoRoot 'bstate\zig-out\bin\bstate.exe'

function Get-FullPath([string]$Path) {
    return [IO.Path]::GetFullPath($Path)
}

function Invoke-BState([string[]]$Arguments) {
    $output = & $BState @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "bstate failed with exit code ${LASTEXITCODE}: $($output -join [Environment]::NewLine)"
    }
    return @($output)
}

function Get-Inventory {
    $files = @(Get-ChildItem -LiteralPath $Workspace -File -Recurse)
    $bytes = [long](($files | Measure-Object -Property Length -Sum).Sum)
    return [pscustomobject]@{
        files = $files.Count
        logical_bytes = $bytes
    }
}

function Get-StoreStats {
    $files = @(Get-ChildItem -LiteralPath $Store -File -Recurse -ErrorAction SilentlyContinue)
    $bytes = [long](($files | Measure-Object -Property Length -Sum).Sum)
    return [pscustomobject]@{
        physical_bytes = $bytes
        physical_files = $files.Count
    }
}

function Write-DeterministicFile([string]$Path, [int]$Seed, [int]$Size = $BytesPerFile) {
    $data = New-Object byte[] $Size
    for ($i = 0; $i -lt $data.Length; $i++) {
        $data[$i] = [byte](($Seed + ($i * 31) + (($i % 17) * 7)) % 256)
    }
    $parent = Split-Path -Parent $Path
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    [IO.File]::WriteAllBytes($Path, $data)
}

function Get-RelativeFileHashes([string]$Root) {
    $result = @{}
    $rootFull = (Resolve-Path -LiteralPath $Root).Path.TrimEnd([IO.Path]::DirectorySeparatorChar)
    foreach ($file in @(Get-ChildItem -LiteralPath $Root -File -Recurse)) {
        $relative = $file.FullName.Substring($rootFull.Length + 1).Replace([IO.Path]::DirectorySeparatorChar, '/')
        $result[$relative] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    return $result
}

function Compare-TreeHashes([string]$ExpectedRoot, [string]$ActualRoot) {
    $expected = Get-RelativeFileHashes $ExpectedRoot
    $actual = Get-RelativeFileHashes $ActualRoot
    if ($expected.Count -ne $actual.Count) { return $false }
    foreach ($key in $expected.Keys) {
        if (!$actual.ContainsKey($key) -or $actual[$key] -ne $expected[$key]) { return $false }
    }
    return $true
}

function Add-Round([int]$Round) {
    $all = @(Get-ChildItem -LiteralPath $Workspace -File -Recurse | Sort-Object FullName)
    $modifyCount = [Math]::Max(1, [Math]::Floor($all.Count * 0.20))
    for ($i = 0; $i -lt $modifyCount; $i++) {
        Write-DeterministicFile $all[$i].FullName ($Round * 1000 + $i + 1)
    }

    $addedDir = Join-Path $Workspace ("generated\round-{0}" -f $Round)
    for ($i = 0; $i -lt 10; $i++) {
        Write-DeterministicFile (Join-Path $addedDir ("new-{0:D2}.bin" -f $i)) ($Round * 2000 + $i + 1)
    }

    $removable = @(Get-ChildItem -LiteralPath $Workspace -File -Recurse |
        Where-Object { $_.FullName -notlike "$addedDir*" } |
        Sort-Object FullName -Descending)
    $deleteCount = [Math]::Min(5, $removable.Count)
    for ($i = 0; $i -lt $deleteCount; $i++) {
        Remove-Item -LiteralPath $removable[$i].FullName -Force
    }
}

if ($Files -lt 20 -or $BytesPerFile -lt 1024) {
    throw 'Use at least 20 files and 1024 bytes per file for a meaningful demo.'
}

if (!(Test-Path -LiteralPath $BState)) {
    Push-Location (Join-Path $RepoRoot 'bstate')
    try { & zig build -Doptimize=ReleaseFast } finally { Pop-Location }
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $BState)) {
        throw 'Could not build bstate CLI.'
    }
}

if (Test-Path -LiteralPath $RunRoot) {
    Remove-Item -LiteralPath $RunRoot -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $Workspace, $Stage | Out-Null

for ($i = 0; $i -lt $Files; $i++) {
    $group = $i % 8
    $path = Join-Path $Workspace ("dataset\group-{0}\document-{1:D3}.bin" -f $group, $i)
    Write-DeterministicFile $path ($i + 1)
}

$rounds = [Collections.Generic.List[object]]::new()
$snapshotNames = @('baseline', 'round-1', 'round-2', 'round-3')
for ($round = 0; $round -lt $snapshotNames.Count; $round++) {
    if ($round -gt 0) { Add-Round $round }
    $name = $snapshotNames[$round]
    $inventory = Get-Inventory
    $before = Get-Date
    $checkpointOutput = Invoke-BState @('checkpoint', (Get-FullPath $Store), $name, (Get-FullPath $Workspace), (Get-FullPath (Join-Path $Stage $name)), '--trusted-quiescent')
    $elapsed = ((Get-Date) - $before).TotalSeconds
    $stats = Get-StoreStats
    $rounds.Add([pscustomobject]@{
        name = $name
        snapshot_id = (($checkpointOutput | Select-Object -Last 1).ToString().Trim())
        files = $inventory.files
        logical_bytes = $inventory.logical_bytes
        checkpoint_seconds = [Math]::Round($elapsed, 6)
        physical_bytes = $stats.physical_bytes
        physical_files = $stats.physical_files
    })
}

$listOutput = (Invoke-BState @('list', (Get-FullPath $Store))) -join [Environment]::NewLine
$diffs = @{}
for ($i = 0; $i -lt ($snapshotNames.Count - 1); $i++) {
    $key = "$($snapshotNames[$i])..$($snapshotNames[$i + 1])"
    $diffs[$key] = (Invoke-BState @('diff', (Get-FullPath $Store), $snapshotNames[$i], $snapshotNames[$i + 1])) -join [Environment]::NewLine
}

Invoke-BState @('restore', (Get-FullPath $Store), 'round-3', (Get-FullPath $Restored)) | Out-Null
$restoreMatches = Compare-TreeHashes $Workspace $Restored

$report = [ordered]@{
    schema = 'kokob.bstate-effectiveness-demo.v1'
    generated_at = (Get-Date).ToUniversalTime().ToString('o')
    workload = [ordered]@{
        initial_files = $Files
        bytes_per_file = $BytesPerFile
        rounds = $snapshotNames
        mutation_policy = 'Each round modifies about 20% of files, adds 10 files and deletes up to 5 files.'
    }
    rounds = @($rounds)
    snapshot_list = $listOutput
    diffs = $diffs
    restore_matches_source = $restoreMatches
    store_path = (Get-FullPath $Store)
}
$report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $ReportPath -Encoding utf8
$report | ConvertTo-Json -Depth 10
if (!$restoreMatches) { throw 'Restored tree does not match the final source tree.' }
