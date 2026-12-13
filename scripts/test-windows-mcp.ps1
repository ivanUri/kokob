[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$McpBin,
    [Parameter(Mandatory=$true)][string]$Root
)
$ErrorActionPreference = 'Stop'
$workspace = Join-Path $Root 'workspace with spaces 工作'
$store = Join-Path $Root 'store'
New-Item -ItemType Directory -Force -Path $workspace | Out-Null
[IO.File]::WriteAllText((Join-Path $workspace 'state.txt'), 'before')

function Invoke-Mcp([object[]]$Requests) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $McpBin
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = New-Object Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    foreach ($request in $Requests) {
        $line = ($request | ConvertTo-Json -Compress -Depth 15) + "`n"
        $bytes = [Text.Encoding]::UTF8.GetBytes($line)
        $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    }
    $p.StandardInput.BaseStream.Close()
    $stdout = $p.StandardOutput.ReadToEnd()
    $stderr = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    if ($p.ExitCode -ne 0) { throw "MCP exited $($p.ExitCode): $stderr`n$stdout" }
    return @($stdout -split "`r?`n" | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
}

$init = @{jsonrpc='2.0'; id=1; method='initialize'; params=@{protocolVersion='2024-11-05'; capabilities=@{}; clientInfo=@{name='phase13-windows'; version='1'}}}
$bad = @{jsonrpc='2.0'; id=2; method='tools/call'; params=@{name='bstate_verify'; arguments=@{store=$store; bin='not-allowed'}}}
$firstRequests = @($init)
$firstRequests += @{jsonrpc='2.0'; id=3; method='notifications/initialized'}
$firstRequests += $bad
$firstRequests += @{jsonrpc='2.0'; id=4; method='tools/call'; params=@{name='bstate_checkpoint'; arguments=@{workspace=$workspace; store=$store; name='before'}}}
$first = Invoke-Mcp $firstRequests
if (-not $first[1].result.isError) { throw 'MCP accepted an unknown executable argument' }
[IO.File]::WriteAllText((Join-Path $workspace 'state.txt'), 'after')
$init2 = @{jsonrpc='2.0'; id=10; method='initialize'; params=@{protocolVersion='2024-11-05'; capabilities=@{}; clientInfo=@{name='phase13-windows'; version='1'}}}
$secondRequests = @($init2)
$secondRequests += @{jsonrpc='2.0'; id=11; method='notifications/initialized'}
$secondRequests += @{jsonrpc='2.0'; id=12; method='tools/call'; params=@{name='bstate_checkpoint'; arguments=@{workspace=$workspace; store=$store; name='after'; base='before'}}}
$secondRequests += @{jsonrpc='2.0'; id=13; method='tools/call'; params=@{name='bstate_diff'; arguments=@{store=$store; before='before'; after='after'}}}
$secondRequests += @{jsonrpc='2.0'; id=14; method='tools/call'; params=@{name='bstate_verify'; arguments=@{store=$store}}}
$second = Invoke-Mcp $secondRequests
$diffText = $second[2].result.structuredContent
if ($second[1].result.isError -or $second[2].result.isError -or $second[3].result.isError) { throw ("MCP end-to-end tool call failed: " + ($second | ConvertTo-Json -Compress -Depth 15)) }
[pscustomobject]@{status='PASS'; initialize='PASS'; notification='PASS'; unknown_argument='REJECTED'; checkpoint='PASS'; diff='PASS'; verify=$second[3].result.structuredContent.status; workspace=$workspace} | ConvertTo-Json -Compress
