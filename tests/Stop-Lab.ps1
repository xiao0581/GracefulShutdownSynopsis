param([string]$Context = 'docker-desktop')
. "$PSScriptRoot/Common.ps1"
Assert-LocalContext
# Stop only the worker. Keep the broker and API for inspection.
K scale deployment/order-worker --replicas=0
