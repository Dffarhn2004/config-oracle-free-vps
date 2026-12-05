#requires -Version 5.1
param([ValidateSet('Tunnel','ApiKey','DashboardPassword')][string]$Action='Tunnel')
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
foreach($name in @('Common','Oracle','Deployment')){Import-Module (Join-Path $root "modules\$name.psm1") -Force}
$config=Get-ProjectConfig
$state=Get-State
if(!$state.instanceId -or $state.deploymentStatus -ne 'DEPLOYED_HEALTHY'){throw 'Complete the WAHA deployment first.'}
if($Action -ne 'Tunnel'){
    $credentials=Get-WahaCredentials $state.instanceId -ExistingOnly
    if($Action -eq 'ApiKey'){$credentials.apiKey | Set-Clipboard}else{$credentials.dashboardPassword | Set-Clipboard}
    Write-Host 'Secret copied to clipboard. Clear it after use; never paste into reports or logs.'
    return
}
$net=Get-InstancePublicAddress $state.instanceId
$key=Join-Path $root $config.sshPrivateKeyPath
Assert-SshPrivateKeyAcl $key|Out-Null
Write-Host 'Keep this terminal open and visit http://127.0.0.1:3000/dashboard. Dashboard username: waha.'
& ssh -N -L '127.0.0.1:3000:127.0.0.1:3000' -i $key -o BatchMode=yes -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes "ubuntu@$($net.address)"
if($LASTEXITCODE -ne 0){throw 'SSH port forwarding stopped or failed.'}
