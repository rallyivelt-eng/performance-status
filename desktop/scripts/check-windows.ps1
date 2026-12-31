[CmdletBinding()]
param([string]$Exe = (Join-Path $PSScriptRoot '..\dist\PerformanceStatus\PerformanceStatus.exe'))
$ErrorActionPreference = 'Stop'
$exePath = (Resolve-Path -LiteralPath $Exe).Path
$report = Join-Path ([IO.Path]::GetTempPath()) ("PerformanceStatus-" + [guid]::NewGuid() + ".jsonl")
Write-Host "15-second local probe: $report"
$process = Start-Process -FilePath $exePath -ArgumentList @('--probe', ('"' + $report + '"')) -PassThru
if (-not $process.WaitForExit(25000)) { throw "Sampling timed out." }
if ($process.ExitCode -ne 0) { throw "Probe exit $($process.ExitCode)" }
$rows = @(Get-Content -LiteralPath $report -Encoding utf8 | ForEach-Object { ConvertFrom-Json -InputObject $_ })
if ($rows.Count -ne 15) { throw 'Incomplete run' }
$points = $rows[-1].seq - $rows[0].seq
if ($points -lt 13 -or $points -gt 15) { throw 'Unexpected sampling cadence' }
foreach ($key in 'cpu_pct','memory_pct','read_bps','write_bps','receive_bps','send_bps','total_bytes','free_bytes') {
    $valid = @($rows | Where-Object {
        $value = $_.$key
        ($value -is [ValueType]) -and ($value -ge 0) -and (($key -notlike '*_pct') -or ($value -le 100))
    })
    Write-Host "$key $($valid.Count)/15 valid"
    if ($valid.Count -lt 10) {
        if ($key -like '*_bps' -and $key -match 'receive|send' -and @($rows | Where-Object { $_.$key -eq 'offline' }).Count -ge 10) {
            Write-Warning 'No physical link. Repeat on an active interface.'
        } else {throw "Insufficient samples: $key. Check topology, permissions and counter availability."}
    }
}
if (@($rows | Where-Object { $_.free_bytes -gt $_.total_bytes }).Count) { throw 'Invalid capacity' }
Write-Host 'Probe completed. GUI, shell restoration, accuracy and power require separate tests.'
