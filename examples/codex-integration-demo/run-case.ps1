[CmdletBinding()]
param(
    [string]$CodexBin = "codex"
)

$ErrorActionPreference = "Stop"
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$fixture = Join-Path $PSScriptRoot "fixture"
$runRoot = Join-Path $PSScriptRoot "runs"
$runId = Get-Date -Format "yyyyMMdd-HHmmss-fff"
$runDir = Join-Path $runRoot $runId
$workspace = Join-Path $runDir "workspace"
$store = Join-Path $runDir "store"
$stage = Join-Path $runDir "stage"
$codexMessage = Join-Path $runDir "codex-last-message.txt"
$sessionLog = Join-Path $runDir "session-output.log"
$installLog = Join-Path $runDir "install.log"
$buildLog = Join-Path $runDir "build.log"
$bstateDir = Join-Path $repoRoot "bstate"
$bstateCodex = Join-Path $bstateDir "zig-out\bin\bstate-codex.exe"

New-Item -ItemType Directory -Force -Path $runDir, $workspace, $store, $stage | Out-Null
Get-ChildItem -LiteralPath $fixture -Force |
    Where-Object { $_.Name -notin @("node_modules", ".next") } |
    Copy-Item -Destination $workspace -Recurse -Force

Push-Location $workspace
try {
    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & npm.cmd ci --ignore-scripts *> $installLog
        $installExit = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
} finally {
    Pop-Location
}
if ($installExit -ne 0) { throw "npm ci failed; see $installLog" }

$zig = Get-Command zig -ErrorAction SilentlyContinue
if ($zig) {
    Push-Location $bstateDir
    try {
        zig build -Doptimize=ReleaseFast | Out-Host
    } finally {
        Pop-Location
    }
} elseif (-not (Test-Path -LiteralPath $bstateCodex)) {
    throw "zig is not in PATH and no prebuilt bstate-codex exists: $bstateCodex"
} else {
    Write-Warning "zig is not in PATH; using the existing ReleaseFast bstate-codex binary."
}

if (-not (Test-Path -LiteralPath $bstateCodex)) {
    throw "bstate-codex was not built: $bstateCodex"
}

$baseline = & npm.cmd --prefix $workspace test 2>&1
$baselineExit = $LASTEXITCODE
$baseline | Out-File -LiteralPath (Join-Path $runDir "baseline-test.log") -Encoding utf8

$prompt = @'
You are working in a small Next.js order operations dashboard. Inspect the app and make this production-quality UI change:

1. Add a clear search box for orders on the recent-orders card. It must filter by order ID or customer name as the user types.
2. Keep the existing status filter working and combine both filters (an order must match both active filters).
3. Add an accessible label and a helpful empty state when no orders match.
4. Preserve the existing visual style and responsive layout.
5. Run npm test and npm run build before finishing. Do not modify package-lock.json or add dependencies.

Explain what changed in your final response.
'@

$sessionArgs = @(
    "--store", $store,
    "--workspace", $workspace,
    "--codex-bin", $CodexBin,
    "--",
    "codex", "exec",
    "--skip-git-repo-check",
    "--sandbox", "workspace-write",
    "--ephemeral",
    "--json",
    "-o", $codexMessage,
    $prompt
)

Write-Host "Running Codex through BState in $workspace"
$previousErrorAction = $ErrorActionPreference
$ErrorActionPreference = "Continue"
try {
    & $bstateCodex @sessionArgs *> $sessionLog
    $sessionExit = $LASTEXITCODE
} finally {
    $ErrorActionPreference = $previousErrorAction
}
Get-Content -LiteralPath $sessionLog -Tail 12 | Out-Host

$after = & npm.cmd --prefix $workspace test 2>&1
$afterExit = $LASTEXITCODE
$after | Out-File -LiteralPath (Join-Path $runDir "after-test.log") -Encoding utf8

Push-Location $workspace
try {
    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $env:NEXT_TELEMETRY_DISABLED = "1"
        & npm.cmd run build *> $buildLog
        $buildExit = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
} finally {
    Pop-Location
}

$sessionJson = $null
$reportLine = Get-Content -LiteralPath $sessionLog |
    Where-Object { $_ -match '^\{"before":"' } |
    Select-Object -Last 1
if ($reportLine) {
    $sessionJson = $reportLine | ConvertFrom-Json
}

$journalPath = "$store.bstate-session.json"
$journal = Get-Content -LiteralPath $journalPath -Raw | ConvertFrom-Json
$restoreDir = Join-Path $runDir "restored-before"
$restoreOutput = & (Join-Path $bstateDir "zig-out\bin\bstate.exe") restore $store $journal.before $restoreDir 2>&1
$restoreExit = $LASTEXITCODE
$restoreMatchesBaseline = $false
if ($restoreExit -eq 0) {
    $restoreMatchesBaseline = $true
    $expectedFiles = Get-ChildItem -LiteralPath $fixture -File -Recurse |
        Where-Object { $_.FullName -notmatch "[\\/](node_modules|\.next)([\\/]|$)" }
    foreach ($expected in $expectedFiles) {
        $relative = $expected.FullName.Substring($fixture.Length).TrimStart('\\')
        $actual = Join-Path $restoreDir $relative
        if (-not (Test-Path -LiteralPath $actual)) {
            $restoreMatchesBaseline = $false
            break
        }
        if ((Get-FileHash -LiteralPath $expected.FullName -Algorithm SHA256).Hash -ne
            (Get-FileHash -LiteralPath $actual -Algorithm SHA256).Hash) {
            $restoreMatchesBaseline = $false
            break
        }
    }
}
$fixtureNodeModules = Join-Path $fixture "node_modules"
$restoredNodeModules = Join-Path $restoreDir "node_modules"
$baselineNodeModuleFiles = @(Get-ChildItem -LiteralPath $fixtureNodeModules -File -Recurse -ErrorAction SilentlyContinue).Count
$restoredNodeModuleFiles = @(Get-ChildItem -LiteralPath $restoredNodeModules -File -Recurse -ErrorAction SilentlyContinue).Count

$result = [ordered]@{
    run = $runDir
    codex_command_exit = $sessionExit
    baseline_tests_exit = $baselineExit
    after_tests_exit = $afterExit
    build_exit = $buildExit
    bstate_session = $sessionJson
    restore_exit = $restoreExit
    restore_matches_baseline = $restoreMatchesBaseline
    baseline_node_module_files = $baselineNodeModuleFiles
    restored_node_module_files = $restoredNodeModuleFiles
    codex_last_message = if (Test-Path -LiteralPath $codexMessage) { Get-Content -Raw $codexMessage } else { $null }
}
$resultJson = $result | ConvertTo-Json -Depth 12
[System.IO.File]::WriteAllText((Join-Path $runDir "result.json"), $resultJson)
Write-Host $resultJson

if ($sessionExit -ne 0 -or $afterExit -ne 0 -or $buildExit -ne 0 -or $restoreExit -ne 0 -or -not $restoreMatchesBaseline) {
    exit 1
}

Write-Host "Integration case completed successfully. Run artifacts: $runDir"
