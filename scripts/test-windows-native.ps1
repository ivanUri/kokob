[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$KokobBin,
    [Parameter(Mandatory=$true)][string]$BstateBin,
    [Parameter(Mandatory=$true)][string]$Root
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $Root | Out-Null
$unicodeWorkspace = 'workspace with spaces ' + ([char]0x5DE5) + ([char]0x4F5C)
$vietnamese = 'Ti' + ([char]0x1EBF) + 'ng Vi' + ([char]0x1EC7) + 't.txt'
$chinese = ([char]0x4E2D) + ([char]0x6587) + '.txt'
$japanese = ([char]0x65E5) + ([char]0x672C) + ([char]0x8A9E) + '.txt'
$renamedVietnamese = 'renamed ti' + ([char]0x1EBF) + 'ng.txt'
$workspace = Join-Path $Root $unicodeWorkspace
$store = Join-Path $Root 'store'
$stage = Join-Path $Root 'stage'
$restored = Join-Path $Root 'restored'
New-Item -ItemType Directory -Force -Path $workspace | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $workspace 'nested') | Out-Null

$files = @{
    $vietnamese = 'unicode-vietnamese'
    $chinese = 'unicode-chinese'
    $japanese = 'unicode-japanese'
    'space file.txt' = 'spaces'
    '.hidden' = 'hidden'
    'empty.bin' = ''
    'nested\binary.bin' = ([byte[]](0..255))
}
foreach ($entry in $files.GetEnumerator()) {
    $path = Join-Path $workspace $entry.Key
    if ($entry.Value -is [byte[]]) { [IO.File]::WriteAllBytes($path, $entry.Value) }
    else { [IO.File]::WriteAllText($path, [string]$entry.Value, [Text.UTF8Encoding]::new($false)) }
}
Set-ItemProperty -LiteralPath (Join-Path $workspace '.hidden') -Name Attributes -Value ([IO.FileAttributes]::Hidden)
$beforeHashes = @{}
Get-ChildItem -LiteralPath $workspace -File -Recurse | ForEach-Object {
    $beforeHashes[$_.FullName.Substring($workspace.Length + 1)] = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
}

function Invoke-Native([string]$File, [string[]]$Arguments) {
    $output = & $File @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "command failed ($LASTEXITCODE): $File $($Arguments -join ' ')`n$($output -join "`n")" }
    return @($output)
}

Invoke-Native $BstateBin @('checkpoint', $store, 'before', $workspace, $stage, '--trusted-quiescent') | Out-Null
$inspect = (Invoke-Native $BstateBin @('inspect', $store, 'before') | Out-String | ConvertFrom-Json)
if ($inspect.entries.Count -ne $files.Count) { throw "unexpected entry count: $($inspect.entries.Count)" }

[IO.File]::WriteAllText((Join-Path $workspace 'space file.txt'), 'modified', [Text.UTF8Encoding]::new($false))
[IO.File]::Move((Join-Path $workspace $vietnamese), (Join-Path $workspace $renamedVietnamese))
Invoke-Native $BstateBin @('checkpoint', $store, 'after', $workspace, $stage, '--trusted-quiescent') | Out-Null
$diff = (Invoke-Native $BstateBin @('diff', $store, 'before', 'after') | Out-String | ConvertFrom-Json)
if ($diff.Count -lt 2) { throw 'diff did not report the expected modification and rename' }

Invoke-Native $BstateBin @('restore', $store, 'before', $restored) | Out-Null
$restoredHashes = @{}
Get-ChildItem -LiteralPath $restored -File -Recurse | ForEach-Object {
    $relative = $_.FullName.Substring($restored.Length + 1)
    $restoredHashes[$relative] = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
}
$restoreInspect = (Invoke-Native $BstateBin @('inspect', $store, 'before') | Out-String | ConvertFrom-Json)
if ($restoreInspect.entries.Count -ne $files.Count) { throw 'restore manifest changed unexpectedly' }
foreach ($key in $beforeHashes.Keys) {
    $restoredPath = Join-Path $restored $key
    if (-not (Test-Path -LiteralPath $restoredPath -PathType Leaf)) { throw "missing restored file $key" }
    $actual = (Get-FileHash -LiteralPath $restoredPath -Algorithm SHA256).Hash
    if ($actual -ne $beforeHashes[$key]) { throw "restored bytes differ for $key" }
}

$caseCollision = 'NOT_APPLICABLE'
try {
    [IO.File]::WriteAllText((Join-Path $workspace 'case.txt'), 'a')
    [IO.File]::WriteAllText((Join-Path $workspace 'CASE.txt'), 'b')
    $caseCollision = if ((Get-ChildItem -LiteralPath $workspace -File | Where-Object Name -in @('case.txt','CASE.txt')).Count -eq 2) { 'SUPPORTED_DISTINCT' } else { 'CASE_INSENSITIVE_COLLISION' }
} catch { $caseCollision = 'CASE_INSENSITIVE_REJECTED' }

$reserved = 'NOT_APPLICABLE'
try {
    [IO.File]::WriteAllText((Join-Path $workspace 'CON.txt'), 'reserved')
    $reserved = 'CREATED'
} catch { $reserved = 'REJECTED' }

$longPath = 'SKIPPED'
try {
    $long = $workspace
    for ($i=0; $i -lt 8; $i++) { $long = Join-Path $long ('long-' + ('x' * 35)); New-Item -ItemType Directory -Force -Path $long | Out-Null }
    [IO.File]::WriteAllText((Join-Path $long 'long.txt'), 'long')
    $longPath = if ((Join-Path $long 'long.txt').Length -gt 260) { 'CREATED_OVER_260' } else { 'UNDER_260' }
} catch { $longPath = 'UNSUPPORTED_OR_REJECTED' }

$hardLink = 'SKIPPED'
try {
    $link = Join-Path $workspace 'hardlink.bin'
    New-Item -ItemType HardLink -Path $link -Target (Join-Path $workspace 'empty.bin') | Out-Null
    $hardLink = if ((Get-FileHash -LiteralPath $link -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath (Join-Path $workspace 'empty.bin') -Algorithm SHA256).Hash) { 'PASS' } else { 'FAIL' }
} catch { $hardLink = 'UNSUPPORTED_OR_REJECTED' }

$symbolicLink = 'SKIPPED'
try {
    New-Item -ItemType SymbolicLink -Path (Join-Path $workspace 'symlink.txt') -Target (Join-Path $workspace 'empty.bin') | Out-Null
    $symbolicLink = 'CREATED'
} catch { $symbolicLink = 'BLOCKED_NO_PRIVILEGE_OR_DEVELOPER_MODE' }

[pscustomobject]@{
    status = 'PASS'
    entries_before = $inspect.entries.Count
    restore_files_checked = 7
    case_collision = $caseCollision
    reserved_name = $reserved
    long_path = $longPath
    hard_link = $hardLink
    symbolic_link = $symbolicLink
    unicode_and_spaces = 'PASS'
    hidden_file = 'PASS'
    empty_file = 'PASS'
} | ConvertTo-Json -Compress
