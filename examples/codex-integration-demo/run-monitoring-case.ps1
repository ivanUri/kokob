[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$fixture = Join-Path $PSScriptRoot "fixture"
$runId = "monitoring-$(Get-Date -Format 'yyyyMMdd-HHmmss-fff')"
$runDir = Join-Path (Join-Path $PSScriptRoot "runs") $runId
$workspace = Join-Path $runDir "workspace"
$store = Join-Path $runDir "store"
$agent = Join-Path $repoRoot "bstate\zig-out\bin\bstate-agent.exe"

New-Item -ItemType Directory -Force -Path $runDir, $workspace | Out-Null
Get-ChildItem -LiteralPath $fixture -Force |
    Where-Object { $_.Name -notin @("node_modules", ".next") } |
    Copy-Item -Destination $workspace -Recurse -Force

Push-Location $workspace
try {
    npm.cmd ci --ignore-scripts *> (Join-Path $runDir "install.log")
    if ($LASTEXITCODE -ne 0) { throw "npm ci failed" }
} finally {
    Pop-Location
}

function Invoke-AgentMutation([string]$name, [string]$javascript) {
    $reportPath = Join-Path $runDir "$name.json"
    & $agent --store $store --workspace $workspace --report $reportPath -- node -e $javascript
    if ($LASTEXITCODE -ne 0) { throw "bstate-agent failed for $name" }
    return Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json
}

$reports = @()
$reports += Invoke-AgentMutation "01-add-comment" "const fs=require('fs');fs.appendFileSync('app/page.js','\n// monitored-change-1\n');"
$hashAfterFirst = (Get-FileHash (Join-Path $workspace "app\page.js") -Algorithm SHA256).Hash
$reports += Invoke-AgentMutation "02-change-heading" "const fs=require('fs');const p='app/page.js';let s=fs.readFileSync(p,'utf8');s=s.replace('Order control center','Order control center (revision 2)');fs.writeFileSync(p,s);"
$reports += Invoke-AgentMutation "03-change-style" "const fs=require('fs');fs.appendFileSync('app/globals.css','\n/* monitored-change-3 */\n');"

$currentTests = & npm.cmd --prefix $workspace test 2>&1
$currentTests | Out-File (Join-Path $runDir "current-test.log") -Encoding utf8
$currentTestExit = $LASTEXITCODE

$rollbackSnapshot = $reports[0].after
$rollbackDir = Join-Path $runDir "rollback-to-revision-1"
& (Join-Path $repoRoot "bstate\zig-out\bin\bstate.exe") restore $store $rollbackSnapshot $rollbackDir 2>&1 | Out-File (Join-Path $runDir "rollback.log") -Encoding utf8
$rollbackExit = $LASTEXITCODE

$rollbackTests = & npm.cmd --prefix $rollbackDir test 2>&1
$rollbackTests | Out-File (Join-Path $runDir "rollback-test.log") -Encoding utf8
$rollbackTestExit = $LASTEXITCODE
$rollbackHash = (Get-FileHash (Join-Path $rollbackDir "app\page.js") -Algorithm SHA256).Hash
$rollbackPage = Get-Content (Join-Path $rollbackDir "app\page.js") -Raw
$rollbackCss = Get-Content (Join-Path $rollbackDir "app\globals.css") -Raw

$result = [ordered]@{
    run = $runDir
    sessions = @($reports | ForEach-Object {
        [ordered]@{ before = $_.before; after = $_.after; status = $_.status; exit_code = $_.exit_code; diff = $_.diff }
    })
    current_tests_exit = $currentTestExit
    rollback_snapshot = $rollbackSnapshot
    rollback_exit = $rollbackExit
    rollback_tests_exit = $rollbackTestExit
    rollback_matches_revision_1 = ($rollbackHash -eq $hashAfterFirst)
    rollback_contains_change_1 = $rollbackPage.Contains("monitored-change-1")
    rollback_excludes_change_2 = -not $rollbackPage.Contains("revision 2")
    rollback_excludes_change_3 = -not $rollbackCss.Contains("monitored-change-3")
}
$resultJson = $result | ConvertTo-Json -Depth 12
[System.IO.File]::WriteAllText((Join-Path $runDir "monitoring-result.json"), $resultJson)
Write-Host $resultJson

if ($currentTestExit -ne 0 -or $rollbackExit -ne 0 -or $rollbackTestExit -ne 0 -or
    -not $result.rollback_matches_revision_1 -or -not $result.rollback_contains_change_1 -or
    -not $result.rollback_excludes_change_2 -or -not $result.rollback_excludes_change_3) {
    exit 1
}

Write-Host "Monitoring and rollback case completed: $runDir"
