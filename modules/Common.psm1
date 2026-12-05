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
    if ($Config.bootVolumeSizeGB -lt 50 -or $Config.bootVolumeSizeGB -gt 200) { throw 'Boot volume size is outside the Always Free allowance.' }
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
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}
function Get-State {
    $path = Join-Path $script:ProjectRoot 'state\state.json'
    if (Test-Path $path) { return Get-Content -LiteralPath $path -Raw | ConvertFrom-Json }
    return [pscustomobject]@{ schemaVersion=1; status='NEW'; createdAt=(Get-Date).ToUniversalTime().ToString('o'); nextAllowedRequestAt=$null; rateLimitBackoffMinutes=0; attempts=@(); instanceId=$null; phase='Preflight'; blockers=@(); lastPreflightAt=$null; lastProvisioningAttemptAt=$null; capacityReport=$null; deploymentStatus='NOT_STARTED'; monitoringStatus='NOT_STARTED'; monitoringStartedAt=$null; monitoringCompletedAt=$null; monitoringPid=$null; serverPublicAddress=$null; stopRequested=$false }
}
function Set-State($State) { Save-JsonAtomic $State (Join-Path $script:ProjectRoot 'state\state.json') }
function Invoke-OciJson([string[]]$Arguments, [switch]$Optional) {
    if (!$script:CredentialAclVerified) { Assert-OciCredentialAcls; $script:CredentialAclVerified=$true }
    $oldPreference=$ErrorActionPreference
    $oldModulePath=$env:PSModulePath
    $oldAclWarning=$env:OCI_CLI_SUPPRESS_FILE_PERMISSIONS_WARNING
    $ErrorActionPreference='Continue'
    $env:PSModulePath=(Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\Modules')+';'+(Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules')
    try { $output = & oci @Arguments --region 'ap-singapore-1' --connection-timeout 10 --read-timeout 20 --max-retries 0 --output json 2>&1 }
    finally {
        $ErrorActionPreference=$oldPreference
        $env:PSModulePath=$oldModulePath
        if ($null -eq $oldAclWarning) { Remove-Item Env:OCI_CLI_SUPPRESS_FILE_PERMISSIONS_WARNING -ErrorAction SilentlyContinue } else { $env:OCI_CLI_SUPPRESS_FILE_PERMISSIONS_WARNING=$oldAclWarning }
    }
    $exit = $LASTEXITCODE
    $joined = ($output | ForEach-Object { [string]$_ }) -join "`n"
    $dataIndex = $joined.LastIndexOf('"data"')
    $start = if($dataIndex -ge 0){$joined.LastIndexOf('{',$dataIndex)}else{-1}
    if ($start -ge 0) {
        try { return ($joined.Substring($start) | ConvertFrom-Json) } catch { }
    }
    if ($exit -ne 0 -or $start -lt 0) {
        $err = Get-SanitizedError $joined
        if ([string]::IsNullOrWhiteSpace($err)) { $err="OCI CLI returned no JSON data (exit $exit)." }
        if ($Optional) { return [pscustomobject]@{ ok=$false; error=$err; status=$exit } }
        throw "OCI command failed (exit $exit): $err"
    }
    if ($Optional) { return [pscustomobject]@{ ok=$false; error='Invalid OCI JSON response'; status=$exit } }
    throw 'OCI command returned invalid JSON.'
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
    return (($safe -split "`n" | Select-Object -Last 8) -join ' ').Trim()
}
function Classify-OciResponse([int]$HttpCode,[string]$Message,[switch]$TimedOut) {
    if ($TimedOut -or $Message -match '(?i)timed out|timeout|connection reset') { return 'TIMEOUT' }
    if ($HttpCode -eq 429 -or $Message -match '(?i)TooManyRequests|\b429\b') { return 'RATE_LIMIT' }
    if ($HttpCode -eq 401 -or $Message -match '(?i)NotAuthenticated|\b401\b') { return 'AUTHENTICATION' }
    if ($HttpCode -eq 403 -or $Message -match '(?i)NotAuthorized|\b403\b') { return 'AUTHORIZATION' }
    if (($HttpCode -eq 500 -or $Message -match '\b500\b') -and $Message -match '(?i)capacity') { return 'CAPACITY' }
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
