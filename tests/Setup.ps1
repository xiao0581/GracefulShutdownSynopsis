param([string]$Context = 'docker-desktop', [switch]$SkipBuild)
. "$PSScriptRoot/Common.ps1"
Assert-LocalContext
$root = Split-Path $PSScriptRoot -Parent
Push-Location $root
try {
    if (-not $SkipBuild) {
        & docker build -t graceful-order-api:lab -f OrderApi/Dockerfile .
        if ($LASTEXITCODE -ne 0) { throw 'API image build failed.' }
        & docker build -t graceful-order-worker:lab -f OrderWorker/Dockerfile .
        if ($LASTEXITCODE -ne 0) { throw 'Worker image build failed.' }
        if ($Context -like 'kind-*') {
            & kind load docker-image graceful-order-api:lab graceful-order-worker:lab --name $Context.Substring(5)
            if ($LASTEXITCODE -ne 0) { throw 'kind image load failed.' }
        }
    }
    K apply -f k8s/namespace.yaml
    K apply -f k8s/rabbitmq.yaml
    K rollout status deployment/rabbitmq --timeout=180s
    K apply -f k8s/order-api.yaml
    K apply -f k8s/order-worker.yaml
    K rollout status deployment/order-api --timeout=120s
    K get pods
    Write-Host 'Setup complete. Worker remains at zero replicas until an experiment starts.'
} finally { Pop-Location }
