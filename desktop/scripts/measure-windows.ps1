[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)] [int]$ProcessId,
    [ValidateSet('window','strip','tray','economy')] [string]$Mode = 'tray',
    [ValidateRange(10,3600)] [int]$Seconds = 300
)
$ErrorActionPreference = 'Stop'
function Read-PerformanceStatusSample {
    $app = Get-Process -Id $ProcessId -ErrorAction Stop
    if ($app.ProcessName -notin @('PerformanceStatus','performance-status')) { throw 'Select a Performance Status process.' }
    [pscustomobject]@{ Elapsed = $timer.Elapsed.TotalSeconds; RunId = $app.StartTime.Ticks;
        CpuSeconds = $app.TotalProcessorTime.TotalSeconds; PrivateMiB = $app.PrivateMemorySize64/1MB;
        WorkingSetMiB = $app.WorkingSet64/1MB; Handles = $app.HandleCount }
}
Write-Host "Keep $Mode visible as selected. Warming up for 65 seconds."
Start-Sleep -Seconds 65
$timer = [System.Diagnostics.Stopwatch]::StartNew()
$records = @(Read-PerformanceStatusSample)
while ($timer.Elapsed.TotalSeconds -lt $Seconds) {
    Start-Sleep -Seconds 5
    $row = Read-PerformanceStatusSample
    if ($row.RunId -ne $records[0].RunId) { throw 'Application restarted' }
    $records += $row
}
$average = 100 * ($records[-1].CpuSeconds-$records[0].CpuSeconds) / ($records[-1].Elapsed-$records[0].Elapsed)
$sorted = @($records.PrivateMiB | Sort-Object)
$middle = [int][Math]::Floor($sorted.Count/2)
$median = if ($sorted.Count % 2) { $sorted[$middle] } else { ($sorted[$middle-1]+$sorted[$middle])/2 }
[pscustomobject]@{Mode=$Mode; CpuPercentOfOneCore=[Math]::Round($average,3);
    MedianPrivateMiB=[Math]::Round($median,2);PeakPrivateMiB=[Math]::Round($sorted[-1],2);
    DeltaHandles=$records[-1].Handles-$records[0].Handles;Samples=$records.Count}
