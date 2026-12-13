[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$KokobBin,
    [Parameter(Mandatory=$true)][string]$Root
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $Root | Out-Null
$store = Join-Path $Root 'store'
$stable = Join-Path $Root 'stable.txt'
$large = Join-Path $Root 'large.bin'
$out = Join-Path $Root 'child.out'; $err = Join-Path $Root 'child.err'
[IO.File]::WriteAllText($stable, 'stable-committed-payload')
$bytes = New-Object byte[] (64 * 1024 * 1024)
(New-Object Random 1337).NextBytes($bytes)
[IO.File]::WriteAllBytes($large, $bytes)
& $KokobBin init $store | Out-Null
& $KokobBin put stable $stable $store | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'stable put failed' }
$child = Start-Process -FilePath $KokobBin -ArgumentList @('put','interrupted',$large,$store) -PassThru -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err
Start-Sleep -Milliseconds 80
if (-not $child.HasExited) { Stop-Process -Id $child.Id -Force }
$child.WaitForExit()
& $KokobBin init $store | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'reopen after process termination failed' }
$verifyErr = Join-Path $Root 'verify.err'
$previousErrorAction = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$verify = & $KokobBin verify --json $store 2> $verifyErr
$ErrorActionPreference = $previousErrorAction
$verifyCode = $LASTEXITCODE
if ($verifyCode -notin @(0,4)) { throw "verify failed after process termination: $verifyCode $($verify -join ' ')" }
$report = ($verify | Out-String | ConvertFrom-Json)
if ($report.missing_objects -ne 0 -or $report.corrupt_objects -ne 0 -or $report.unexpected_entries -ne 0) { throw 'integrity findings after process termination' }
[pscustomobject]@{status='PASS'; child_exit=$child.ExitCode; verify_exit=$verifyCode; verify_status=$report.status; missing=$report.missing_objects; corrupt=$report.corrupt_objects; unexpected=$report.unexpected_entries; note='process termination only; not OS crash or power-loss evidence'} | ConvertTo-Json -Compress
