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
    if($Message -match '(?i)retry-after\s*[:=]\s*([^\s,;]+)') {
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
function Invoke-FaultDomainFallback($Config,$Discovery,$State,$Matrix,$Profile,$CapacityReport) {
    foreach ($fd in $Discovery.faultDomains) {
        foreach ($candidate in $Matrix) {
            Assert-AlwaysFreeCandidate $candidate $Discovery $Config
            if (!(Test-ShapeConfiguration $candidate $Discovery)) { continue }
            if(!(Test-CapacityReportAllows $candidate $CapacityReport)){Write-ProjectLog "Capacity report skipped $($candidate.shape) $($candidate.ocpus) OCPU/$($candidate.memoryGB) GB in $fd." 'WARN';continue}
            $image=Get-CandidateImage $candidate $Discovery $Config
            if (!$image) { continue }
            $publicKey=Get-Content -LiteralPath (Join-Path $script:ProjectRoot $Config.sshPublicKeyPath) -Raw
            $spec=@{availabilityDomain=$Discovery.availabilityDomain;faultDomain=$fd;compartmentId=$Profile.tenancy;displayName=$Config.instanceName;shape=$candidate.shape;sourceDetails=@{sourceType='image';imageId=$image.id;bootVolumeSizeInGBs=$Config.bootVolumeSizeGB;bootVolumeVpusPerGB=$Config.bootVolumeVPUsPerGB};createVnicDetails=@{subnetId=$Discovery.publicSubnetId;assignPublicIp=$true};metadata=@{ssh_authorized_keys=$publicKey.Trim()}}
            if ($candidate.shape -eq 'VM.Standard.A1.Flex') { $spec.shapeConfig=@{ocpus=$candidate.ocpus;memoryInGBs=$candidate.memoryGB} }
            $req=Join-Path $script:ProjectRoot 'state\launch-request.json'; Save-JsonAtomic $spec $req
            $attemptNo=@($State.attempts).Count+1; $start=Get-Date; Write-ProjectLog "Fault Domain fallback $fd, attempt $attemptNo ($($candidate.shape), $($candidate.ocpus) OCPU/$($candidate.memoryGB) GB)."
            $result=$null; $err=$null; $code=$null
            try { $result=Invoke-OciJson @('compute','instance','launch','--from-json',('file://'+$req)) } catch { $err=Get-SanitizedError $_.Exception.Message; if($err -match '\b429\b|TooManyRequests'){$code=429}elseif($err -match '\b500\b|capacity'){$code=500}elseif($err -match '\b401\b'){$code=401}elseif($err -match '\b403\b'){$code=403}elseif($err -match '(?i)timeout|timed out'){$code='TIMEOUT'} }
            $a=[pscustomobject]@{attempt=$attemptNo;startedAt=$start.ToUniversalTime().ToString('o');region=$Config.region;availabilityDomain=$Discovery.availabilityDomain;faultDomain=$fd;shape=$candidate.shape;ocpus=$candidate.ocpus;memoryGB=$candidate.memoryGB;bootVolumeGB=$Config.bootVolumeSizeGB;durationSeconds=[math]::Round(((Get-Date)-$start).TotalSeconds,1);httpCode=$code;error=$err;result='FAILED';retryDecision='NEXT_FAULT_DOMAIN_OR_SHAPE';nextAllowedAt=$null}
            if($result){$a.result='SUCCEEDED';$a.retryDecision='STOP_AFTER_ONE_SUCCESS';$State.instanceId=$result.data.id;$State.status='PROVISIONED';$State.phase='Provision';Write-ProvisionAttempt $State $a;Write-ProjectLog 'One VPS was accepted. Fallback stops.';return $true}
            if($code -eq 500){Write-ProvisionAttempt $State $a;continue}
            if($code -eq 429){$previous=[int]$State.rateLimitBackoffMinutes;$wait=if($previous -lt 60){60}else{[math]::Min($Config.maxRateLimitBackoffMinutes,$previous*2)};$wait=[math]::Max($wait,(Get-RetryAfterMinutes $err));$State.rateLimitBackoffMinutes=$wait;$State.nextAllowedRequestAt=(Get-Date).ToUniversalTime().AddMinutes($wait).ToString('o');$a.retryDecision='WAIT_RATE_LIMIT';$a.nextAllowedAt=$State.nextAllowedRequestAt;Write-ProvisionAttempt $State $a;throw "Rate limit reached; retry not before $($State.nextAllowedRequestAt)."}
            if($code -eq 'TIMEOUT'){$a.result='UNCERTAIN';$a.retryDecision='STOP_AND_RECONCILE_INSTANCE_LIST';Write-ProvisionAttempt $State $a;throw 'Fallback request timed out; reconcile instance inventory before retry.'}
            Write-ProvisionAttempt $State $a;throw "Fallback stopped on non-capacity API failure: $err"
        }
    }
    return $false
}
function Invoke-GuardedProvisioning($Config,[switch]$Confirmed) {
    if (!$Confirmed) { throw 'Provisioning requires this run flag: -Mode Provision -ConfirmProvisioning.' }
    Assert-ConfigInvariants $Config; Assert-NoActiveLegacyProvisioning; Assert-NoProvisioningLock
    $d=Get-Content (Join-Path $script:ProjectRoot 'state\discovery.json') -Raw | ConvertFrom-Json
    $issues=Test-DiscoverySafety $d $Config
    if ($issues.Count) { throw ('Provisioning blocked by preflight: '+($issues -join ' ')) }
    if ($d.targetInstances.Count -gt 0) { throw 'Target instance already exists; stopping to prevent duplicate provisioning.' }
    $state=Get-State
    if ($state.nextAllowedRequestAt -and [datetime]::Parse($state.nextAllowedRequestAt) -gt (Get-Date).ToUniversalTime()) { throw "OCI request cooldown active until $($state.nextAllowedRequestAt). Resume after that time." }
    $lockPath=Join-Path $script:ProjectRoot 'state\provisioning.lock'
    [IO.File]::WriteAllText($lockPath,(ConvertTo-Json @{processId=$PID;createdAt=(Get-Date).ToUniversalTime().ToString('o')}),[Text.UTF8Encoding]::new($false))
    try {
        $profile=Get-OciProfileValues; $matrix=Get-ProvisionMatrix; $attemptNo=@($state.attempts).Count; $primaryStartCount=$attemptNo
        $capacityReport=Invoke-CapacityReport $Config $d $state $profile
        foreach ($candidate in $matrix) {
            try { Assert-AlwaysFreeCandidate $candidate $d $Config } catch { Write-ProjectLog "Skipped $($candidate.shape) $($candidate.ocpus) OCPU/$($candidate.memoryGB) GB: $($_.Exception.Message)" 'WARN'; continue }
            if (!(Test-ShapeConfiguration $candidate $d)) { Write-ProjectLog "Skipped unsupported configuration $($candidate.shape) $($candidate.ocpus) OCPU/$($candidate.memoryGB) GB." 'WARN'; continue }
            if(!(Test-CapacityReportAllows $candidate $capacityReport)){Write-ProjectLog "Capacity report shows no availability for $($candidate.shape) $($candidate.ocpus) OCPU/$($candidate.memoryGB) GB." 'WARN';continue}
            $image=Get-CandidateImage $candidate $d $Config
            if (!$image) { Write-ProjectLog "No eligible Ubuntu $($Config.ubuntuVersion) image for $($candidate.architecture) $($candidate.shape)." 'WARN'; continue }
            $publicKey=Get-Content -LiteralPath (Join-Path $script:ProjectRoot $Config.sshPublicKeyPath) -Raw
            if ($publicKey -notmatch '^ssh-(rsa|ed25519|ecdsa)\s+') { throw 'SSH public key format is not recognized.' }
            $spec=@{availabilityDomain=$d.availabilityDomain;compartmentId=$profile.tenancy;displayName=$Config.instanceName;shape=$candidate.shape;sourceDetails=@{sourceType='image';imageId=$image.id;bootVolumeSizeInGBs=$Config.bootVolumeSizeGB;bootVolumeVpusPerGB=$Config.bootVolumeVPUsPerGB};createVnicDetails=@{subnetId=$d.publicSubnetId;assignPublicIp=$true};metadata=@{ssh_authorized_keys=$publicKey.Trim()}}
            if ($candidate.shape -eq 'VM.Standard.A1.Flex') { $spec.shapeConfig=@{ocpus=$candidate.ocpus;memoryInGBs=$candidate.memoryGB} }
            $req=Join-Path $script:ProjectRoot 'state\launch-request.json'; Save-JsonAtomic $spec $req
            $start=Get-Date; $attemptNo++; Write-ProjectLog "Provision attempt ${attemptNo}: $($candidate.shape), $($candidate.ocpus) OCPU, $($candidate.memoryGB) GB RAM."
            $result=$null; $errorText=$null; $code=$null
            try { $result=Invoke-OciJson @('compute','instance','launch','--from-json',('file://'+$req)) } catch { $errorText=Get-SanitizedError $_.Exception.Message; if ($errorText -match '\b429\b|TooManyRequests') { $code=429 } elseif ($errorText -match '\b500\b|OutOfHostCapacity|Out of host capacity') { $code=500 } elseif ($errorText -match '\b401\b') { $code=401 } elseif ($errorText -match '\b403\b') { $code=403 } elseif ($errorText -match '(?i)timed out|timeout|connection reset') { $code='TIMEOUT' } }
            $duration=[math]::Round(((Get-Date)-$start).TotalSeconds,1); $attempt=[pscustomobject]@{attempt=$attemptNo;startedAt=$start.ToUniversalTime().ToString('o');region=$Config.region;availabilityDomain=$d.availabilityDomain;faultDomain=$null;shape=$candidate.shape;ocpus=$candidate.ocpus;memoryGB=$candidate.memoryGB;bootVolumeGB=$Config.bootVolumeSizeGB;durationSeconds=$duration;httpCode=$code;error=$errorText;result='FAILED';retryDecision='STOP';nextAllowedAt=$null}
            if ($result) {
                $attempt.result='SUCCEEDED'; $attempt.retryDecision='STOP_AFTER_ONE_SUCCESS'; $state.instanceId=$result.data.id; $state.status='PROVISIONED'; $state.phase='Provision'; $state.lastProvisioningAttemptAt=$attempt.startedAt
                Write-ProvisionAttempt $state $attempt; Write-ProjectLog 'One instance was accepted by OCI. Provisioning stops after the first success.'; break
            }
            if ($code -eq 500) { $attempt.retryDecision='NEXT_COMPATIBLE_CANDIDATE'; Write-ProvisionAttempt $state $attempt; continue }
            if ($code -eq 429) {
                $prior=[int]$state.rateLimitBackoffMinutes; if (!$prior -or $prior -lt 60) { $prior=60 } else { $prior=[math]::Min($Config.maxRateLimitBackoffMinutes,$prior*2) }; $prior=[math]::Max($prior,(Get-RetryAfterMinutes $errorText))
                $state.rateLimitBackoffMinutes=$prior; $state.nextAllowedRequestAt=(Get-Date).ToUniversalTime().AddMinutes($prior).ToString('o'); $attempt.retryDecision='WAIT_RATE_LIMIT'; $attempt.nextAllowedAt=$state.nextAllowedRequestAt; Write-ProvisionAttempt $state $attempt; throw "OCI rate limit reached; cooldown persisted until $($state.nextAllowedRequestAt)."
            }
            if ($code -eq 'TIMEOUT') { $state.status='UNCERTAIN'; $state.phase='Provision'; $attempt.result='UNCERTAIN'; $attempt.retryDecision='STOP_AND_RECONCILE_INSTANCE_LIST'; Write-ProvisionAttempt $state $attempt; throw 'Provisioning request timed out; reconcile cloud instance inventory before any retry.' }
            Write-ProvisionAttempt $state $attempt
            throw "Provisioning stopped on non-capacity error ($code): $errorText"
        }
        $primaryAttempts=@($state.attempts | Select-Object -Skip $primaryStartCount)
        if (!$state.instanceId -and (Test-PrimaryCapacityExhausted $primaryAttempts $matrix.Count) -and $d.faultDomains.Count -gt 0) {
            Write-ProjectLog 'All five primary capacity attempts failed; trying discovered Fault Domains sequentially.' 'WARN'
            $null=Invoke-FaultDomainFallback $Config $d $state $matrix $profile $capacityReport
        }
        if (!$state.instanceId) { $state.status='CAPACITY_OR_ELIGIBILITY_BLOCKED'; $state.phase='Provision'; Set-State $state; Write-ProjectLog 'No VPS was created; candidate matrix ended without success.' 'WARN' }
    } finally { if (Test-Path $lockPath) { Remove-Item -LiteralPath $lockPath -Force } }
}
Export-ModuleMember -Function *
