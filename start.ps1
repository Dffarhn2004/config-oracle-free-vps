#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Preflight','Provision','Deploy','Monitor','Report','Status','Resume','DryRun')]
    [string]$Mode = 'Preflight',
    [switch]$ConfirmProvisioning,
    [switch]$ConfirmFreeTier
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
# Serialize workflow mutations, not just LaunchInstance. Status remains read-only.
$workflowMutex=[Threading.Mutex]::new($false,'Local\MibebiOracleWorkflowV2')
$workflowHeld=$false
try{
    if($Mode -ne 'Status'){
        try{$workflowHeld=$workflowMutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$workflowHeld=$true}
        if(!$workflowHeld){throw 'Another Mibebi workflow is active. Use Status or scripts\stop.ps1.'}
    }
# A local attestation is not an OCI API result. It records the operator's
# current Console verification and expires after the configured interval.
if($ConfirmFreeTier){
    if($Mode -notin @('Preflight','Provision','Resume')){throw 'ConfirmFreeTier is only valid for Preflight, Provision, or Resume.'}
    $p=Get-OciProfileValues
    Save-JsonAtomic ([pscustomobject]@{plan='Free Tier';tenancy=$p.tenancy;region=$config.region;confirmedAt=(Get-Date).ToUniversalTime().ToString('o');source='Operator verified Console account plan and approved Always Free shapes'}) (Join-Path $ProjectRoot 'state\free-tier-confirmation.json')
}
$state=Get-State
if($Mode -in @('Preflight','DryRun','Deploy','Monitor') -and $state.nextAllowedRequestAt -and [datetime]::Parse($state.nextAllowedRequestAt).ToUniversalTime() -gt (Get-Date).ToUniversalTime()){
    throw "OCI cooldown active until $($state.nextAllowedRequestAt). Use Status or Report locally."
}
switch ($Mode) {
    'Preflight' { Invoke-Preflight -Config $config | Out-Null; New-DiscoveryReport }
    'DryRun' { Invoke-CachedDryRun -Config $config }
    'Provision' { Invoke-GuardedProvisioning -Config $config -Confirmed:$ConfirmProvisioning }
    'Deploy' { Invoke-WahaDeployment -Config $config }
    'Monitor' { Invoke-Monitoring -Config $config }
    'Report' { New-ProjectReports -Config $config }
    'Status' { Show-ProjectStatus -Config $config }
    'Resume' {
        if($state.instanceId){
            if($state.deploymentStatus -ne 'DEPLOYED_HEALTHY'){Invoke-WahaDeployment -Config $config}
            else{Invoke-Monitoring -Config $config}
        }elseif($ConfirmProvisioning){Invoke-GuardedProvisioning -Config $config -Confirmed}
        else{throw 'Use -Mode Resume -ConfirmProvisioning to resume authorized provisioning; no launch submitted.'}
    }
}
}finally{
    if($workflowHeld){$workflowMutex.ReleaseMutex()}
    $workflowMutex.Dispose()
}
