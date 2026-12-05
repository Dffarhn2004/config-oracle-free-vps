#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Preflight','Provision','Deploy','Monitor','Report','Status','Resume','DryRun')]
    [string]$Mode = 'Preflight',
    [switch]$ConfirmProvisioning
)
$ErrorActionPreference = 'Stop'
$ProjectRoot = $PSScriptRoot
Import-Module (Join-Path $ProjectRoot 'modules\Common.psm1') -Force
Import-Module (Join-Path $ProjectRoot 'modules\Oracle.psm1') -Force
Import-Module (Join-Path $ProjectRoot 'modules\Safety.psm1') -Force
Import-Module (Join-Path $ProjectRoot 'modules\Discovery.psm1') -Force
Import-Module (Join-Path $ProjectRoot 'modules\Provisioning.psm1') -Force
Import-Module (Join-Path $ProjectRoot 'modules\Deployment.psm1') -Force
Import-Module (Join-Path $ProjectRoot 'modules\Monitoring.psm1') -Force
Import-Module (Join-Path $ProjectRoot 'modules\Reporting.psm1') -Force
$config = Get-ProjectConfig
switch ($Mode) {
    'Preflight' { Invoke-Preflight -Config $config; New-DiscoveryReport }
    'DryRun' { Invoke-CachedDryRun -Config $config }
    'Provision' { Invoke-Preflight -Config $config; Invoke-GuardedProvisioning -Config $config -Confirmed:$ConfirmProvisioning }
    'Deploy' { Invoke-WahaDeployment -Config $config }
    'Monitor' { Invoke-Monitoring -Config $config }
    'Report' { New-ProjectReports -Config $config }
    'Status' { Show-ProjectStatus -Config $config }
    'Resume' { Invoke-SafeResume -Config $config }
}
