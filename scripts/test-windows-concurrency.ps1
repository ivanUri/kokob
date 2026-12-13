[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$SessionBin,
    [Parameter(Mandatory=$true)][string]$Root
)
$ErrorActionPreference = 'Stop'
$workspace = Join-Path $Root 'workspace'
$store = Join-Path $Root 'store'
New-Item -ItemType Directory -Force -Path $workspace | Out-Null
[IO.File]::WriteAllText((Join-Path $workspace 'state.txt'), 'concurrency')
$out1 = Join-Path $Root 'first.out'; $err1 = Join-Path $Root 'first.err'
$first = Start-Process -FilePath $SessionBin -ArgumentList @('--store',$store,'--workspace',$workspace,'--','powershell.exe','-NoProfile','-Command','Start-Sleep -Seconds 5') -PassThru -WindowStyle Hidden -RedirectStandardOutput $out1 -RedirectStandardError $err1
Start-Sleep -Milliseconds 800
$previousErrorAction = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$secondOutput = & $SessionBin --store $store --workspace $workspace -- powershell.exe -NoProfile -Command 'Start-Sleep -Seconds 1' 2>&1
$ErrorActionPreference = $previousErrorAction
$secondCode = $LASTEXITCODE
$first.WaitForExit()
$first.Refresh()
if ($secondCode -eq 0) { throw 'second session unexpectedly acquired the writer lock' }
$firstOutput = Get-Content -Raw $out1 -ErrorAction SilentlyContinue
if ($firstOutput -notmatch '"status":"completed"') { throw "first session did not complete`n$firstOutput`n$(Get-Content -Raw $err1)" }
[pscustomobject]@{status='PASS'; first_exit='completed'; competing_session_exit=$secondCode; expected='exclusive writer lock rejected competing session'} | ConvertTo-Json -Compress
