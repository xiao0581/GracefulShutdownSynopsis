param([string]$Context = 'docker-desktop', [int]$ApiPort = 18080)
$ErrorActionPreference = 'Stop'
foreach ($scenario in @('A','B','C','D','E')) {
    Write-Host "=== Experiment $scenario ==="
    & "$PSScriptRoot/Run-Experiment.ps1" -Scenario $scenario -Context $Context -ApiPort $ApiPort
}
Import-Csv "$PSScriptRoot/../evidence/results.csv" | Format-Table scenario,result,targetLost,targetRedelivered,targetCompletionSeconds,observedShutdownSeconds
