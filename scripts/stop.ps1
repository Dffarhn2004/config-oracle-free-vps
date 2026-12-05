$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $root 'modules\Common.psm1') -Force
$state=Get-State
# Marker is independent of the worker's state snapshots; do not kill an in-flight request.
$marker=Join-Path $root 'state\stop.request'
New-Item -ItemType Directory -Path (Split-Path $marker) -Force | Out-Null
[IO.File]::WriteAllText($marker,(Get-Date).ToUniversalTime().ToString('o'))
Write-Host 'Stop marker saved. The provisioning worker will stop before its next request. An already submitted OCI operation may continue.'
Write-Host 'After reconciling OCI, remove state\stop.request manually to resume.'
