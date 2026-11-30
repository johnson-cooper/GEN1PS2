# Run one cold scene in a portable PCSX2 test copy. Capture its GS framebuffer
# from an unused PINE savestate slot. No desktop capture or input injection.
param(
    [Parameter(Mandatory)][string]$TestRoot,
    [Parameter(Mandatory)][string]$Map,
    [Parameter(Mandatory)][int]$X,
    [Parameter(Mandatory)][int]$Y,
    [Parameter(Mandatory)][string]$Output,
    [ValidateRange(0,3)][int]$Tilt = 3,
    [ValidateRange(360,12000)][int]$Frame = 480,
    [string]$Stats = 'stats'
)
$ErrorActionPreference = 'Stop'
if ($Map -notmatch '^[A-Z0-9_]+$' -or $X -lt 0 -or $Y -lt 0 -or $Frame % 120) {
    throw 'Use a map ID, nonnegative cell coordinates and a frame divisible by 120.'
}
$root = (Resolve-Path -LiteralPath $TestRoot).Path
$rt = Join-Path $root 'bin/runtime'
$emu = Join-Path $root 'emu'
$elf = (Resolve-Path -LiteralPath "$root/bin/pokered.elf").Path
$exe = (Resolve-Path -LiteralPath "$emu/pcsx2-qt.exe").Path
$log = Join-Path $emu 'logs/emulog.txt'
$png = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output)
if ([IO.Path]::GetExtension($png) -ne '.png') { throw 'Output must be a PNG.' }
Add-Type -AssemblyName System.IO.Compression.FileSystem
foreach ($dir in 'bin','bin/runtime','bin/saves','emu','emu/memcards','emu/sstates','emu/logs') {
    if ((Get-Item -LiteralPath (Join-Path $root $dir)).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Expected a private directory at $dir"
    }
}
$ini = Get-Content -Raw -LiteralPath "$emu/inis/PCSX2.ini"
foreach ($pattern in 'MemoryCards\s*=\s*memcards','Savestates\s*=\s*sstates','Logs\s*=\s*logs','EnablePINE\s*=\s*true') {
    if ($ini -notmatch "(?m)^$pattern\s*$") { throw 'Expected portable memory cards, savestates, logs and enabled PINE.' }
}
if (!(Test-Path -LiteralPath "$emu/portable.txt") -or $ini -notmatch '(?m)^PINESlot\s*=\s*(\d+)\s*$') {
    throw 'Expected a portable emulator with a dedicated PINE port.'
}
$port = [int]$Matches[1]
if ([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners().Port -contains $port) {
    throw "PINE port $port is already in use."
}
if (Get-Process -Name pcsx2-qt -ErrorAction SilentlyContinue | Where-Object Path -eq $exe) {
    throw 'The private emulator is already running.'
}
foreach ($flag in 'dev_map.flag','dev_tilt.flag','stats.flag','bake.flag') {
    if (Test-Path -LiteralPath "$rt/$flag") { throw "Private runtime already contains $flag" }
}
$slot = 9
while ($slot -ge 0 -and (Get-ChildItem -LiteralPath "$emu/sstates" -Filter "*.0$slot.p2s*")) { $slot-- }
if ($slot -lt 0) { throw 'The private emulator has no unused savestate slot.' }
function Request-Snapshot {
    $listener = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction Stop
    $owners = @($listener | ForEach-Object OwningProcess | Sort-Object -Unique)
    if ($owners.Count -ne 1 -or $owners[0] -ne $proc.Id) {
        throw "Capture port $port must belong to the launched private emulator."
    }
    $client = [Net.Sockets.TcpClient]::new('127.0.0.1',$port)
    try {
        $stream = $client.GetStream()
        $stream.ReadTimeout = 5000
        $request = [byte[]](6,0,0,0,9,$slot)
        $stream.Write($request,0,6)
        $reader = [IO.BinaryReader]::new($stream)
        if ($reader.ReadUInt32() -ne 5 -or $reader.ReadByte() -ne 0) { throw 'PINE rejected the capture.' }
    } finally { $client.Dispose() }
}
$flags = @()
$proc = $null
$state = $null
try {
    foreach ($item in @(@('dev_map.flag',"$Map $X $Y"),@('dev_tilt.flag',"300 $Tilt"),@('stats.flag',$Stats))) {
        $file = Join-Path $rt $item[0]
        [IO.File]::WriteAllText($file,$item[1])
        $flags += $file
    }
    $start = [DateTime]::UtcNow
    $proc = Start-Process -FilePath $exe -WorkingDirectory $emu -ArgumentList "-batch -elf `"$elf`"" -WindowStyle Hidden -PassThru
    do {
        Start-Sleep -Milliseconds 350
        if ($proc.HasExited -or [DateTime]::UtcNow -gt $start.AddMinutes(5)) { throw "No frame $Frame at $Map." }
        $ready = (Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).LastWriteTimeUtc -ge $start -and
            (Select-String -LiteralPath $log -SimpleMatch "[lua] frames=$Frame " -Quiet)
    } until ($ready)
    $dir = [IO.Path]::GetDirectoryName($png)
    [IO.Directory]::CreateDirectory($dir) | Out-Null
    # A busy card can defer a savestate. Retry after the write completes.
    $captured = $false
    for ($i=0; $i -lt 5 -and !$captured; $i++) {
        try { Request-Snapshot } catch {
            if ($i -eq 4) { throw }
            Start-Sleep -Milliseconds 500
            continue
        }
        for ($j=0; $j -lt 20 -and !$captured; $j++) {
            Start-Sleep -Milliseconds 250
            $state = Get-ChildItem -LiteralPath "$emu/sstates" -Filter "*.0$slot.p2s" | Select-Object -First 1
            if (!$state) { continue }
            try {
                $zip = [IO.Compression.ZipFile]::OpenRead($state.FullName)
                try { [IO.Compression.ZipFileExtensions]::ExtractToFile($zip.GetEntry('Screenshot.png'),$png,$true) }
                finally { $zip.Dispose() }
                $captured = $true
            } catch [IO.IOException] {}
        }
    }
    if (!$captured) { throw 'PCSX2 did not produce a completed framebuffer capture.' }
    Copy-Item -LiteralPath $log -Destination ([IO.Path]::ChangeExtension($png,'.log'))
    Write-Output $png
} finally {
    if ($proc -and !$proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
    if ($state) { Remove-Item -LiteralPath $state.FullName }
    foreach ($file in $flags) { Remove-Item -LiteralPath $file }
}
