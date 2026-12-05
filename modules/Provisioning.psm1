$script:ProjectRoot = Split-Path $PSScriptRoot -Parent
function Get-ProvisionMatrix {
    @(
        [pscustomobject]@{shape='VM.Standard.A1.Flex';ocpus=2;memoryGB=4;architecture='ARM64'},
        [pscustomobject]@{shape='VM.Standard.A1.Flex';ocpus=1;memoryGB=4;architecture='ARM64'},
        [pscustomobject]@{shape='VM.Standard.A1.Flex';ocpus=1;memoryGB=2;architecture='ARM64'},
        [pscustomobject]@{shape='VM.Standard.A1.Flex';ocpus=1;memoryGB=1;architecture='ARM64'},
        [pscustomobject]@{shape='VM.Standard.E2.1.Micro';ocpus=0.125;memoryGB=1;architecture='AMD64'}
    )
}
function Test-PrimaryCapacityExhausted($Attempts,[int]$CandidateCount) {
    $list=@($Attempts)
    return ($list.Count -eq $CandidateCount -and @($list | Where-Object { $_.httpCode -ne 500 }).Count -eq 0)
}
function Test-ProvisioningAttemptLimit([int]$AttemptCount,[int]$Maximum) { return $AttemptCount -ge $Maximum }
function Test-InstanceAlreadyExists($Discovery) { return @($Discovery.targetInstances).Count -gt 0 }
function Get-RetryAfterMinutes([string]$Message) {
    if($Message -match '(?i)retry-after\s*[:=]\s*(\d+)'){return [math]::Ceiling([double]$Matches[1]/60)}
    if($Message -match '(?i)retry-after\s*[:=]\s*(.+) {
        $when=[datetime]::MinValue
        if([datetime]::TryParse($Matches[1],[ref]$when)){return [math]::Max(0,[math]::Ceiling(($when.ToUniversalTime()-(Get-Date).ToUniversalTime()).TotalMinutes))}
    }
    return 0
}
function Show-ProvisioningDryRun($Config) {
    Write-Host 'DRY RUN — no OCI create/update/delete operation will be called.'
    $state=Get-State
    Write-Host "Latest preflight status: $($state.status); last checked: $($state.lastPreflightAt)"
    Get-ProvisionMatrix | Format-Table shape,ocpus,memoryGB,architecture
    Write-Host "Region: $($Config.region); boot volume: $($Config.bootVolumeSizeGB) GB; target: $($Config.instanceName)"
}
function Invoke-CachedDryRun($Config) {
    $snapshotPath=Join-Path $script:ProjectRoot 'state\discovery.json'
    $useCache=$false
    if(Test-Path $snapshotPath) {
        $snapshot=Get-Content $snapshotPath -Raw|ConvertFrom-Json
        $age=(Get-Date).ToUniversalTime()-[datetime]::Parse($snapshot.generatedAt)
        $useCache=$age.TotalMinutes -lt 60
    }
    if(!$useCache){Invoke-Preflight $Config|Out-Null}
    else{Write-Host "Using safe read-only discovery snapshot from $($snapshot.generatedAt)."}
    Show-ProvisioningDryRun $Config
}
function Test-ShapeConfiguration($Candidate,$Discovery) {
    if ($Candidate.shape -eq 'VM.Standard.E2.1.Micro') { return (@($Discovery.shapes | Where-Object name -eq $Candidate.shape).Count -gt 0 -and $Candidate.ocpus -eq 0.125 -and $Candidate.memoryGB -eq 1) }
    $s=$Discovery.shapes | Where-Object name -eq $Candidate.shape | Select-Object -First 1
    if (!$s -or !$s.ocpuOptions -or !$s.memoryOptions) { return $false }
    $cpu=$s.ocpuOptions; $mem=$s.memoryOptions
    $cpuMin=[double]$cpu.min; $cpuMax=[double]$cpu.max
    $memMin=$mem.min; if($null -eq $memMin){$memMin=$mem.'min-in-g-bs'}; if($null -eq $memMin){$memMin=$mem.'min-in-gbs'}
    $memMax=$mem.max; if($null -eq $memMax){$memMax=$mem.'max-in-g-bs'}; if($null -eq $memMax){$memMax=$mem.'max-in-gbs'}; if($null -eq $memMin -or $null -eq $memMax){return $false}
    $minPerCpu=$mem.'min-per-ocpu-in-gbs'; $maxPerCpu=$mem.'max-per-ocpu-in-gbs'
    $cpuOK=([double]$Candidate.ocpus -ge $cpuMin -and [double]$Candidate.ocpus -le $cpuMax)
    $maxAllowed=[double]$memMax; if($maxPerCpu){$maxAllowed=[math]::Min($maxAllowed,[double]$Candidate.ocpus*[double]$maxPerCpu)}
    $minAllowed=[double]$memMin; if($minPerCpu){$minAllowed=[math]::Max($minAllowed,[double]$Candidate.ocpus*[double]$minPerCpu)}
    $memOK=([double]$Candidate.memoryGB -ge $minAllowed -and [double]$Candidate.memoryGB -le $maxAllowed)
    if ($cpu.increment -and [double]$cpu.increment -gt 0) { $cpuOK=$cpuOK -and ([math]::Abs((([double]$Candidate.ocpus-[double]$cpu.min)/[double]$cpu.increment)-[math]::Round(([double]$Candidate.ocpus-[double]$cpu.min)/[double]$cpu.increment)) -lt 0.0001) }
    if ($mem.increment -and [double]$mem.increment -gt 0) { $memOK=$memOK -and ([math]::Abs((([double]$Candidate.memoryGB-[double]$mem.min)/[double]$mem.increment)-[math]::Round(([double]$Candidate.memoryGB-[double]$mem.min)/[double]$mem.increment)) -lt 0.0001) }
    return ($cpuOK -and $memOK)
}
function Get-CandidateImage($Candidate,$Discovery,$Config) {
    return $Discovery.images | Where-Object { $_.shape -eq $Candidate.shape -and $_.os -eq 'Canonical Ubuntu' -and $_.version -eq $Config.ubuntuVersion -and $_.sizeGB -le $Config.bootVolumeSizeGB } | Select-Object -First 1
}
function Invoke-CapacityReport($Config,$Discovery,$State,$Profile) {
    if($State.capacityReport -and $State.capacityReport.createdAt) {
        $created=[datetime]::Parse($State.capacityReport.createdAt)
        if((Get-Date).ToUniversalTime().Subtract($created).TotalMinutes -lt 15){return $State.capacityReport}
    }
    $requestItems=@()
    foreach($candidate in Get-ProvisionMatrix) {
        if($candidate.shape -eq 'VM.Standard.A1.Flex') {
            $requestItems+=@(@{instanceShape=$candidate.shape;instanceShapeConfig=@{ocpus=$candidate.ocpus;memoryInGBs=$candidate.memoryGB}})
        } else { $requestItems+=@(@{instanceShape=$candidate.shape}) }
    }
    $requestPath=Join-Path $script:ProjectRoot 'state\capacity-report-request.json'
    Save-JsonAtomic $requestItems $requestPath
    try {
        $response=Invoke-OciJson @('compute','compute-capacity-report','create','--availability-domain',$Discovery.availabilityDomain,'--compartment-id',$Profile.tenancy,'--shape-availabilities',('file://'+$requestPath))
        $report=[pscustomobject]@{authorized=$true;createdAt=(Get-Date).ToUniversalTime().ToString('o');shapeAvailabilities=$response.data.'shape-availabilities';reportTime=$response.data.'time-created';status='AVAILABLE'}
        $State.capacityReport=$report;Set-State $State;Write-ProjectLog 'OCI Compute Capacity Report retrieved before launch.';return $report
    } catch {
        $err=Get-SanitizedError $_.Exception.Message
        $code=Classify-OciResponse 0 $err
        if($code -eq 'RATE_LIMIT') {
            $wait=[math]::Max(60,(Get-RetryAfterMinutes $err));$State.nextAllowedRequestAt=(Get-Date).ToUniversalTime().AddMinutes($wait).ToString('o');$State.rateLimitBackoffMinutes=$wait;Set-State $State
            throw "Capacity report API was rate limited; cooldown persisted until $($State.nextAllowedRequestAt)."
        }
        $report=[pscustomobject]@{authorized=$false;createdAt=(Get-Date).ToUniversalTime().ToString('o');shapeAvailabilities=@();status='UNAVAILABLE';error=$err}
        $State.capacityReport=$report;Set-State $State;Write-ProjectLog ('Capacity Report was not authorized/available; continuing with conservative launch checks. '+$err) 'WARN';return $report
    }
}
function Test-CapacityReportAllows($Candidate,$CapacityReport) {
    if(!$CapacityReport -or !$CapacityReport.authorized -or !$CapacityReport.shapeAvailabilities){return $true}
    $items=@($CapacityReport.shapeAvailabilities | Where-Object { $_.'instance-shape' -eq $Candidate.shape })
    if($Candidate.shape -eq 'VM.Standard.A1.Flex') {
        $items=@($items | Where-Object { [double]$_.'instance-shape-config'.ocpus -eq [double]$Candidate.ocpus -and [double]$_.'instance-shape-config'.'memory-in-gbs' -eq [double]$Candidate.memoryGB })
    }
    if(!$items.Count){return $true}
    foreach($item in $items) { if($item.'availability-status' -eq 'AVAILABLE' -and $null -ne $item.'available-count' -and [int]$item.'available-count' -gt 0){return $true} }
    return !(@($items | Where-Object { $_.'availability-status' -eq 'OUT_OF_HOST_CAPACITY' -or ([int]$_.'available-count' -eq 0) }).Count -gt 0)
}
function Write-ProvisionAttempt($State,$Attempt) {
    $State.attempts=@($State.attempts)+@($Attempt)
    Set-State $State
    $csv=Join-Path $script:ProjectRoot 'reports\02-provisioning-attempts.csv'
    if (!(Test-Path $csv)) { 'attempt,datetime,region,availability_domain,fault_domain,shape,ocpu,ram_gb,boot_volume_gb,duration_seconds,http_code,error_message,result,retry_decision,next_allowed_retry' | Set-Content -LiteralPath $csv -Encoding utf8 }
    $row=[pscustomobject]@{attempt=$Attempt.attempt;datetime=$Attempt.startedAt;region=$Attempt.region;availability_domain=$Attempt.availabilityDomain;fault_domain=$Attempt.faultDomain;shape=$Attempt.shape;ocpu=$Attempt.ocpus;ram_gb=$Attempt.memoryGB;boot_volume_gb=$Attempt.bootVolumeGB;duration_seconds=$Attempt.durationSeconds;http_code=$Attempt.httpCode;error_message=$Attempt.error;result=$Attempt.result;retry_decision=$Attempt.retryDecision;next_allowed_retry=$Attempt.nextAllowedAt}
    $row | Export-Csv -LiteralPath $csv -Append -NoTypeInformation -Encoding utf8
}
function Initialize-ProvisionState($State) {
    $defaults=@{candidateCursor=0;candidateOutcomes=@();pendingLaunch=$null;consecutiveRateLimits=0;launchRequests=0;matrixVersion=2}
    foreach($key in $defaults.Keys){if(!$State.PSObject.Properties[$key]){$State | Add-Member -NotePropertyName $key -NotePropertyValue $defaults[$key]}}
    if($State.launchRequests -lt @($State.attempts).Count){$State.launchRequests=@($State.attempts).Count}
    return $State
}
function Get-CandidateQueue($Discovery) {
    $queue=@()
    foreach($fd in (@('AUTO')+@($Discovery.faultDomains | Sort-Object -Unique))){
        foreach($c in Get-ProvisionMatrix){
            $queue+=[pscustomobject]@{shape=$c.shape;ocpus=$c.ocpus;memoryGB=$c.memoryGB;architecture=$c.architecture;faultDomain=$fd;key=("$fd|"+$c.shape+'|'+$c.ocpus+'|'+$c.memoryGB)}
        }
    }
    return $queue
}
function Set-ProvisionCooldown($State,[int]$Minutes) {
    $State.nextAllowedRequestAt=(Get-Date).ToUniversalTime().AddMinutes($Minutes).ToString('o')
    Set-State $State
}
function Wait-ProvisionCooldown($State) {
    if(!$State.nextAllowedRequestAt){return}
    $until=[datetime]::Parse($State.nextAllowedRequestAt).ToUniversalTime()
    while((Get-Date).ToUniversalTime() -lt $until){
        if(Test-Path (Join-Path $script:ProjectRoot 'state\stop.request')){throw 'Stop marker present; provisioning paused.'}
        $remaining=[math]::Ceiling(($until-(Get-Date).ToUniversalTime()).TotalSeconds)
        Write-ProjectLog "Cooldown active until $($State.nextAllowedRequestAt); Ctrl+C safely pauses this run."
        Start-Sleep -Seconds ([int][math]::Min(60,[math]::Max(1,$remaining)))
    }
    $State.nextAllowedRequestAt=$null;Set-State $State
}
function Add-CandidateOutcome($State,$Candidate,[string]$Result,[string]$Reason) {
    $State.candidateOutcomes=@($State.candidateOutcomes)+@([pscustomobject]@{key=$Candidate.key;result=$Result;reason=$Reason;at=(Get-Date).ToUniversalTime().ToString('o')})
    $State.candidateCursor++;Set-State $State
}
function Invoke-GuardedProvisioning($Config,[switch]$Confirmed) {
    if(!$Confirmed){throw 'Use -Mode Provision -ConfirmProvisioning or -Mode Resume -ConfirmProvisioning.'}
    Assert-ConfigInvariants $Config
    if(!$Config.enableLiveProvisioning){throw 'Live provisioning disabled.'}
    Assert-NoActiveLegacyProvisioning
    $mutex=[Threading.Mutex]::new($false,'Local\MibebiOracleProvisionV2')
    $held=$false
    try {
        try{$held=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$held=$true}
        if(!$held){throw 'Another provisioning worker holds the local mutex.'}
        $state=Initialize-ProvisionState (Get-State)
        while($true){
            if($state.stopRequested -or (Test-Path (Join-Path $script:ProjectRoot 'state\stop.request'))){Write-ProjectLog 'Stop requested. No further launch.';return}
            Wait-ProvisionCooldown $state
            if(Test-Path (Join-Path $script:ProjectRoot 'state\stop.request')){return}
            Assert-NoActiveLegacyProvisioning
            $d=Get-DiscoverySnapshot $Config
            if(!$d.instanceInventoryVerified -or !$d.jobInventoryVerified){
                $state.status='BLOCKED';Set-State $state
                throw 'Instance/job inventory is unverified. No launch submitted.'
            }
            if(@($d.targetInstances).Count -gt 0){
                if(@($d.targetInstances).Count -ne 1){throw 'Multiple target instances exist. Manual review required.'}
                $target=$d.targetInstances[0]
                if($state.instanceId -and $state.instanceId -ne $target.id){throw 'Recorded instance differs from discovered target.'}
                # Only adopt an explicitly recorded successful request or its matching intent tag.
                if(!$state.instanceId -and (!$state.pendingLaunch -or $target.requestIntent -ne $state.pendingLaunch.token)){
                    $state.status='EXISTING_TARGET_REVIEW';Set-State $state
                    throw 'Existing target is not proven to belong to this workflow. Review manually; no duplicate launch.'
                }
                $state.instanceId=$target.id;$state.pendingLaunch=$null;$state.status='PROVISIONED';$state.phase='Provision';Set-State $state
                Write-ProjectLog 'Existing project VPS reconciled; provisioning stops.';return
            }
            if($state.instanceId){throw 'Previously recorded instance not found. No replacement will be launched automatically.'}
            if($state.pendingLaunch){
                $state.status='UNCERTAIN';Set-State $state
                throw 'Unresolved launch intent persists. No automatic replay: inspect OCI instance/work request history before clearing it.'
            }
            $issues=Test-DiscoverySafety $d $Config
            if($issues.Count){$state.status='BLOCKED';$state.blockers=$issues;Set-State $state;throw ('Preflight blocked: '+($issues -join ' '))}
            if(Test-ProvisioningAttemptLimit $state.launchRequests $Config.maxTotalLaunchAttempts){
                $state.status='ATTEMPT_LIMIT';Set-State $state;return
            }
            if($state.consecutiveRateLimits -ge $Config.maxConsecutiveRateLimits){$state.status='RATE_LIMIT_STOP';Set-State $state;return}
            $queue=@(Get-CandidateQueue $d)
            if($state.candidateCursor -ge $queue.Count){$state.status='MATRIX_EXHAUSTED';Set-State $state;Write-ProjectLog 'All approved candidates processed.';return}
            $candidate=$queue[$state.candidateCursor]
            if(@($state.candidateOutcomes | Where-Object key -eq $candidate.key).Count -gt 0){$state.candidateCursor++;Set-State $state;continue}
            try{Assert-AlwaysFreeCandidate $candidate $d $Config}catch{Add-CandidateOutcome $state $candidate 'SKIPPED' $_.Exception.Message;continue}
            if(!(Test-ShapeConfiguration $candidate $d)){Add-CandidateOutcome $state $candidate 'SKIPPED' 'Unsupported shape configuration';continue}
            $image=Get-CandidateImage $candidate $d $Config
            if(!$image){Add-CandidateOutcome $state $candidate 'SKIPPED' 'No compatible Ubuntu image';continue}
            $profile=Get-OciProfileValues
            # Capacity report is advisory only, limited to AUTO round. A regional
            # negative result must not suppress independently selected fault domains.
            if($candidate.faultDomain -eq 'AUTO'){
                $capacity=Invoke-CapacityReport $Config $d $state $profile
                if(!(Test-CapacityReportAllows $candidate $capacity)){
                    Add-CandidateOutcome $state $candidate 'UNAVAILABLE' 'Capacity report indicated unavailable';continue
                }
            }
            if(Test-Path (Join-Path $script:ProjectRoot 'state\stop.request')){return}
            $publicKey=Get-Content -LiteralPath (Join-Path $script:ProjectRoot $Config.sshPublicKeyPath) -Raw
            if($publicKey -notmatch '^(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp\d+)\s+'){throw 'SSH public key format is invalid.'}
            $token=[guid]::NewGuid().ToString('N')
            # CLI request identifiers are correlation IDs, not server-side idempotency tokens.
            # Persist intent before the request; never replay ambiguous requests automatically.
            $spec=@{availabilityDomain=$d.availabilityDomain;compartmentId=$profile.tenancy;displayName=$Config.instanceName;shape=$candidate.shape;sourceDetails=@{sourceType='image';imageId=$image.id;bootVolumeSizeInGBs=$Config.bootVolumeSizeGB;bootVolumeVpusPerGB=$Config.bootVolumeVPUsPerGB};subnetId=$d.publicSubnetId;assignPublicIp=$true;metadata=@{ssh_authorized_keys=$publicKey.Trim()};freeformTags=@{mibebiRequestIntent=$token};isPvEncryptionInTransitEnabled=$true}
            if($candidate.faultDomain -ne 'AUTO'){$spec.faultDomain=$candidate.faultDomain}
            if($candidate.shape -eq 'VM.Standard.A1.Flex'){$spec.shapeConfig=@{ocpus=$candidate.ocpus;memoryInGBs=$candidate.memoryGB}}
            $req=Join-Path $script:ProjectRoot 'state\launch-request.json'
            Save-JsonAtomic $spec $req
            $start=Get-Date
            $state.launchRequests++
            $state.pendingLaunch=[pscustomobject]@{token=$token;candidateKey=$candidate.key;submittedAt=$start.ToUniversalTime().ToString('o')}
            $state.status='LAUNCH_INTENT';$state.phase='Provision';Set-State $state
            Write-ProjectLog "Launch $($state.launchRequests): $($candidate.key)"
            $response=$null;$err=$null;$classification='UNEXPECTED';$http=$null
            try{
                $response=Invoke-OciJson @('compute','instance','launch','--from-json',('file://'+$req),'--opc-client-request-id',$token)
                if(!$response.data.id){throw 'Launch response missing instance ID; outcome uncertain.'}
                $classification='SUCCESS'
            }catch{
                $err=Get-SanitizedError $_.Exception.Message
                if($err -match '(?i)"status"\s*:\s*(\d{3})'){$http=[int]$Matches[1]}
                $classification=Classify-OciResponse ([int]$http) $err
            }
            $a=[pscustomobject]@{attempt=$state.launchRequests;startedAt=$start.ToUniversalTime().ToString('o');region=$Config.region;availabilityDomain=$d.availabilityDomain;faultDomain=$candidate.faultDomain;shape=$candidate.shape;ocpus=$candidate.ocpus;memoryGB=$candidate.memoryGB;bootVolumeGB=$Config.bootVolumeSizeGB;durationSeconds=[math]::Round(((Get-Date)-$start).TotalSeconds,1);httpCode=$http;error=$err;result='FAILED';retryDecision='STOP';nextAllowedAt=$null}
            switch($classification){
                'SUCCESS' {
                    $state.instanceId=$response.data.id;$state.pendingLaunch=$null;$state.status='PROVISIONED';$state.consecutiveRateLimits=0
                    $a.result='SUCCEEDED';$a.retryDecision='STOP_AFTER_ONE_SUCCESS';Write-ProvisionAttempt $state $a
                    Add-CandidateOutcome $state $candidate 'SUCCEEDED' 'Launch accepted';return
                }
                'CAPACITY' {
                    $state.pendingLaunch=$null;$state.consecutiveRateLimits=0;$state.rateLimitBackoffMinutes=0
                    Set-ProvisionCooldown $state $Config.retryIntervalMinutes
                    $a.httpCode=500;$a.retryDecision='NEXT_AFTER_COOLDOWN';$a.nextAllowedAt=$state.nextAllowedRequestAt
                    Write-ProvisionAttempt $state $a;Add-CandidateOutcome $state $candidate 'CAPACITY' $err
                }
                'RATE_LIMIT' {
                    $state.pendingLaunch=$null;$state.consecutiveRateLimits++
                    $base=[math]::Min($Config.maxRateLimitBackoffMinutes,[math]::Max(60,60*[math]::Pow(2,$state.consecutiveRateLimits-1)))
                    $wait=[int][math]::Max(($base+(Get-Random -Minimum 0 -Maximum 6)),(Get-RetryAfterMinutes $err))
                    $state.rateLimitBackoffMinutes=$wait;Set-ProvisionCooldown $state $wait
                    $a.httpCode=429;$a.retryDecision='SAME_CANDIDATE_AFTER_COOLDOWN';$a.nextAllowedAt=$state.nextAllowedRequestAt;Write-ProvisionAttempt $state $a
                    if($state.consecutiveRateLimits -ge $Config.maxConsecutiveRateLimits){$state.status='RATE_LIMIT_STOP';Set-State $state;return}
                }
                default {
                    $state.status='UNCERTAIN_OR_BLOCKED';$a.result='UNCERTAIN';$a.retryDecision='RECONCILE_NO_REPLAY';Write-ProvisionAttempt $state $a
                    throw "Launch stopped ($classification). Inspect OCI before any further launch: $err"
                }
            }
        }
    }finally{
        if($held){$mutex.ReleaseMutex()}
        $mutex.Dispose()
    }
}
Export-ModuleMember -Function *
) {
        $when=[datetime]::MinValue
        if([datetime]::TryParse($Matches[1],[ref]$when)){return [math]::Max(0,[math]::Ceiling(($when.ToUniversalTime()-(Get-Date).ToUniversalTime()).TotalMinutes))}
    }
    return 0
}
function Show-ProvisioningDryRun($Config) {
    Write-Host 'DRY RUN — no OCI create/update/delete operation will be called.'
    $state=Get-State
    Write-Host "Latest preflight status: $($state.status); last checked: $($state.lastPreflightAt)"
    Get-ProvisionMatrix | Format-Table shape,ocpus,memoryGB,architecture
    Write-Host "Region: $($Config.region); boot volume: $($Config.bootVolumeSizeGB) GB; target: $($Config.instanceName)"
}
function Invoke-CachedDryRun($Config) {
    $snapshotPath=Join-Path $script:ProjectRoot 'state\discovery.json'
    $useCache=$false
    if(Test-Path $snapshotPath) {
        $snapshot=Get-Content $snapshotPath -Raw|ConvertFrom-Json
        $age=(Get-Date).ToUniversalTime()-[datetime]::Parse($snapshot.generatedAt)
        $useCache=$age.TotalMinutes -lt 60
    }
    if(!$useCache){Invoke-Preflight $Config|Out-Null}
    else{Write-Host "Using safe read-only discovery snapshot from $($snapshot.generatedAt)."}
    Show-ProvisioningDryRun $Config
}
function Test-ShapeConfiguration($Candidate,$Discovery) {
    if ($Candidate.shape -eq 'VM.Standard.E2.1.Micro') { return $Candidate.ocpus -eq 0.125 -and $Candidate.memoryGB -eq 1 }
    $s=$Discovery.shapes | Where-Object name -eq $Candidate.shape | Select-Object -First 1
    if (!$s -or !$s.ocpuOptions -or !$s.memoryOptions) { return $false }
    $cpu=$s.ocpuOptions; $mem=$s.memoryOptions
    $cpuMin=[double]$cpu.min; $cpuMax=[double]$cpu.max
    $memMin=$mem.min; if($null -eq $memMin){$memMin=$mem.'min-in-g-bs'}
    $memMax=$mem.max; if($null -eq $memMax){$memMax=$mem.'max-in-g-bs'}
    $minPerCpu=$mem.'min-per-ocpu-in-gbs'; $maxPerCpu=$mem.'max-per-ocpu-in-gbs'
    $cpuOK=([double]$Candidate.ocpus -ge $cpuMin -and [double]$Candidate.ocpus -le $cpuMax)
    $maxAllowed=[double]$memMax; if($maxPerCpu){$maxAllowed=[math]::Min($maxAllowed,[double]$Candidate.ocpus*[double]$maxPerCpu)}
    $minAllowed=[double]$memMin; if($minPerCpu){$minAllowed=[math]::Max($minAllowed,[double]$Candidate.ocpus*[double]$minPerCpu)}
    $memOK=([double]$Candidate.memoryGB -ge $minAllowed -and [double]$Candidate.memoryGB -le $maxAllowed)
    if ($cpu.increment -and [double]$cpu.increment -gt 0) { $cpuOK=$cpuOK -and ([math]::Abs((([double]$Candidate.ocpus-[double]$cpu.min)/[double]$cpu.increment)-[math]::Round(([double]$Candidate.ocpus-[double]$cpu.min)/[double]$cpu.increment)) -lt 0.0001) }
    if ($mem.increment -and [double]$mem.increment -gt 0) { $memOK=$memOK -and ([math]::Abs((([double]$Candidate.memoryGB-[double]$mem.min)/[double]$mem.increment)-[math]::Round(([double]$Candidate.memoryGB-[double]$mem.min)/[double]$mem.increment)) -lt 0.0001) }
    return ($cpuOK -and $memOK)
}
function Get-CandidateImage($Candidate,$Discovery,$Config) {
    return $Discovery.images | Where-Object { $_.shape -eq $Candidate.shape -and $_.os -eq 'Canonical Ubuntu' -and $_.version -eq $Config.ubuntuVersion -and $_.sizeGB -le $Config.bootVolumeSizeGB } | Select-Object -First 1
}
function Invoke-CapacityReport($Config,$Discovery,$State,$Profile) {
    if($State.capacityReport -and $State.capacityReport.createdAt) {
        $created=[datetime]::Parse($State.capacityReport.createdAt)
        if((Get-Date).ToUniversalTime().Subtract($created).TotalMinutes -lt 15){return $State.capacityReport}
    }
    $requestItems=@()
    foreach($candidate in Get-ProvisionMatrix) {
        if($candidate.shape -eq 'VM.Standard.A1.Flex') {
            $requestItems+=@(@{instanceShape=$candidate.shape;instanceShapeConfig=@{ocpus=$candidate.ocpus;memoryInGBs=$candidate.memoryGB}})
        } else { $requestItems+=@(@{instanceShape=$candidate.shape}) }
    }
    $requestPath=Join-Path $script:ProjectRoot 'state\capacity-report-request.json'
    Save-JsonAtomic $requestItems $requestPath
    try {
        $response=Invoke-OciJson @('compute','compute-capacity-report','create','--availability-domain',$Discovery.availabilityDomain,'--compartment-id',$Profile.tenancy,'--shape-availabilities',('file://'+$requestPath))
        $report=[pscustomobject]@{authorized=$true;createdAt=(Get-Date).ToUniversalTime().ToString('o');shapeAvailabilities=$response.data.'shape-availabilities';reportTime=$response.data.'time-created';status='AVAILABLE'}
        $State.capacityReport=$report;Set-State $State;Write-ProjectLog 'OCI Compute Capacity Report retrieved before launch.';return $report
    } catch {
        $err=Get-SanitizedError $_.Exception.Message
        $code=Classify-OciResponse 0 $err
        if($code -eq 'RATE_LIMIT') {
            $wait=[math]::Max(60,(Get-RetryAfterMinutes $err));$State.nextAllowedRequestAt=(Get-Date).ToUniversalTime().AddMinutes($wait).ToString('o');$State.rateLimitBackoffMinutes=$wait;Set-State $State
            throw "Capacity report API was rate limited; cooldown persisted until $($State.nextAllowedRequestAt)."
        }
        $report=[pscustomobject]@{authorized=$false;createdAt=(Get-Date).ToUniversalTime().ToString('o');shapeAvailabilities=@();status='UNAVAILABLE';error=$err}
        $State.capacityReport=$report;Set-State $State;Write-ProjectLog ('Capacity Report was not authorized/available; continuing with conservative launch checks. '+$err) 'WARN';return $report
    }
}
function Test-CapacityReportAllows($Candidate,$CapacityReport) {
    if(!$CapacityReport -or !$CapacityReport.authorized -or !$CapacityReport.shapeAvailabilities){return $true}
    $items=@($CapacityReport.shapeAvailabilities | Where-Object { $_.'instance-shape' -eq $Candidate.shape })
    if($Candidate.shape -eq 'VM.Standard.A1.Flex') {
        $items=@($items | Where-Object { [double]$_.'instance-shape-config'.ocpus -eq [double]$Candidate.ocpus -and [double]$_.'instance-shape-config'.'memory-in-gbs' -eq [double]$Candidate.memoryGB })
    }
    if(!$items.Count){return $true}
    foreach($item in $items) { if($item.'availability-status' -eq 'AVAILABLE' -and $null -ne $item.'available-count' -and [int]$item.'available-count' -gt 0){return $true} }
    return !(@($items | Where-Object { $_.'availability-status' -eq 'OUT_OF_HOST_CAPACITY' -or ([int]$_.'available-count' -eq 0) }).Count -gt 0)
}
function Write-ProvisionAttempt($State,$Attempt) {
    $State.attempts=@($State.attempts)+@($Attempt)
    Set-State $State
    $csv=Join-Path $script:ProjectRoot 'reports\02-provisioning-attempts.csv'
    if (!(Test-Path $csv)) { 'attempt,datetime,region,availability_domain,fault_domain,shape,ocpu,ram_gb,boot_volume_gb,duration_seconds,http_code,error_message,result,retry_decision,next_allowed_retry' | Set-Content -LiteralPath $csv -Encoding utf8 }
    $row=[pscustomobject]@{attempt=$Attempt.attempt;datetime=$Attempt.startedAt;region=$Attempt.region;availability_domain=$Attempt.availabilityDomain;fault_domain=$Attempt.faultDomain;shape=$Attempt.shape;ocpu=$Attempt.ocpus;ram_gb=$Attempt.memoryGB;boot_volume_gb=$Attempt.bootVolumeGB;duration_seconds=$Attempt.durationSeconds;http_code=$Attempt.httpCode;error_message=$Attempt.error;result=$Attempt.result;retry_decision=$Attempt.retryDecision;next_allowed_retry=$Attempt.nextAllowedAt}
    $row | Export-Csv -LiteralPath $csv -Append -NoTypeInformation -Encoding utf8
}
function Initialize-ProvisionState($State) {
    $defaults=@{candidateCursor=0;candidateOutcomes=@();pendingLaunch=$null;consecutiveRateLimits=0;launchRequests=0;matrixVersion=2}
    foreach($key in $defaults.Keys){if(!$State.PSObject.Properties[$key]){$State | Add-Member -NotePropertyName $key -NotePropertyValue $defaults[$key]}}
    if($State.launchRequests -lt @($State.attempts).Count){$State.launchRequests=@($State.attempts).Count}
    return $State
}
function Get-CandidateQueue($Discovery) {
    $queue=@()
    foreach($fd in @('AUTO')+@($Discovery.faultDomains)){
        foreach($c in Get-ProvisionMatrix){
            $queue+=[pscustomobject]@{shape=$c.shape;ocpus=$c.ocpus;memoryGB=$c.memoryGB;architecture=$c.architecture;faultDomain=$fd;key=("$fd|"+$c.shape+'|'+$c.ocpus+'|'+$c.memoryGB)}
        }
    }
    return $queue
}
function Set-ProvisionCooldown($State,[int]$Minutes) {
    $State.nextAllowedRequestAt=(Get-Date).ToUniversalTime().AddMinutes($Minutes).ToString('o')
    Set-State $State
}
function Wait-ProvisionCooldown($State) {
    if(!$State.nextAllowedRequestAt){return}
    $until=[datetime]::Parse($State.nextAllowedRequestAt).ToUniversalTime()
    while((Get-Date).ToUniversalTime() -lt $until){
        $remaining=[math]::Ceiling(($until-(Get-Date).ToUniversalTime()).TotalSeconds)
        Write-ProjectLog "Cooldown active until $($State.nextAllowedRequestAt); Ctrl+C safely pauses this run."
        Start-Sleep -Seconds ([int][math]::Min(60,[math]::Max(1,$remaining)))
    }
    $State.nextAllowedRequestAt=$null;Set-State $State
}
function Add-CandidateOutcome($State,$Candidate,[string]$Result,[string]$Reason) {
    $State.candidateOutcomes=@($State.candidateOutcomes)+@([pscustomobject]@{key=$Candidate.key;result=$Result;reason=$Reason;at=(Get-Date).ToUniversalTime().ToString('o')})
    $State.candidateCursor++;Set-State $State
}
function Invoke-GuardedProvisioning($Config,[switch]$Confirmed) {
    if(!$Confirmed){throw 'Use -Mode Provision -ConfirmProvisioning or -Mode Resume -ConfirmProvisioning.'}
    Assert-ConfigInvariants $Config
    if(!$Config.enableLiveProvisioning){throw 'Live provisioning disabled.'}
    Assert-NoActiveLegacyProvisioning
    $mutex=[Threading.Mutex]::new($false,'Local\MibebiOracleProvisionV2')
    $held=$false
    try {
        try{$held=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$held=$true}
        if(!$held){throw 'Another provisioning worker holds the local mutex.'}
        $state=Initialize-ProvisionState (Get-State)
        while($true){
            if($state.stopRequested){Write-ProjectLog 'Stop requested. No further launch.';return}
            Wait-ProvisionCooldown $state
            Assert-NoActiveLegacyProvisioning
            $d=Get-DiscoverySnapshot $Config
            if(!$d.instanceInventoryVerified -or !$d.jobInventoryVerified){
                $state.status='BLOCKED';Set-State $state
                throw 'Instance/job inventory is unverified. No launch submitted.'
            }
            if(@($d.targetInstances).Count -gt 0){
                if(@($d.targetInstances).Count -ne 1){throw 'Multiple target instances exist. Manual review required.'}
                $target=$d.targetInstances[0]
                if($state.instanceId -and $state.instanceId -ne $target.id){throw 'Recorded instance differs from discovered target.'}
                # Only adopt an explicitly recorded successful request or its matching intent tag.
                if(!$state.instanceId -and (!$state.pendingLaunch -or $target.requestIntent -ne $state.pendingLaunch.token)){
                    $state.status='EXISTING_TARGET_REVIEW';Set-State $state
                    throw 'Existing target is not proven to belong to this workflow. Review manually; no duplicate launch.'
                }
                $state.instanceId=$target.id;$state.pendingLaunch=$null;$state.status='PROVISIONED';$state.phase='Provision';Set-State $state
                Write-ProjectLog 'Existing project VPS reconciled; provisioning stops.';return
            }
            if($state.instanceId){throw 'Previously recorded instance not found. No replacement will be launched automatically.'}
            if($state.pendingLaunch){
                $state.status='UNCERTAIN';Set-State $state
                throw 'Unresolved launch intent persists. No automatic replay: inspect OCI instance/work request history before clearing it.'
            }
            $issues=Test-DiscoverySafety $d $Config
            if($issues.Count){$state.status='BLOCKED';$state.blockers=$issues;Set-State $state;throw ('Preflight blocked: '+($issues -join ' '))}
            if(Test-ProvisioningAttemptLimit $state.launchRequests $Config.maxTotalLaunchAttempts){
                $state.status='ATTEMPT_LIMIT';Set-State $state;return
            }
            if($state.consecutiveRateLimits -ge $Config.maxConsecutiveRateLimits){$state.status='RATE_LIMIT_STOP';Set-State $state;return}
            $queue=@(Get-CandidateQueue $d)
            if($state.candidateCursor -ge $queue.Count){$state.status='MATRIX_EXHAUSTED';Set-State $state;Write-ProjectLog 'All approved candidates processed.';return}
            $candidate=$queue[$state.candidateCursor]
            if(@($state.candidateOutcomes | Where-Object key -eq $candidate.key).Count -gt 0){$state.candidateCursor++;Set-State $state;continue}
            try{Assert-AlwaysFreeCandidate $candidate $d $Config}catch{Add-CandidateOutcome $state $candidate 'SKIPPED' $_.Exception.Message;continue}
            if(!(Test-ShapeConfiguration $candidate $d)){Add-CandidateOutcome $state $candidate 'SKIPPED' 'Unsupported shape configuration';continue}
            $image=Get-CandidateImage $candidate $d $Config
            if(!$image){Add-CandidateOutcome $state $candidate 'SKIPPED' 'No compatible Ubuntu image';continue}
            $profile=Get-OciProfileValues
            # Capacity report is advisory only, limited to AUTO round. A regional
            # negative result must not suppress independently selected fault domains.
            if($candidate.faultDomain -eq 'AUTO'){
                $capacity=Invoke-CapacityReport $Config $d $state $profile
                if(!(Test-CapacityReportAllows $candidate $capacity)){
                    Add-CandidateOutcome $state $candidate 'UNAVAILABLE' 'Capacity report indicated unavailable';continue
                }
            }
            $publicKey=Get-Content -LiteralPath (Join-Path $script:ProjectRoot $Config.sshPublicKeyPath) -Raw
            if($publicKey -notmatch '^(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp\d+)\s+'){throw 'SSH public key format is invalid.'}
            $token=[guid]::NewGuid().ToString('N')
            # CLI request identifiers are correlation IDs, not server-side idempotency tokens.
            # Persist intent before the request; never replay ambiguous requests automatically.
            $spec=@{availabilityDomain=$d.availabilityDomain;compartmentId=$profile.tenancy;displayName=$Config.instanceName;shape=$candidate.shape;sourceDetails=@{sourceType='image';imageId=$image.id;bootVolumeSizeInGBs=$Config.bootVolumeSizeGB;bootVolumeVpusPerGB=$Config.bootVolumeVPUsPerGB};subnetId=$d.publicSubnetId;assignPublicIp=$true;metadata=@{ssh_authorized_keys=$publicKey.Trim()};freeformTags=@{mibebiRequestIntent=$token};isPvEncryptionInTransitEnabled=$true}
            if($candidate.faultDomain -ne 'AUTO'){$spec.faultDomain=$candidate.faultDomain}
            if($candidate.shape -eq 'VM.Standard.A1.Flex'){$spec.shapeConfig=@{ocpus=$candidate.ocpus;memoryInGBs=$candidate.memoryGB}}
            $req=Join-Path $script:ProjectRoot 'state\launch-request.json'
            Save-JsonAtomic $spec $req
            $start=Get-Date
            $state.launchRequests++
            $state.pendingLaunch=[pscustomobject]@{token=$token;candidateKey=$candidate.key;submittedAt=$start.ToUniversalTime().ToString('o')}
            $state.status='LAUNCH_INTENT';$state.phase='Provision';Set-State $state
            Write-ProjectLog "Launch $($state.launchRequests): $($candidate.key)"
            $response=$null;$err=$null;$classification='UNEXPECTED';$http=$null
            try{
                $response=Invoke-OciJson @('compute','instance','launch','--from-json',('file://'+$req),'--opc-client-request-id',$token)
                if(!$response.data.id){throw 'Launch response missing instance ID; outcome uncertain.'}
                $classification='SUCCESS'
            }catch{
                $err=Get-SanitizedError $_.Exception.Message
                if($err -match '(?i)"status"\s*:\s*(\d{3})'){$http=[int]$Matches[1]}
                $classification=Classify-OciResponse ([int]$http) $err
            }
            $a=[pscustomobject]@{attempt=$state.launchRequests;startedAt=$start.ToUniversalTime().ToString('o');region=$Config.region;availabilityDomain=$d.availabilityDomain;faultDomain=$candidate.faultDomain;shape=$candidate.shape;ocpus=$candidate.ocpus;memoryGB=$candidate.memoryGB;bootVolumeGB=$Config.bootVolumeSizeGB;durationSeconds=[math]::Round(((Get-Date)-$start).TotalSeconds,1);httpCode=$http;error=$err;result='FAILED';retryDecision='STOP';nextAllowedAt=$null}
            switch($classification){
                'SUCCESS' {
                    $state.instanceId=$response.data.id;$state.pendingLaunch=$null;$state.status='PROVISIONED';$state.consecutiveRateLimits=0
                    $a.result='SUCCEEDED';$a.retryDecision='STOP_AFTER_ONE_SUCCESS';Write-ProvisionAttempt $state $a
                    Add-CandidateOutcome $state $candidate 'SUCCEEDED' 'Launch accepted';return
                }
                'CAPACITY' {
                    $state.pendingLaunch=$null;$state.consecutiveRateLimits=0;$state.rateLimitBackoffMinutes=0
                    Set-ProvisionCooldown $state $Config.retryIntervalMinutes
                    $a.httpCode=500;$a.retryDecision='NEXT_AFTER_COOLDOWN';$a.nextAllowedAt=$state.nextAllowedRequestAt
                    Write-ProvisionAttempt $state $a;Add-CandidateOutcome $state $candidate 'CAPACITY' $err
                }
                'RATE_LIMIT' {
                    $state.pendingLaunch=$null;$state.consecutiveRateLimits++
                    $base=[math]::Min($Config.maxRateLimitBackoffMinutes,[math]::Max(60,60*[math]::Pow(2,$state.consecutiveRateLimits-1)))
                    $wait=[int][math]::Max(($base+(Get-Random -Minimum 0 -Maximum 6)),(Get-RetryAfterMinutes $err))
                    $state.rateLimitBackoffMinutes=$wait;Set-ProvisionCooldown $state $wait
                    $a.httpCode=429;$a.retryDecision='SAME_CANDIDATE_AFTER_COOLDOWN';$a.nextAllowedAt=$state.nextAllowedRequestAt;Write-ProvisionAttempt $state $a
                    if($state.consecutiveRateLimits -ge $Config.maxConsecutiveRateLimits){$state.status='RATE_LIMIT_STOP';Set-State $state;return}
                }
                default {
                    $state.status='UNCERTAIN_OR_BLOCKED';$a.result='UNCERTAIN';$a.retryDecision='RECONCILE_NO_REPLAY';Write-ProvisionAttempt $state $a
                    throw "Launch stopped ($classification). Inspect OCI before any further launch: $err"
                }
            }
        }
    }finally{
        if($held){$mutex.ReleaseMutex()}
        $mutex.Dispose()
    }
}
Export-ModuleMember -Function *
