# Shared helpers. All cluster commands are scoped to this local context and namespace.
$ErrorActionPreference = 'Stop'
$LabNamespace = 'graceful-shutdown'
function Assert-LocalContext {
    if ($Context -ne 'docker-desktop' -and $Context -notmatch '^kind-[a-zA-Z0-9-]+$') {
        throw 'Only docker-desktop and kind-* contexts are allowed by this lab.'
    }
    $null = & kubectl --context $Context get nodes
    if ($LASTEXITCODE -ne 0) { throw 'Local Kubernetes is not available.' }
}
function K {
    $output = & kubectl --context $Context -n $LabNamespace @args
    if ($LASTEXITCODE -ne 0) { throw "kubectl failed: $args" }
    $output
}
function Wait-Until([scriptblock]$Condition, [int]$Seconds, [string]$Description) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        if (& $Condition) { return }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    throw "Timed out: $Description"
}
function Get-WorkerPods {
    (K get pods -l app=order-worker -o json | Out-String | ConvertFrom-Json).items
}
function Get-Logs([string]$PodName) {
    # A terminating pod may disappear between listing and reading.
    $lines = & kubectl --context $Context -n $LabNamespace logs $PodName 2>$null
    if ($LASTEXITCODE -eq 0) { return ($lines -join "`n") }
    return ''
}
