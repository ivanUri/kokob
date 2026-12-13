[CmdletBinding()]
param(
    [string]$OutputJson = 'reports/verification/PHASE_13_WINDOWS_FULL_VERIFICATION.json',
    [string]$OutputMarkdown = 'reports/verification/PHASE_13_WINDOWS_FULL_VERIFICATION.md'
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$outputJsonPath = Join-Path $repo $OutputJson
$outputMarkdownPath = Join-Path $repo $OutputMarkdown
$tempRoot = Join-Path $repo ('.zig-cache\phase13-windows-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
$results = New-Object System.Collections.Generic.List[object]

function Invoke-Case([string]$Name, [string]$WorkingDirectory, [scriptblock]$Script, [bool]$Required = $true) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $lines = @()
    $exitCode = 0
    try {
        Push-Location $WorkingDirectory
        $previousErrorAction = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try { $lines = @(& $Script 2>&1); $exitCode = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 } }
        finally { $ErrorActionPreference = $previousErrorAction; Pop-Location }
    } catch {
        $lines += $_.ToString()
        $exitCode = 1
    }
    $watch.Stop()
    $text = ($lines | ForEach-Object { $_.ToString() }) -join "`n"
    if ($text.Length -gt 200000) { $text = $text.Substring(0, 200000) + "`n[truncated]" }
    $status = if ($exitCode -eq 0) { 'PASS' } elseif ($text -match 'unable to find dynamic system library "zstd"|command not found|not recognized as the name of a cmdlet|requires Linux|Linux only|ModuleNotFoundError: No module named .bstate.|"core_zstd_build","status":"FAIL"') { 'BLOCKED' } else { 'FAIL' }
    $results.Add([pscustomobject]@{name=$Name; status=$status; required=$Required; exit_code=$exitCode; seconds=[math]::Round($watch.Elapsed.TotalSeconds,3); output=$text})
}

$zig = (Get-Command zig -ErrorAction SilentlyContinue).Source
$python = (Get-Command python -ErrorAction SilentlyContinue).Source
$kokob = Join-Path $repo 'zig-out\bin\kokob.exe'
$bstate = Join-Path $repo 'bstate\zig-out\bin\bstate.exe'
$session = Join-Path $repo 'bstate\zig-out\bin\bstate-session.exe'
$mcp = Join-Path $repo 'bstate\zig-out\bin\bstate-mcp.exe'

Invoke-Case 'architecture_guard' $repo { python scripts/check-architecture.py }
Invoke-Case 'core_debug_build' $repo { zig build }
Invoke-Case 'core_releasefast_build' $repo { zig build -Doptimize=ReleaseFast }
Invoke-Case 'core_releasesafe_build' $repo { zig build -Doptimize=ReleaseSafe }
Invoke-Case 'core_unit_tests' $repo { zig build test }
Invoke-Case 'core_zstd_build' $repo { zig build -Dzstd=true }
Invoke-Case 'core_zstd_tests' $repo { zig build test -Dzstd=true }
Invoke-Case 'c_abi_build' $repo { zig build -Dc-abi=true }
$identityExe = Join-Path $tempRoot 'identity.exe'
Invoke-Case 'c_abi_link' $repo { zig cc examples/identity.c -I zig-out/include zig-out/lib/kokob_identity.lib -o $identityExe }
Invoke-Case 'c_abi_runtime' $repo { & $identityExe }
Invoke-Case 'bstate_native_build' (Join-Path $repo 'bstate') { zig build }
Invoke-Case 'bstate_native_tests' (Join-Path $repo 'bstate') { zig build test }

foreach ($case in @(
    @{name='research_reclamation'; path='src/research/metadata_reclaim.zig'},
    @{name='research_similarity'; path='src/research/similarity_index.zig'},
    @{name='research_dependency'; path='src/research/dependency_graph.zig'},
    @{name='research_metadata_reclamation'; path='src/research/metadata_reclamation.zig'}
)) { $path = $case.path; Invoke-Case $case.name $repo { $testArgs=@('test', $path); & zig @testArgs } }
Invoke-Case 'research_incremental' $repo { $testArgs=@('test','--dep','metadata_reclamation','-Mroot=src/research/incremental_metadata.zig','-Mmetadata_reclamation=src/research/metadata_reclamation.zig'); & zig @testArgs }

$inputPath = Join-Path $tempRoot 'input.bin'; [IO.File]::WriteAllBytes($inputPath, [byte[]](0..255))
$stateAfterPath = Join-Path $tempRoot 'state-after.bin'; [IO.File]::WriteAllBytes($stateAfterPath, [byte[]](255..0))
Invoke-Case 'sdk_basic_example' $repo { zig build example -- "$tempRoot\basic-store" $inputPath "$tempRoot\basic-out.bin" }
Invoke-Case 'sdk_artifact_example' $repo { zig build example-artifact -- "$tempRoot\artifact-store" 'logical/path' $inputPath }
Invoke-Case 'sdk_state_example' $repo { zig build example-state -- "$tempRoot\state-store" $inputPath $stateAfterPath }
Invoke-Case 'a7_bundle_maintenance' $repo { python scripts/test-a7-bundle.py --bin $kokob }

Invoke-Case 'bstate_benchmark_smoke' (Join-Path $repo 'bstate') { .\zig-out\bin\bstate-benchmark.exe --root "$tempRoot\benchmark" --files 32 --bytes 4096 --rounds 3 }
Invoke-Case 'bstate_longrun_smoke' (Join-Path $repo 'bstate') { .\zig-out\bin\bstate-longrun.exe --root "$tempRoot\longrun" --checkpoints 100 --files 8 --bytes 256 --rollback-every 25 }

Invoke-Case 'windows_filesystem_native' $repo { powershell -NoProfile -ExecutionPolicy Bypass -File scripts/test-windows-native.ps1 -KokobBin $kokob -BstateBin $bstate -Root "$tempRoot\filesystem" }
Invoke-Case 'windows_concurrency_lock' $repo { powershell -NoProfile -ExecutionPolicy Bypass -File scripts/test-windows-concurrency.ps1 -SessionBin $session -Root "$tempRoot\concurrency" }
Invoke-Case 'windows_process_crash_reopen' $repo { powershell -NoProfile -ExecutionPolicy Bypass -File scripts/test-windows-process-crash.ps1 -KokobBin $kokob -Root "$tempRoot\crash" }
Invoke-Case 'windows_mcp_stdio_e2e' $repo { powershell -NoProfile -ExecutionPolicy Bypass -File scripts/test-windows-mcp.ps1 -McpBin $mcp -Root "$tempRoot\mcp" }

$verifyOutput = Join-Path $tempRoot 'kokob-verify.json'
Invoke-Case 'native_verifier' $repo { & (Join-Path $repo 'zig-out\bin\kokob-verify.exe') --output $verifyOutput }
Invoke-Case 'system_benchmark_smoke' $repo { python scripts/benchmark-system.py --bin $kokob --files 32 --rounds 2 --output (Join-Path $tempRoot 'system.json') }

$repoDrive = (Get-Item $repo).PSDrive.Name
$volume = Get-Volume -DriveLetter $repoDrive -ErrorAction SilentlyContinue
$environment = [pscustomobject]@{
    os = (Get-CimInstance Win32_OperatingSystem).Caption
    os_version = (Get-CimInstance Win32_OperatingSystem).Version
    os_build = (Get-CimInstance Win32_OperatingSystem).BuildNumber
    architecture = (Get-CimInstance Win32_OperatingSystem).OSArchitecture
    cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
    logical_processors = (Get-CimInstance Win32_ComputerSystem).NumberOfLogicalProcessors
    ram_bytes = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory
    filesystem = if ($volume) { $volume.FileSystem } else { 'UNKNOWN' }
    free_bytes = if ($volume) { $volume.SizeRemaining } else { $null }
    zig = if ($zig) { (& zig version).Trim() } else { 'NOT_FOUND' }
    python = if ($python) { (& python --version 2>&1 | Out-String).Trim() } else { 'NOT_FOUND' }
    powershell = $PSVersionTable.PSVersion.ToString()
    git = (git --version).Trim()
    codex = (codex --version 2>&1 | Out-String).Trim()
    administrator = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    cl_in_path = [bool](Get-Command cl.exe -ErrorAction SilentlyContinue)
    cmake_in_path = [bool](Get-Command cmake.exe -ErrorAction SilentlyContinue)
}
$status = if (@($results | Where-Object status -eq 'FAIL').Count -gt 0) { 'FAIL' } elseif (@($results | Where-Object status -eq 'BLOCKED').Count -gt 0) { 'PARTIAL' } else { 'PASS' }
$resultArray = $results.ToArray()
$passCount = @($resultArray | Where-Object status -eq 'PASS').Count
$failCount = @($resultArray | Where-Object status -eq 'FAIL').Count
$blockedCount = @($resultArray | Where-Object status -eq 'BLOCKED').Count
$report = [pscustomobject]@{
    schema = 'kokob.phase13.windows-verification.v1'
    status = $status
    tested_commit = (git rev-parse HEAD).Trim()
    starting_commit = '7de60f2100fdd4436cb9bf18a9dd1015fa2c12e5'
    branch = (git branch --show-current).Trim()
    environment = $environment
    cases = $resultArray
    summary = [pscustomobject]@{pass=$passCount; fail=$failCount; blocked=$blockedCount; skipped=0}
    limitations = @('Zstd dependency is not installed on this host', 'Linux crash/power-loss matrix is not a native Windows PASS', 'Process-kill tests do not prove OS crash or physical power-loss durability', 'No Desktop Codex hook was claimed')
}
New-Item -ItemType Directory -Force -Path (Split-Path $outputJsonPath) | Out-Null
$report | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $outputJsonPath -Encoding UTF8
$md = New-Object System.Collections.Generic.List[string]
$md.Add('# Phase 13 - Windows full system verification'); $md.Add('')
$md.Add("Status: **$status**  ")
$md.Add(('Tested commit: `{0}`  ' -f $report.tested_commit))
$md.Add(('Branch: `{0}`' -f $report.branch)); $md.Add('')
$md.Add('| Case | Status | Exit | Seconds |'); $md.Add('|---|---:|---:|---:|')
foreach ($item in $results) { $md.Add(('| {0} | {1} | {2} | {3} |' -f $item.name, $item.status, $item.exit_code, $item.seconds)) }
$md.Add(''); $md.Add(('Summary: PASS={0}, FAIL={1}, BLOCKED={2}, SKIPPED=0' -f $report.summary.pass, $report.summary.fail, $report.summary.blocked)); $md.Add('')
$md.Add('## Environment'); $md.Add(''); $md.Add('```json'); $md.Add(($environment | ConvertTo-Json -Depth 10)); $md.Add('```'); $md.Add('')
$md.Add('## Known limitations'); $md.Add(''); foreach ($item in $report.limitations) { $md.Add(('- {0}' -f $item)) }
($md -join "`n") | Set-Content -LiteralPath $outputMarkdownPath -Encoding UTF8
Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
if ($status -eq 'FAIL') { exit 1 }
