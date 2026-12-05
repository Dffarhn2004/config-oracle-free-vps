 $script:ProjectRoot = Split-Path $PSScriptRoot -Parent
function Get-DiscoverySnapshot($Config) {
    $profile = Get-OciProfileValues
    $tenancy = $profile.tenancy
    $data = [ordered]@{
        generatedAt=(Get-Date).ToUniversalTime().ToString('o'); cliVersion=(Get-OciCliVersion); profile='DEFAULT'
        authenticated=$false; tenancyName=$null; homeRegion=$null; homeRegionKey=$null; regionSubscribed=$false
        availabilityDomain=$null; faultDomains=@(); vcnId=$null; publicSubnetId=$null
        liveInstanceCount=0; instanceInventoryVerified=$false; targetInstances=@(); activeProvisioningJobs=0; jobInventoryVerified=$false; legacyRetryRunning=$false
        a1Usage=[ordered]@{verified=$false;ocpus=0;memoryGB=0;instances=0}
        e2Usage=[ordered]@{verified=$false;instances=0}
        storage=[ordered]@{verified=$false;usedGB=0;limitGB=200;bootVolumes=0;blockVolumes=0}
        images=@(); imageEligible=$false; shapes=@(); capacityReportSupported=$true; capacityReportAuthorized=$false
        freeTierStatusVerified=$false; blockers=@(); apiErrors=[ordered]@{}
    }
    try {
        $tenInfo = Invoke-OciJson @('iam','tenancy','get','--tenancy-id',$tenancy)
        $data.authenticated=$true; $data.tenancyName=$tenInfo.data.name; $data.homeRegionKey=$tenInfo.data.'home-region-key'
    } catch {
        $detail=Get-SanitizedError ($_.Exception.Message+' '+$_)
        $data.blockers+=('Signed OCI API call failed: '+$detail)
        Save-JsonAtomic ([pscustomobject]$data) (Join-Path $script:ProjectRoot 'state\discovery.json')
        return [pscustomobject]$data
    }

    $regions=Invoke-OciJson @('iam','region','list') -Optional
    if ($regions.ok -ne $false) { $home=$regions.data | Where-Object key -eq $data.homeRegionKey | Select-Object -First 1; if ($home) { $data.homeRegion=$home.name } }

    $subscriptions=Invoke-OciJson @('iam','region-subscription','list','--tenancy-id',$tenancy,'--all') -Optional
    if ($subscriptions.ok -ne $false) {
        $data.regionSubscribed=@($subscriptions.data | Where-Object { $_.'region-name' -eq $Config.region -and $_.'status' -eq 'READY' }).Count -gt 0
    } else { $data.blockers+='Region subscription inventory could not be verified.' }
    $ads=Invoke-OciJson @('iam','availability-domain','list','--compartment-id',$tenancy) -Optional
    if ($ads.ok -ne $false -and $ads.data.Count) { $data.availabilityDomain=$ads.data[0].name }
    else { $data.blockers+='Availability Domain discovery failed.' }
    if ($data.availabilityDomain) {
        $fds=Invoke-OciJson @('iam','fault-domain','list','--compartment-id',$tenancy,'--availability-domain',$data.availabilityDomain) -Optional
        if ($fds.ok -ne $false) { $data.faultDomains=@($fds.data | ForEach-Object name) }
    }
    $vcns=Invoke-OciJson @('network','vcn','list','--compartment-id',$tenancy,'--all') -Optional
    if ($vcns.ok -ne $false) { $vcn=$vcns.data | Where-Object 'display-name' -eq $Config.vcnName | Select-Object -First 1; if ($vcn) { $data.vcnId=$vcn.id } }
    $subnets=Invoke-OciJson @('network','subnet','list','--compartment-id',$tenancy,'--all') -Optional
    if ($subnets.ok -ne $false) { $sub=$subnets.data | Where-Object { $_.'display-name' -eq $Config.publicSubnetName -and $_.'vcn-id' -eq $data.vcnId -and $_.'prohibit-public-ip-on-vnic' -eq $false } | Select-Object -First 1; if ($sub) { $data.publicSubnetId=$sub.id } }

    $instances=Invoke-OciJson @('compute','instance','list','--compartment-id',$tenancy,'--all') -Optional
    if ($instances.ok -ne $false) {
        $data.instanceInventoryVerified=$true
        $active=@($instances.data | Where-Object { $_.'lifecycle-state' -notin @('TERMINATED','TERMINATING') })
        $data.liveInstanceCount=$active.Count
        $data.targetInstances=@($active | Where-Object 'display-name' -eq $Config.instanceName | ForEach-Object { [pscustomobject]@{id=$_.id;shape=$_.shape;state=$_.'lifecycle-state';created=$_.'time-created'} })
        $data.a1Usage.verified=$true; $data.e2Usage.verified=$true
        foreach ($inst in $active) {
            if ($inst.shape -eq 'VM.Standard.A1.Flex') { $data.a1Usage.instances++; $data.a1Usage.ocpus += [double]$inst.'shape-config'.ocpus; $data.a1Usage.memoryGB += [double]$inst.'shape-config'.'memory-in-gbs' }
            elseif ($inst.shape -eq 'VM.Standard.E2.1.Micro') { $data.e2Usage.instances++ }
        }
    } else { $data.blockers+='Compute instance inventory could not be verified.'; $data.apiErrors.computeInstances=$instances.error }

    if ($data.availabilityDomain) {
        $boots=Invoke-OciJson @('bv','boot-volume','list','--compartment-id',$tenancy,'--availability-domain',$data.availabilityDomain,'--all') -Optional
        $blocks=Invoke-OciJson @('bv','volume','list','--compartment-id',$tenancy,'--availability-domain',$data.availabilityDomain,'--all') -Optional
        if ($boots.ok -ne $false -and $blocks.ok -ne $false) {
            $activeBoot=@($boots.data | Where-Object { $_.'lifecycle-state' -notin @('TERMINATED','TERMINATING') })
            $activeBlock=@($blocks.data | Where-Object { $_.'lifecycle-state' -notin @('TERMINATED','TERMINATING') })
            $data.storage.bootVolumes=$activeBoot.Count; $data.storage.blockVolumes=$activeBlock.Count
            $data.storage.usedGB=([double](($activeBoot | Measure-Object -Property 'size-in-gbs' -Sum).Sum)+[double](($activeBlock | Measure-Object -Property 'size-in-gbs' -Sum).Sum))
            $data.storage.verified=$true
        } else { $data.blockers+='Boot/block volume usage could not be fully verified.'; $data.apiErrors.bootVolumes=$boots.error; $data.apiErrors.blockVolumes=$blocks.error }
    }

    $stacks=Invoke-OciJson @('resource-manager','stack','list','--compartment-id',$tenancy,'--all') -Optional
    if ($stacks.ok -ne $false) {
        $data.jobInventoryVerified=$true
        $stack=$stacks.data | Where-Object 'display-name' -eq $Config.stackName | Select-Object -First 1
        if ($stack) { $jobList=Invoke-OciJson @('resource-manager','job','list','--stack-id',$stack.id,'--all') -Optional; if ($jobList.ok -ne $false) { $data.activeProvisioningJobs=@($jobList.data | Where-Object { $_.'lifecycle-state' -in @('ACCEPTED','IN_PROGRESS','CANCELING') }).Count } else {$data.jobInventoryVerified=$false} }
    } else { $data.blockers+='Resource Manager job inventory could not be verified.' }
    $data.legacyRetryRunning=Test-LegacyRetryProcess @(Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID })

    $data.sshPublicKeyFound=Test-Path (Join-Path $script:ProjectRoot $Config.sshPublicKeyPath)
    Assert-SshPrivateKeyAcl (Join-Path $script:ProjectRoot $Config.sshPrivateKeyPath) | Out-Null
    $candidateImages=@(); $candidateShapes=@()
    foreach ($shapeName in @('VM.Standard.A1.Flex','VM.Standard.E2.1.Micro')) {
        $img=Invoke-OciJson @('compute','image','list','--compartment-id',$tenancy,'--shape',$shapeName,'--operating-system','Canonical Ubuntu','--operating-system-version',$Config.ubuntuVersion,'--all') -Optional
        if ($img.ok -ne $false) { $candidateImages+=@($img.data | Where-Object { $_.'lifecycle-state' -eq 'AVAILABLE' } | ForEach-Object { [pscustomobject]@{id=$_.id;name=$_."display-name";shape=$shapeName;os=$_."operating-system";version=$_."operating-system-version";sizeGB=[math]::Ceiling([double]$_."size-in-mbs"/1024)} }) }
        $sh=Invoke-OciJson @('compute','shape','list','--compartment-id',$tenancy,'--availability-domain',$data.availabilityDomain,'--shape',$shapeName,'--all') -Optional
        if ($sh.ok -ne $false) { $candidateShapes+=@($sh.data | ForEach-Object { $shapeName=$_.shape; if(!$shapeName){$shapeName=$_.name}; [pscustomobject]@{name=$shapeName;ocpuOptions=$_."ocpu-options";memoryOptions=$_."memory-options";isFlexible=$_."is-flexible"} }) }
    }
    $data.images=$candidateImages; $data.shapes=$candidateShapes
    $data.imageEligible=(@($candidateImages | Where-Object { $_.os -eq 'Canonical Ubuntu' -and $_.version -eq $Config.ubuntuVersion }).Count -gt 0)
    $data.freeTierStatusVerified=($data.regionSubscribed -and $data.homeRegion -eq $Config.region -and $data.instanceInventoryVerified -and $data.a1Usage.verified -and $data.e2Usage.verified -and $data.storage.verified -and $data.imageEligible)
    $data.alwaysFreeEligibilityVerified=$data.freeTierStatusVerified
    if (!$data.freeTierStatusVerified) { $data.blockers+='Always Free eligibility cannot be confirmed from current home-region, usage, storage, and image discovery.' }
    if (!(Test-Path (Join-Path $script:ProjectRoot $Config.sshPrivateKeyPath))) { $data.blockers+='SSH private key file is missing.' }
    Save-JsonAtomic ([pscustomobject]$data) (Join-Path $script:ProjectRoot 'state\discovery.json')
    return [pscustomobject]$data
}
function Invoke-Preflight($Config) {
    Assert-ConfigInvariants $Config
    Assert-NoActiveLegacyProvisioning
    $d=Get-DiscoverySnapshot $Config
    $issues=Test-DiscoverySafety $d $Config
    $state=Get-State; $state.phase='Preflight'; $state.status=if($issues.Count){'BLOCKED'}else{'READY'}; $state.lastPreflightAt=(Get-Date).ToUniversalTime().ToString('o'); $state.blockers=$issues
    Set-State $state
    if ($issues.Count) { Write-ProjectLog ('Preflight blocked: '+($issues -join ' ')) 'WARN' } else { Write-ProjectLog 'Preflight passed.' }
    return $d
}
Export-ModuleMember -Function *
