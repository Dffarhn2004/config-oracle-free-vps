Set-StrictMode -Version Latest
$script:ProjectRoot = Split-Path $PSScriptRoot -Parent
$script:LogPath = Join-Path $script:ProjectRoot 'logs\automation.log'
$script:CredentialAclVerified = $false

function Get-ProjectConfig {
    $config = Get-Content -LiteralPath (Join-Path $script:ProjectRoot 'config.json') -Raw | ConvertFrom-Json
    Assert-ConfigInvariants $config
    return $config
}
function Assert-ConfigInvariants($Config) {
    if ($Config.allowPaidResources -or $Config.allowPayAsYouGoUpgrade -or $Config.allowRegionChange -or $Config.allowResourceDeletion) {
        throw 'Safety invariant failed: paid resources, account upgrades, region changes, and deletions must remain disabled.'
    }
    if ($Config.region -ne 'ap-singapore-1') { throw 'Safety invariant failed: region must remain ap-singapore-1.' }
    if ($Config.maxInstances -ne 1 -or $Config.maxConcurrentProvisioningRequests -ne 1) { throw 'Safety invariant failed: instance and concurrency limits must equal one.' }
    if ($Config.bootVolumeSizeGB -ne 50) { throw 'Only the approved 50 GB boot volume is allowed.' }
    if ($Config.bootVolumeVPUsPerGB -ne 10) { throw 'Only balanced boot volume performance is approved.' }
    if($Config.retryIntervalMinutes -lt 60 -or $Config.maxRateLimitBackoffMinutes -lt 60 -or $Config.maxTotalLaunchAttempts -lt 1 -or $Config.maxTotalLaunchAttempts -gt 20 -or $Config.maxConsecutiveRateLimits -lt 1 -or $Config.maxConsecutiveRateLimits -gt 4 -or $Config.monitoringDurationHours -lt 24 -or $Config.freeTierConfirmationMaxHours -gt 24 -or $Config.freeTierConfirmationMaxHours -le 0){throw 'Unsafe provisioning/retry/monitoring policy.'}
    if($Config.profile -ne 'DEFAULT'){throw 'Only the verified DEFAULT OCI profile is supported.'}
    if ($Config.capacityType -ne 'ON_DEMAND') { throw 'Only on-demand capacity is allowed.' }
}
function Write-ProjectLog([string]$Message, [string]$Level = 'INFO') {
    $dir = Split-Path $script:LogPath
    if (!(Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $line = '[{0}] [{1}] {2}' -f (Get-Date).ToString('o'), $Level, ($Message -replace '(?i)ocid1\.[^\s,;]+','[OCID-REDACTED]')
    Add-Content -LiteralPath $script:LogPath -Value $line
    Write-Host $line
}
function Save-JsonAtomic($Object, [string]$Path) {
    $dir = Split-Path $Path
    if (!(Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $tmp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $Object -Depth 40), [Text.UTF8Encoding]::new($false))
    try { if([IO.File]::Exists($Path)){[IO.File]::Replace($tmp,$Path,$null)}else{[IO.File]::Move($tmp,$Path)} } finally { if(Test-Path -LiteralPath $tmp){Remove-Item -LiteralPath $tmp -Force} }
}
function Get-State {
    $path = Join-Path $script:ProjectRoot 'state\state.json'
    if (Test-Path $path) { $existing=Get-Content -LiteralPath $path -Raw | ConvertFrom-Json; if(!$existing.PSObject.Properties['schemaVersion'] -or $existing.schemaVersion -ne 1 -or !$existing.PSObject.Properties['attempts'] -or !$existing.PSObject.Properties['instanceId']){throw 'Invalid or unsupported local state schema. Do not provision until state is reconciled.'}; return $existing }
    return [pscustomobject]@{ schemaVersion=1; status='NEW'; createdAt=(Get-Date).ToUniversalTime().ToString('o'); nextAllowedRequestAt=$null; rateLimitBackoffMinutes=0; attempts=@(); instanceId=$null; phase='Preflight'; blockers=@(); lastPreflightAt=$null; lastProvisioningAttemptAt=$null; capacityReport=$null; deploymentStatus='NOT_STARTED'; monitoringStatus='NOT_STARTED'; monitoringStartedAt=$null; monitoringCompletedAt=$null; monitoringPid=$null; serverPublicAddress=$null; stopRequested=$false }
}
function Set-State($State) { Save-JsonAtomic $State (Join-Path $script:ProjectRoot 'state\state.json') }
function Invoke-OciJson([string[]]$Arguments, [switch]$Optional) {
    if (!$script:CredentialAclVerified) { Assert-OciCredentialAcls; $script:CredentialAclVerified=$true }
    $oldPreference=$ErrorActionPreference
    $oldModulePath=$env:PSModulePath
    $stderrPath=[IO.Path]::GetTempFileName()
    $exit=-1; $stdout=''; $stderr=''
    try {
        $ErrorActionPreference='Continue'
        $env:PSModulePath=(Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\Modules')+';'+(Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules')
        $output = & oci @Arguments --profile DEFAULT --region ap-singapore-1 --connection-timeout 10 --read-timeout 30 --max-retries 0 --output json 2> $stderrPath
        $exit=$LASTEXITCODE
        $stdout=($output -join "`n").Trim()
        $stderr=[string](Get-Content -LiteralPath $stderrPath -Raw -ErrorAction SilentlyContinue)
    } finally {
        $ErrorActionPreference=$oldPreference
        $env:PSModulePath=$oldModulePath
        Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue
    }
    $isList=$Arguments.Count -ge 3 -and $Arguments[2] -eq 'list'
    try {
        if($exit -ne 0){throw "OCI exit $exit : $stderr $stdout"}
        # OCI CLI render() omits data for empty lists, sometimes emitting no stdout.
        # This is accepted only for successful explicit list operations, not GET/launch.
        if([string]::IsNullOrWhiteSpace($stdout)){
            if($isList -and ($stderr -notmatch '(?i)error|exception|429|TooManyRequests|not authorized|not authenticated|traceback')){
                return [pscustomobject]@{ok=$true;data=@()}
            }
            throw "OCI returned no JSON: $stderr"
        }
        $obj=ConvertFrom-Json -InputObject $stdout -ErrorAction Stop
        if($null -eq $obj -or $obj -is [array]){throw 'Expected OCI response object.'}
        if(!$obj.PSObject.Properties['data']){
            if($isList -and !@($obj.PSObject.Properties.Name | Where-Object {$_ -notmatch '^opc-|^etag$'}).Count -and !$obj.PSObject.Properties['opc-next-page']){
                return [pscustomobject]@{ok=$true;data=@()}
            }
            throw 'OCI response lacks data.'
        }
        if($isList -and ($null -eq $obj.data -or $obj.data -isnot [array])){throw 'Expected list data array.'}
        if(!$isList -and $null -eq $obj.data){throw 'OCI response data is null.'}
        return $obj
    } catch {
        $err=Get-SanitizedError ($_.Exception.Message)
        if($Optional){
            if((Classify-OciResponse 0 $err) -eq 'RATE_LIMIT'){
                $state=Get-State
                $minutes=[math]::Max(60,[math]::Min(240,2*[int]$state.rateLimitBackoffMinutes))
                if($err -match '(?i)retry-after\s*[:=]\s*(\d+)'){$minutes=[math]::Max($minutes,[math]::Ceiling([double]$Matches[1]/60))}
                $state.rateLimitBackoffMinutes=$minutes
                $state.nextAllowedRequestAt=(Get-Date).ToUniversalTime().AddMinutes($minutes).ToString('o')
                Set-State $state
                throw "Discovery throttled. No further requests until $($state.nextAllowedRequestAt)."
            }
            return [pscustomobject]@{ok=$false;error=$err;status=$exit}
        }
        throw "OCI command failed: $err"
    }
}
function Assert-OciCredentialAcls {
    $profile=Get-OciProfileValues
    $paths=@((Join-Path $env:USERPROFILE '.oci\config'),$profile.key_file)
    $allowed=@("$env:USERDOMAIN\$env:USERNAME",'NT AUTHORITY\SYSTEM','BUILTIN\Administrators')
    foreach($path in $paths) {
        if (!(Test-Path -LiteralPath $path)) { throw 'OCI credential/config file is missing.' }
        $acl=& icacls $path 2>&1
        if ($LASTEXITCODE -ne 0) { throw 'Could not verify OCI credential/config file ACL.' }
        $principals=@()
        foreach($line in $acl) { if ([string]$line -match '([^\r\n]+?):\((?:F|M|RX|R|W|RD|WD|D|N|IO|I|CI|OI)') { $principals+=($Matches[1].Trim() -replace ('^'+[regex]::Escape($path)+'\s*','')) } }
        $principals=@($principals | Where-Object { $_ })
        if (!$principals.Count -or @($principals | Where-Object { $_ -notin $allowed }).Count -gt 0 -or @($principals | Where-Object { $_ -eq "$env:USERDOMAIN\$env:USERNAME" }).Count -eq 0) {
            throw 'OCI credential/config ACL includes an unapproved identity or could not be verified.'
        }
    }
}
function Get-SanitizedError([string]$Text) {
    $safe = $Text -replace '(?i)ocid1\.[^\s,;]+','[OCID-REDACTED]' -replace '(?i)((?:key|token|secret|authorization)[^=:\s]*\s*[=:]\s*)\S+','$1[REDACTED]'
    return (($safe -replace '[\r\n]+',' ').Trim())
}
function Classify-OciResponse([int]$HttpCode,[string]$Message,[switch]$TimedOut) {
    if ($TimedOut -or $Message -match '(?i)timed out|timeout|connection reset') { return 'TIMEOUT' }
    if ($HttpCode -eq 429 -or $Message -match '(?i)TooManyRequests|\b429\b') { return 'RATE_LIMIT' }
    if ($HttpCode -eq 401 -or $Message -match '(?i)NotAuthenticated|\b401\b') { return 'AUTHENTICATION' }
    if ($HttpCode -eq 403 -or $Message -match '(?i)NotAuthorized|\b403\b') { return 'AUTHORIZATION' }
    if ($Message -match '(?i)OutOfHostCapacity|Out of (host )?capacity') { return 'CAPACITY' }
    if ($HttpCode -eq 400 -or $Message -match '(?i)InvalidParameter|\b400\b') { return 'INVALID_REQUEST' }
    if ($HttpCode -ge 200 -and $HttpCode -lt 300) { return 'SUCCESS' }
    return 'UNEXPECTED'
}
function Get-OciProfileValues {
    $path = Join-Path $env:USERPROFILE '.oci\config'
    if (!(Test-Path $path)) { throw 'OCI config file was not found.' }
    $lines = Get-Content -LiteralPath $path
    $section = 'DEFAULT'; $values = @{}
    foreach ($line in $lines) {
        if ($line -match '^\s*\[([^]]+)\]') { $section = $Matches[1]; continue }
        if ($section -eq 'DEFAULT' -and $line -match '^\s*(tenancy|user|region|key_file|fingerprint)\s*=\s*(.*)$') { $values[$Matches[1]] = $Matches[2].Trim() }
    }
    if (!$values.tenancy -or !$values.region) { throw 'OCI DEFAULT profile is incomplete.' }
    return $values
}
Export-ModuleMember -Function *
