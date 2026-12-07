param(
    [Parameter(Mandatory=$true)][ValidateSet('A','B','C','D','E')][string]$Scenario,
    [string]$Context = 'docker-desktop',
    [int]$ApiPort = 18080
)
. "$PSScriptRoot/Common.ps1"
Assert-LocalContext
$root = Split-Path $PSScriptRoot -Parent
$runId = "$(Get-Date -Format yyyyMMdd-HHmmss)-$([guid]::NewGuid().ToString('N').Substring(0,6))"
$queue = "lab-$($Scenario.ToLowerInvariant())-$runId"
$target = "$Scenario-$runId-target"
$control = "$Scenario-$runId-control"
$folder = Join-Path $root "evidence/$Scenario-$runId"
$null = New-Item -ItemType Directory -Path $folder
# Only experiment A uses Auto ACK.
$autoAck = ($Scenario -eq 'A').ToString().ToLowerInvariant()

# Enable graceful shutdown in experiments C, D and E.
$graceful = ($Scenario -in @('C','D','E')).ToString().ToLowerInvariant()

# Enable crash simulation only in experiment E.
$allowCrash = ($Scenario -eq 'E').ToString().ToLowerInvariant()

# Use a shorter termination grace period in experiment D.
$grace = if ($Scenario -eq 'D') { 5 } else { 30 }

$pf = $null; $follower = $null
$oldLog = Join-Path $folder 'old-worker.log'
$newLog = Join-Path $folder 'new-worker.log'
$status = 'INCONCLUSIVE'
$reason = 'Experiment did not finish.'
try {
    # Scale down the previous run before changing experiment variables.
    K scale deployment/order-worker --replicas=0 | Out-Host
    Wait-Until { @(Get-WorkerPods).Count -eq 0 } 60 'previous workers removed'
    $patch = @{spec=@{template=@{spec=@{
        terminationGracePeriodSeconds=$grace
        containers=@(@{name='order-worker';env=@(
            @{name='QUEUE_NAME';value=$queue},
            @{name='AUTO_ACK';value=$autoAck},
            @{name='GRACEFUL_SHUTDOWN';value=$graceful},
            @{name='TASK_SECONDS';value='20'},
            @{name='ALLOW_LAB_CRASH';value=$allowCrash}
        )})
    }}}}
    $patchPath = Join-Path $folder 'configuration-patch.json'
    $patch | ConvertTo-Json -Depth 15 | Set-Content -Encoding Ascii $patchPath
    K patch deployment/order-worker --type=strategic --patch-file $patchPath | Out-Host
    K scale deployment/order-worker --replicas=1 | Out-Host
    K rollout status deployment/order-worker --timeout=120s | Out-Host
    $old = @(Get-WorkerPods)[0].metadata.name
    if (-not $old) { throw 'No worker pod found.' }
    K get pod $old -o json | Set-Content -Encoding UTF8 (Join-Path $folder 'old-pod-before.json')
    $follower = Start-Process kubectl -ArgumentList @('--context',$Context,'-n',$LabNamespace,'logs','-f',$old) `
        -RedirectStandardOutput $oldLog -RedirectStandardError (Join-Path $folder 'old-worker.stderr.log') -PassThru -NoNewWindow
    # Local-only API port. Fail rather than connect to an unrelated service on that port.
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$ApiPort)
    try { $listener.Start() } finally { $listener.Stop() }
    $pf = Start-Process kubectl -ArgumentList @('--context',$Context,'-n',$LabNamespace,'port-forward','--address','127.0.0.1','svc/order-api',"${ApiPort}:8080") `
        -RedirectStandardOutput (Join-Path $folder 'port-forward.log') -RedirectStandardError (Join-Path $folder 'port-forward.stderr.log') -PassThru -NoNewWindow
    $url = "http://127.0.0.1:$ApiPort"
    Wait-Until {
        if ($pf.HasExited) { throw 'Port-forward exited.' }
        try { (Invoke-RestMethod "$url/health" -TimeoutSec 2).status -eq 'up' } catch { $false }
    } 20 'API port-forward'
    function Publish([string]$Id) {
        $body = @{queue=$queue;id=$Id} | ConvertTo-Json -Compress
        $reply = Invoke-RestMethod "$url/orders" -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 15
        if (-not $reply.confirmed) { throw 'No publisher confirmation.' }
        "$(Get-Date -Format o) id=$Id confirmed=true" | Add-Content (Join-Path $folder 'published.log')
    }
    Publish $target
    Wait-Until { (Get-Logs $old) -match "EVENT=START id=$target redelivered=false" } 15 'target started'
    Start-Sleep -Seconds 3
    $triggerTime = [DateTimeOffset]::UtcNow
    "trigger=$($triggerTime.ToString('o')) oldPod=$old" | Set-Content (Join-Path $folder 'trigger.log')
    if ($Scenario -eq 'E') {
        # FailFast in the actual worker process, not a force-deleted API object.
        # Pass the exec separator directly to the native command.
        & kubectl --context $Context -n $LabNamespace exec $old '--' touch /tmp/lab-crash-request | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Failed to trigger worker crash.' }
    } else {
        K rollout restart deployment/order-worker | Out-Host
    }
    Publish $control
    if ($Scenario -eq 'E') {
        Wait-Until {
            $p = K get pod $old -o json | Out-String | ConvertFrom-Json
            $p.status.containerStatuses[0].restartCount -gt 0
        } 90 'worker container restarted'
        K logs $old --previous | Set-Content -Encoding UTF8 (Join-Path $folder 'previous-worker.log')
        $new = $old
    } else {
        K rollout status deployment/order-worker --timeout=120s | Out-Host
        Wait-Until { @((Get-WorkerPods) | Where-Object { $_.metadata.name -eq $old }).Count -eq 0 } 60 'old worker terminated'
        $new = @(Get-WorkerPods)[0].metadata.name
    }
    # The control message must complete even when the first target is lost.
    Wait-Until {
        $logs = Get-Logs $new
        ($logs -match "EVENT=COMPLETE id=$control " -and ($autoAck -eq 'true' -or $logs -match "EVENT=ACK_SENT id=$control"))
    } 100 'control order completed'
    # The control can arrive before a redelivered target; explicitly wait for both.
    if ($Scenario -in @('B','D','E')) {
        Wait-Until { (Get-Logs $new) -match "EVENT=ACK_SENT id=$target" } 100 'redelivered target completed'
    }
    Start-Sleep -Seconds 1
    Get-Logs $new | Set-Content -Encoding UTF8 $newLog
    K get pod $new -o json | Set-Content -Encoding UTF8 (Join-Path $folder 'new-pod.json')
    K get deployment order-worker -o yaml | Set-Content -Encoding UTF8 (Join-Path $folder 'deployment.yaml')
    K get events --sort-by=.metadata.creationTimestamp | Set-Content -Encoding UTF8 (Join-Path $folder 'events.txt')
    # Bypass the PowerShell helper so kubectl receives the exec separator.
    $queueLines = & kubectl --context $Context -n $LabNamespace exec deployment/rabbitmq '--' rabbitmqctl list_queues name messages_ready messages_unacknowledged
    if ($LASTEXITCODE -ne 0) { throw 'Failed to query RabbitMQ queue state.' }
    $queueLines | Set-Content -Encoding UTF8 (Join-Path $folder 'queues.txt')
    if ($follower -and -not $follower.HasExited) {
        $null = $follower.WaitForExit(3000)
        if (-not $follower.HasExited) { Stop-Process -Id $follower.Id -Force }
    }
    $oldText = if ($Scenario -eq 'E') { Get-Content (Join-Path $folder 'previous-worker.log') -Raw } else { Get-Content $oldLog -Raw }
    $newText = Get-Content $newLog -Raw
    $oldStart = $oldText -match "EVENT=START id=$target redelivered=false"
    $oldComplete = $oldText -match "EVENT=COMPLETE id=$target "
    $oldAck = $oldText -match "EVENT=ACK_SENT id=$target"
    $newStart = $newText -match "EVENT=START id=$target "
    $redelivered = $newText -match "EVENT=START id=$target redelivered=true"
    $newComplete = $newText -match "EVENT=COMPLETE id=$target "
    $newAck = $newText -match "EVENT=ACK_SENT id=$target"
    $shutdown = $oldText -match 'EVENT=SHUTDOWN_REQUESTED'
    $interrupted = $oldText -match "EVENT=INTERRUPTED id=$target "
    $exitMarker = $oldText -match 'EVENT=WORKER_EXIT'
    $crashed = $oldText -match 'EVENT=FORCED_CRASH'
    $empty = ($queueLines -join "`n") -match "(?m)^$queue\s+0\s+0\s*$"
    $controlDone = $newText -match "EVENT=COMPLETE id=$control "
    # Check exact evidence rather than treating missing logs as successful proof.
    $matchExpected = switch ($Scenario) {
        'A' { $shutdown -and $interrupted -and $exitMarker -and -not $oldComplete -and -not $newStart }
        'B' { $shutdown -and $interrupted -and $exitMarker -and -not $oldComplete -and $redelivered -and $newComplete -and $newAck }
        'C' { $shutdown -and $oldComplete -and $oldAck -and $exitMarker -and -not $newStart }
        'D' { $shutdown -and -not $oldComplete -and -not $exitMarker -and $redelivered -and $newComplete -and $newAck }
        'E' { $crashed -and -not $shutdown -and -not $oldComplete -and -not $exitMarker -and $redelivered -and $newComplete -and $newAck }
    }
    # Timestamps from worker logs allow elapsed-time comparisons across pods.
    function Event-Time([string]$Text,[string]$Pattern) {
        $line = ($Text -split "`n" | Where-Object { $_ -match $Pattern } | Select-Object -First 1)
        if ($line -and $line -match '^([^ ]+) ') { return [DateTimeOffset]::Parse($Matches[1]) }
        return $null
    }
    $startAt = Event-Time $oldText "EVENT=START id=$target "
    $shutdownAt = Event-Time $oldText 'EVENT=(SHUTDOWN_REQUESTED|FORCED_CRASH)'
    $exitAt = Event-Time $oldText 'EVENT=WORKER_EXIT'
    $finishAt = if ($oldComplete) { Event-Time $oldText "EVENT=COMPLETE id=$target " } else { Event-Time $newText "EVENT=COMPLETE id=$target " }
    $beforeStop = if ($startAt -and $shutdownAt) { [Math]::Round(($shutdownAt-$startAt).TotalSeconds,3) } else { $null }
    $latency = if ($startAt -and $finishAt) { [Math]::Round(($finishAt-$startAt).TotalSeconds,3) } else { $null }
    $shutdownDuration = if ($shutdownAt -and $exitAt) { [Math]::Round(($exitAt-$shutdownAt).TotalSeconds,3) } else { $null }
    $status = if ($oldStart -and $controlDone -and $empty -and $matchExpected -and $beforeStop -gt 0 -and $beforeStop -lt 15) { 'PASS' } else { 'INCONCLUSIVE' }
    $reason = if ($status -eq 'PASS') { 'Observed evidence matches the hypothesis.' } else { 'Unexpected or missing evidence, or termination occurred too late. Inspect logs and rerun.' }
    $row = [pscustomobject]@{
        scenario=$Scenario;runId=$runId;autoAck=$autoAck;graceful=$graceful;graceSeconds=$grace
        published=2;oldTargetCompleted=$oldComplete;newTargetCompleted=$newComplete
        targetLost=($oldStart -and -not $oldComplete -and -not $newComplete -and $empty)
        targetRedelivered=$redelivered;controlCompleted=$controlDone;queueEmpty=$empty
        shutdownMarker=$shutdown;exitMarker=$exitMarker;forcedCrashMarker=$crashed
        secondsBeforeShutdown=$beforeStop;targetCompletionSeconds=$latency;observedShutdownSeconds=$shutdownDuration
        result=$status;notes=$reason
    }
    $row | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $folder 'result.csv')
    $row | Export-Csv -NoTypeInformation -Encoding UTF8 -Append (Join-Path $root 'evidence/results.csv')
    $row | Format-List | Out-Host
} catch {
    $reason = $_.Exception.Message
    Write-Warning $reason
    $reason | Set-Content (Join-Path $folder 'error.txt')
} finally {
    if ($pf -and -not $pf.HasExited) { Stop-Process -Id $pf.Id -Force }
    if ($follower -and -not $follower.HasExited) { Stop-Process -Id $follower.Id -Force }
    Write-Host "Evidence: $folder"
}
if ($status -ne 'PASS') { throw "Experiment $Scenario is inconclusive: $reason" }
