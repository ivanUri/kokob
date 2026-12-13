param(
    [string]$Executable = '',
    [string]$FixtureRoot = ''
)

$ErrorActionPreference = 'Continue'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if ([string]::IsNullOrWhiteSpace($Executable)) {
    $Executable = Join-Path $repoRoot 'zig-out\bin\kokob.exe'
}
if ([string]::IsNullOrWhiteSpace($FixtureRoot)) {
    $FixtureRoot = Join-Path $repoRoot 'test-fixtures\realistic-workload'
}

if (-not (Test-Path -LiteralPath $Executable)) {
    throw "Executable not found: $Executable. Run 'zig build' first."
}
if (-not (Test-Path -LiteralPath $FixtureRoot)) {
    throw "Fixture root not found: $FixtureRoot"
}

function Get-State([string]$release) {
    $directory = Join-Path $FixtureRoot $release
    $state = @{}
    foreach ($file in (Get-ChildItem -LiteralPath $directory -File | Sort-Object Name)) {
        $state[$file.BaseName] = [pscustomobject]@{
            Path = $file.FullName
            Hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $file.FullName).Hash
            Size = $file.Length
        }
    }
    return $state
}

function Invoke-Koko([string[]]$KokoArgs) {
    $output = @(& $Executable @KokoArgs 2>&1)
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "KokoB failed ($exitCode): $($KokoArgs -join ' ')`n$($output -join "`n")"
    }
}

function Put-State($state, [string]$label, [string]$store) {
    $done = 0
    foreach ($entry in $state.GetEnumerator()) {
        Invoke-Koko @('put', $entry.Key, $entry.Value.Path, $store)
        $done++
        if (($done % 100) -eq 0) {
            Write-Output "$label puts=$done/$($state.Count)"
        }
    }
}

function Validate-State($state, [string]$label, [string]$store, [string]$outputPath) {
    $done = 0
    foreach ($entry in $state.GetEnumerator()) {
        Invoke-Koko @('get', $entry.Key, $outputPath, $store)
        $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $outputPath).Hash
        if ($actual -ne $entry.Value.Hash) {
            throw "$label hash mismatch: $($entry.Key)"
        }
        $done++
        if (($done % 100) -eq 0) {
            Write-Output "$label reads=$done/$($state.Count)"
        }
    }
}

$state1 = Get-State 'release1'
$state2 = Get-State 'release2'
$state3 = Get-State 'release3'
$testRoot = Join-Path $env:TEMP ('kokob-fixture-' + [guid]::NewGuid().ToString('N'))
$store = Join-Path $testRoot 'store'
$outputPath = Join-Path $testRoot 'output.bin'
New-Item -ItemType Directory -Path $testRoot | Out-Null

$clock = [Diagnostics.Stopwatch]::StartNew()
Invoke-Koko @('init', $store)
Put-State $state1 'release1' $store
Invoke-Koko @('snapshot', 'baseline', $store)
$t1 = $clock.Elapsed.TotalSeconds

Put-State $state2 'release2' $store
Invoke-Koko @('snapshot', 'release-2', $store)
$t2 = $clock.Elapsed.TotalSeconds

Put-State $state3 'release3' $store
Invoke-Koko @('snapshot', 'release-3', $store)
$t3 = $clock.Elapsed.TotalSeconds

$verifyOutput = @(& $Executable verify $store 2>&1)
if ($LASTEXITCODE -ne 0) {
    throw "verify failed: $($verifyOutput -join "`n")"
}
$verifyLine = ($verifyOutput | ForEach-Object { $_.ToString() } | Where-Object { $_ -match '^verified references=' } | Select-Object -First 1)

Invoke-Koko @('restore', 'baseline', $store)
Validate-State $state1 'baseline' $store $outputPath
$r1 = $clock.Elapsed.TotalSeconds

Invoke-Koko @('restore', 'release-2', $store)
Validate-State $state2 'release2' $store $outputPath
$r2 = $clock.Elapsed.TotalSeconds

Invoke-Koko @('restore', 'release-3', $store)
Validate-State $state3 'release3' $store $outputPath
$clock.Stop()

$storeFiles = Get-ChildItem -LiteralPath $store -Recurse -File
$storeBytes = ($storeFiles | Measure-Object Length -Sum).Sum
$logical1 = ($state1.Values | Measure-Object -Property Size -Sum).Sum
$logical2 = ($state2.Values | Measure-Object -Property Size -Sum).Sum
$logical3 = ($state3.Values | Measure-Object -Property Size -Sum).Sum

Write-Output "BASE_OBJECTS=$($state1.Count)"
Write-Output "RELEASE2_OBJECTS=$($state2.Count)"
Write-Output "RELEASE3_OBJECTS=$($state3.Count)"
Write-Output "LOGICAL_ALL_SNAPSHOTS_BYTES=$($logical1 + $logical2 + $logical3)"
Write-Output "STORE_FILES=$($storeFiles.Count)"
Write-Output "STORE_BYTES=$storeBytes"
Write-Output "STORE_MIB=$([math]::Round($storeBytes / 1MB, 2))"
Write-Output "VERIFY=$verifyLine"
Write-Output "INGEST_RELEASE1_SECONDS=$([math]::Round($t1, 2))"
Write-Output "INGEST_RELEASE2_SECONDS=$([math]::Round($t2 - $t1, 2))"
Write-Output "INGEST_RELEASE3_SECONDS=$([math]::Round($t3 - $t2, 2))"
Write-Output "RESTORE_READ_BASELINE_SECONDS=$([math]::Round($r1 - $t3, 2))"
Write-Output "RESTORE_READ_RELEASE2_SECONDS=$([math]::Round($r2 - $r1, 2))"
Write-Output "RESTORE_READ_RELEASE3_SECONDS=$([math]::Round($clock.Elapsed.TotalSeconds - $r2, 2))"
Write-Output "TOTAL_SECONDS=$([math]::Round($clock.Elapsed.TotalSeconds, 2))"
Write-Output 'REALISTIC_FIXTURE_TEST=PASS'
Write-Output "STORE=$store"
