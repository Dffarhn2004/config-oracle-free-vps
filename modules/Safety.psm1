 $script:ProjectRoot = Split-Path $PSScriptRoot -Parent
function Assert-NoActiveLegacyProvisioning {
    $processes = @(Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID })
    if (Test-LegacyRetryProcess $processes) { throw 'Legacy V1 retry process is active. Stop; do not start direct provisioning concurrently.' }
}
function Test-LegacyRetryProcess($Processes) {
    $pattern='(?i)(?:powershell|pwsh)(?:\.exe)?\s+.*(?:-file\s+|&\s*)["'']?[^\s"'']*mibebi-retry\.ps1'
    return @($Processes | Where-Object { $_.CommandLine -match $pattern -or ($_.CommandLine -match '(?i)mibebi-retry\.ps1' -and $_.Name -match '(?i)^(powershell|pwsh)\.exe
}
function Assert-NoProvisioningLock {
    $lock = Join-Path $script:ProjectRoot 'state\provisioning.lock'
    if (Test-Path $lock) {
        $obj = Get-Content $lock -Raw | ConvertFrom-Json
        $proc = Get-Process -Id ([int]$obj.processId) -ErrorAction SilentlyContinue
        if ($proc) { throw 'Another local provisioning process appears active.' }
        throw 'A stale provisioning lock exists. Review OCI state before removing it manually.'
    }
}
function Assert-AlwaysFreeCandidate($Candidate, $Discovery, $Config) {
    if (!$Discovery.freeTierStatusVerified -or !$Discovery.imageEligible) { throw 'Always Free resource/image eligibility is unverified; refusing launch.' }
    if (!$Discovery.storage.verified -or ([double]$Discovery.storage.usedGB + [double]$Config.bootVolumeSizeGB) -gt 200) { throw 'Block volume eligibility or remaining quota is unverified/exhausted.' }
    if($Config.bootVolumeVPUsPerGB -and $Config.bootVolumeVPUsPerGB -ne 10){throw 'Unapproved volume performance.'}
    if ($Candidate.shape -eq 'VM.Standard.A1.Flex') {
        if (!$Discovery.a1Usage.verified) { throw 'A1 usage is unverified; refusing launch.' }
        if (([double]$Discovery.a1Usage.ocpus + [double]$Candidate.ocpus) -gt 2 -or ([double]$Discovery.a1Usage.memoryGB + [double]$Candidate.memoryGB) -gt 12) { throw 'A1 candidate exceeds Always Free account entitlement.' }
    } elseif ($Candidate.shape -eq 'VM.Standard.E2.1.Micro') {
        if (!$Discovery.e2Usage.verified -or [int]$Discovery.e2Usage.instances -ge 2) { throw 'E2 Micro eligibility or remaining quota could not be verified.' }
    } else { throw 'Candidate shape is outside the Always Free allowlist.' }
}
function Test-DiscoverySafety($Discovery, $Config) {
    $issues = [Collections.Generic.List[string]]::new()
    foreach($issue in @($Discovery.blockers)){if($issue){$issues.Add([string]$issue)}}
    if (!$Discovery.authenticated) { $issues.Add('OCI authentication failed.') }
    if ($Discovery.homeRegion -ne $Config.region) { $issues.Add('Configured region does not match tenancy home region.') }
    if (!$Discovery.instanceInventoryVerified) { $issues.Add('Compute instance inventory is unverified; existing instances and target duplication cannot be ruled out.') }
    if (!$Discovery.jobInventoryVerified) { $issues.Add('Provisioning job inventory is unverified; an active job cannot be ruled out.') }
    if ($Discovery.targetInstances.Count -gt 0) { $issues.Add('A target instance already exists; no duplicate launch will be submitted.') }
    if ($Discovery.activeProvisioningJobs -gt 0) { $issues.Add('An active Resource Manager provisioning job exists.') }
    if ($Discovery.legacyRetryRunning) { $issues.Add('A V1 retry process is active.') }
    if (!$Discovery.vcnId -or !$Discovery.publicSubnetId) { $issues.Add('Existing VCN or public subnet was not verified.') }
    if (!$Discovery.availabilityDomain) { $issues.Add('No availability domain was discovered.') }
    if (!$Discovery.sshPublicKeyFound) { $issues.Add('SSH public key is missing.') }
    if (!$Discovery.freeTierStatusVerified) { $issues.Add('Account Free Tier status could not be reliably verified.') }
    return ,$issues.ToArray()
}
Export-ModuleMember -Function *
) }).Count -gt 0
}
function Assert-NoProvisioningLock {
    $lock = Join-Path $script:ProjectRoot 'state\provisioning.lock'
    if (Test-Path $lock) {
        $obj = Get-Content $lock -Raw | ConvertFrom-Json
        $proc = Get-Process -Id ([int]$obj.processId) -ErrorAction SilentlyContinue
        if ($proc) { throw 'Another local provisioning process appears active.' }
        throw 'A stale provisioning lock exists. Review OCI state before removing it manually.'
    }
}
function Assert-AlwaysFreeCandidate($Candidate, $Discovery, $Config) {
    if (!$Discovery.freeTierStatusVerified -or !$Discovery.imageEligible) { throw 'Always Free resource/image eligibility is unverified; refusing launch.' }
    if (!$Discovery.storage.verified -or ([double]$Discovery.storage.usedGB + [double]$Config.bootVolumeSizeGB) -gt 200) { throw 'Block volume eligibility or remaining quota is unverified/exhausted.' }
    if($Config.bootVolumeVPUsPerGB -and $Config.bootVolumeVPUsPerGB -ne 10){throw 'Unapproved volume performance.'}
    if ($Candidate.shape -eq 'VM.Standard.A1.Flex') {
        if (!$Discovery.a1Usage.verified) { throw 'A1 usage is unverified; refusing launch.' }
        if (([double]$Discovery.a1Usage.ocpus + [double]$Candidate.ocpus) -gt 2 -or ([double]$Discovery.a1Usage.memoryGB + [double]$Candidate.memoryGB) -gt 12) { throw 'A1 candidate exceeds Always Free account entitlement.' }
    } elseif ($Candidate.shape -eq 'VM.Standard.E2.1.Micro') {
        if (!$Discovery.e2Usage.verified -or [int]$Discovery.e2Usage.instances -ge 2) { throw 'E2 Micro eligibility or remaining quota could not be verified.' }
    } else { throw 'Candidate shape is outside the Always Free allowlist.' }
}
function Test-DiscoverySafety($Discovery, $Config) {
    $issues = [Collections.Generic.List[string]]::new()
    foreach($issue in @($Discovery.blockers)){if($issue){$issues.Add([string]$issue)}}
    if (!$Discovery.authenticated) { $issues.Add('OCI authentication failed.') }
    if ($Discovery.homeRegion -ne $Config.region) { $issues.Add('Configured region does not match tenancy home region.') }
    if (!$Discovery.instanceInventoryVerified) { $issues.Add('Compute instance inventory is unverified; existing instances and target duplication cannot be ruled out.') }
    if (!$Discovery.jobInventoryVerified) { $issues.Add('Provisioning job inventory is unverified; an active job cannot be ruled out.') }
    if ($Discovery.targetInstances.Count -gt 0) { $issues.Add('A target instance already exists; no duplicate launch will be submitted.') }
    if ($Discovery.activeProvisioningJobs -gt 0) { $issues.Add('An active Resource Manager provisioning job exists.') }
    if ($Discovery.legacyRetryRunning) { $issues.Add('A V1 retry process is active.') }
    if (!$Discovery.vcnId -or !$Discovery.publicSubnetId) { $issues.Add('Existing VCN or public subnet was not verified.') }
    if (!$Discovery.availabilityDomain) { $issues.Add('No availability domain was discovered.') }
    if (!$Discovery.sshPublicKeyFound) { $issues.Add('SSH public key is missing.') }
    if (!$Discovery.freeTierStatusVerified) { $issues.Add('Account Free Tier status could not be reliably verified.') }
    return ,$issues.ToArray()
}
Export-ModuleMember -Function *
