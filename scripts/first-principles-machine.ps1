param(
    [string]$Output = "reports/first_principles/03_MACHINE_CALIBRATION.json",
    [int]$MemoryMiB = 128,
    [int]$FileMiB = 64,
    [int]$Rounds = 5
)

$ErrorActionPreference = "Stop"
$repo = (Get-Location).Path
$outputPath = [IO.Path]::GetFullPath((Join-Path $repo $Output))
$outputDir = Split-Path -Parent $outputPath
New-Item -ItemType Directory -Force -Path $outputDir | Out-Null
$work = Join-Path ([IO.Path]::GetTempPath()) ("kokob-first-principles-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $work | Out-Null

try {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    function Measure-Seconds([scriptblock]$Action, [int]$Count = 1) {
        $values = @()
        for ($i = 0; $i -lt $Count; $i++) {
            $timer = [Diagnostics.Stopwatch]::StartNew()
            & $Action
            $timer.Stop()
            $values += $timer.Elapsed.TotalSeconds
        }
        $sorted = @($values | Sort-Object)
        $p50 = $sorted[[Math]::Floor(($sorted.Count - 1) * 0.50)]
        $p95 = $sorted[[Math]::Floor(($sorted.Count - 1) * 0.95)]
        [ordered]@{ values = $values; min = ($sorted | Select-Object -First 1); p50 = $p50; p95 = $p95; max = ($sorted | Select-Object -Last 1) }
    }
    function MiBPerSecond([double]$bytes, [double]$seconds) {
        if ($seconds -le 0) { return $null }
        return [Math]::Round($bytes / $seconds / 1MB, 3)
    }

    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $os = Get-CimInstance Win32_OperatingSystem
    $memory = Get-CimInstance Win32_ComputerSystem
    $driveLetter = (Split-Path $repo -Qualifier).TrimEnd(':') + ':'
    $volume = Get-CimInstance Win32_Volume | Where-Object DriveLetter -eq $driveLetter | Select-Object -First 1
    $block = 64KB
    $bytes = $MemoryMiB * 1MB
    $source = New-Object byte[] $bytes
    $target = New-Object byte[] $bytes
    $rng = New-Object System.Random 731927
    $rng.NextBytes($source)

    $copy = Measure-Seconds { [Buffer]::BlockCopy($source, 0, $target, 0, $source.Length) } $Rounds
    $copyBytes = [double]$bytes * $Rounds

    $working = New-Object int[] ([Math]::Max(1, [int]($MemoryMiB * 1024 * 1024 / 4)))
    for ($i = 0; $i -lt $working.Length; $i++) { $working[$i] = (($i * 1103515245 + 12345) -band 0x7fffffff) % $working.Length }
    $steps = [Math]::Min(4000000, $working.Length * 8)
    $randomAccess = Measure-Seconds {
        $index = 1
        for ($j = 0; $j -lt $steps; $j++) { $index = $working[$index] }
        if ($index -lt 0) { throw "unreachable" }
    } $Rounds

    $probe = Join-Path $work "probe.bin"
    $fileBytes = $FileMiB * 1MB
    $fileBuffer = New-Object byte[] $block
    $rng.NextBytes($fileBuffer)
    $write = Measure-Seconds {
        $stream = New-Object System.IO.FileStream($probe, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None, $block, [IO.FileOptions]::SequentialScan)
        try {
            $left = $fileBytes
            while ($left -gt 0) { $n = [Math]::Min($left, $fileBuffer.Length); $stream.Write($fileBuffer, 0, $n); $left -= $n }
            $stream.Flush()
        } finally { $stream.Dispose() }
    } $Rounds
    $writeThrough = Measure-Seconds {
        $stream = New-Object System.IO.FileStream($probe, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None, $block, [IO.FileOptions]::WriteThrough)
        try {
            $left = $fileBytes
            while ($left -gt 0) { $n = [Math]::Min($left, $fileBuffer.Length); $stream.Write($fileBuffer, 0, $n); $left -= $n }
            $stream.Flush($true)
        } finally { $stream.Dispose() }
    } $Rounds
    $readBuffer = New-Object byte[] $block
    $read = Measure-Seconds {
        $stream = New-Object System.IO.FileStream($probe, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read, $block, [IO.FileOptions]::SequentialScan)
        try { while ($stream.Read($readBuffer, 0, $readBuffer.Length) -gt 0) {} } finally { $stream.Dispose() }
    } $Rounds
    $openClose = Measure-Seconds {
        for ($j = 0; $j -lt 100; $j++) {
            $stream = New-Object System.IO.FileStream($probe, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read, 4096, [IO.FileOptions]::None)
            $stream.Dispose()
        }
    } $Rounds

    $result = [ordered]@{
        schema = "kokob.first-principles.machine.v1"
        generated_utc = [DateTime]::UtcNow.ToString("o")
        repository = $repo
        environment = [ordered]@{
            os = $os.Caption
            os_version = $os.Version
            architecture = $env:PROCESSOR_ARCHITECTURE
            cpu = $cpu.Name
            cpu_vendor = $cpu.Manufacturer
            logical_processors = $cpu.NumberOfLogicalProcessors
            physical_cores = $cpu.NumberOfCores
            ram_bytes = $memory.TotalPhysicalMemory
            volume = $volume.DriveLetter
            filesystem = $volume.FileSystem
            allocation_unit_bytes = $volume.BlockSize
            capacity_bytes = $volume.Capacity
            free_bytes_at_run = $volume.FreeSpace
            zig = ((Get-ChildItem "$env:TEMP\kokob-zig-*\zig-x86_64-windows-0.17.1\zig.exe" -ErrorAction SilentlyContinue | Select-Object -First 1).FullName)
            hardware_counters = "unavailable: no ETW/WPA/VTune/uProf capture was enabled by this user-space harness"
            device_level_nand_writes = "unavailable: OS/file measurements are not device telemetry"
        }
        methodology = [ordered]@{
            memory_copy_bytes = $copyBytes
            random_access_steps = $steps
            file_bytes_per_round = $fileBytes
            file_io_block_bytes = $block
            rounds = $Rounds
            disposable_path = $work
            cache_control = "not controlled; results are warm/uncontrolled-cache observations"
        }
        measurements = [ordered]@{
            memory_copy = [ordered]@{ bytes = $copyBytes; seconds = $copy; mib_per_second = (MiBPerSecond $copyBytes $copy.p50) }
            pointer_chase = [ordered]@{ steps = $steps; seconds = $randomAccess; steps_per_second = ([Math]::Round($steps / $randomAccess.p50, 3)) }
            sequential_write = [ordered]@{ bytes = ($fileBytes * $Rounds); seconds = $write; mib_per_second = (MiBPerSecond ($fileBytes * $Rounds) $write.p50) }
            write_through_flush = [ordered]@{ bytes = ($fileBytes * $Rounds); seconds = $writeThrough; mib_per_second = (MiBPerSecond ($fileBytes * $Rounds) $writeThrough.p50) }
            sequential_read = [ordered]@{ bytes = ($fileBytes * $Rounds); seconds = $read; mib_per_second = (MiBPerSecond ($fileBytes * $Rounds) $read.p50) }
            file_open_close = [ordered]@{ operations = (100 * $Rounds); seconds = $openClose; opens_per_second = ([Math]::Round((100 * $Rounds) / $openClose.p50, 3)) }
        }
        interpretation = [ordered]@{
            lower_bound_warning = "These are capability-envelope observations, not mathematical lower bounds and not NAND-level I/O measurements."
            durability = "WriteThrough plus Flush(true) is measured as an OS contract experiment; it does not prove physical power-loss safety."
            next = "Correlate these envelope values with KokoB engine counters and Windows ETW/WPA traces when available."
        }
    }
    $json = $result | ConvertTo-Json -Depth 12
    [IO.File]::WriteAllText($outputPath, $json + [Environment]::NewLine, (New-Object Text.UTF8Encoding($false)))
    Write-Output ($json)
} finally {
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
