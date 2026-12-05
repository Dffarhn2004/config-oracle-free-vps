$script:ProjectRoot = Split-Path $PSScriptRoot -Parent
function Invoke-Ssh([string]$Address,[string]$KeyPath,[string]$Command) {
    $out=& ssh -i $KeyPath -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=yes "ubuntu@$Address" $Command 2>&1
    if ($LASTEXITCODE -ne 0) { throw ('SSH command failed: '+(($out|ForEach-Object {[string]$_}) -join ' ')) }
    return $out
}
function Copy-ToServer([string]$Source,[string]$Address,[string]$KeyPath,[string]$Destination) {
    $out=& scp -i $KeyPath -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=yes $Source ('ubuntu@'+$Address+':'+$Destination) 2>&1
    if ($LASTEXITCODE -ne 0) { throw ('SCP failed: '+(($out|ForEach-Object {[string]$_}) -join ' ')) }
}
function Get-InstancePublicAddress($InstanceId) {
    $profile=Get-OciProfileValues
    $attachments=Invoke-OciJson @('compute','vnic-attachment','list','--compartment-id',$profile.tenancy,'--instance-id',$InstanceId,'--all')
    $active=$attachments.data | Where-Object { $_.'lifecycle-state' -eq 'ATTACHED' } | Select-Object -First 1
    if (!$active) { throw 'No attached VNIC is available.' }
    $vnic=Invoke-OciJson @('network','vnic','get','--vnic-id',$active.'vnic-id')
    if (!$vnic.data.'public-ip') { throw 'Instance has no public IPv4 address.' }
    return [pscustomobject]@{address=$vnic.data.'public-ip'}
}
function ConvertFrom-WahaSecureString($Encrypted) {
    $secure=ConvertTo-SecureString $Encrypted
    $ptr=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try{return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)}finally{[Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)}
}
function Get-WahaCredentials([string]$InstanceId,[switch]$ExistingOnly) {
    if(!$InstanceId){throw 'Instance ID is required for credential scope.'}
    $hasher=[Security.Cryptography.SHA256]::Create()
    try{$scope=[BitConverter]::ToString($hasher.ComputeHash([Text.Encoding]::UTF8.GetBytes($InstanceId))).Replace('-','').ToLowerInvariant()}finally{$hasher.Dispose()}
    $dir=Join-Path $env:LOCALAPPDATA 'MibebiDevOps\credentials'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $grant=$env:USERDOMAIN+'\'+$env:USERNAME+':(OI)(CI)(F)'
    $null=& icacls $dir /inheritance:r /grant:r $grant 'NT AUTHORITY\SYSTEM:(OI)(CI)(F)' 'BUILTIN\Administrators:(OI)(CI)(F)'
    if($LASTEXITCODE -ne 0){throw 'Cannot secure credential directory.'}
    $path=Join-Path $dir ($scope+'.dpapi.json')
    if(Test-Path -LiteralPath $path){
        $existing=Get-Content -LiteralPath $path -Raw|ConvertFrom-Json
        return [pscustomobject]@{apiKey=(ConvertFrom-WahaSecureString $existing.apiKey);dashboardPassword=(ConvertFrom-WahaSecureString $existing.dashboardPassword)}
    }
    if($ExistingOnly){throw 'No saved credentials for this instance. Complete deployment first.'}
    $rng=[Security.Cryptography.RandomNumberGenerator]::Create()
    try{
        $apiBytes=New-Object byte[] 32;$rng.GetBytes($apiBytes)
        $dashboardBytes=New-Object byte[] 24;$rng.GetBytes($dashboardBytes)
    }finally{$rng.Dispose()}
    $api=[Convert]::ToBase64String($apiBytes).TrimEnd('=').Replace('+','-').Replace('/','_')
    $dashboard=[Convert]::ToBase64String($dashboardBytes).TrimEnd('=').Replace('+','-').Replace('/','_')
    $payload=[pscustomobject]@{apiKey=(ConvertTo-SecureString $api -AsPlainText -Force | ConvertFrom-SecureString);dashboardPassword=(ConvertTo-SecureString $dashboard -AsPlainText -Force | ConvertFrom-SecureString)}
    # Save before sending anything to the server; retries reuse the same credentials.
    Save-JsonAtomic $payload $path
    return [pscustomobject]@{apiKey=$api;dashboardPassword=$dashboard}
}
function Invoke-WahaDeployment($Config) {
    $state=Get-State
    if(!$state.instanceId){throw 'No reconciled project instance exists.'}
    $instance=Invoke-OciJson @('compute','instance','get','--instance-id',$state.instanceId)
    if($instance.data.'display-name' -ne $Config.instanceName){throw 'Refusing deployment to a different instance.'}
    if($instance.data.'lifecycle-state' -ne 'RUNNING'){throw 'Target instance not RUNNING. Resume when ready.'}
    $net=Get-InstancePublicAddress $state.instanceId
    $keyPath=Join-Path $script:ProjectRoot $Config.sshPrivateKeyPath
    Assert-SshPrivateKeyAcl $keyPath|Out-Null
    if(!(Get-Command ssh -ErrorAction SilentlyContinue) -or !(Get-Command scp -ErrorAction SilentlyContinue)){throw 'Windows OpenSSH is unavailable.'}
    # Host key must already be verified out of band and present in known_hosts.
    $null=Invoke-Ssh $net.address $keyPath 'true'
    $creds=Get-WahaCredentials $state.instanceId
    $sha=[Security.Cryptography.SHA512]::Create()
    try{$hash=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($creds.apiKey))).Replace('-','').ToLowerInvariant()}finally{$sha.Dispose()}
    if($instance.data.shape -eq 'VM.Standard.A1.Flex'){$image=if($Config.wahaImageDigestArm64){$Config.wahaImageDigestArm64}else{$Config.wahaImageArm64}}
    elseif($instance.data.shape -eq 'VM.Standard.E2.1.Micro'){$image=if($Config.wahaImageDigestAmd64){$Config.wahaImageDigestAmd64}else{$Config.wahaImageAmd64}}
    else{throw 'Unapproved WAHA instance shape.'}
    $existingDigest=(Invoke-Ssh $net.address $keyPath 'sudo sh -c "test ! -f /opt/waha/image-digest.txt || cat /opt/waha/image-digest.txt"') -join ''
    if($existingDigest -match '^devlikeapro/waha@sha256:[a-f0-9]{64}$'){$image=$existingDigest}
    if($image -notmatch '^devlikeapro/waha(:[a-zA-Z0-9._-]+|@sha256:[a-f0-9]{64})$'){throw 'Unapproved WAHA image configuration.'}
    $envText=@("WAHA_API_KEY=sha512:$hash","WAHA_DASHBOARD_PASSWORD=$($creds.dashboardPassword)","WAHA_IMAGE=$image") -join [Environment]::NewLine
    $stage=$null
    try{
        $stage=((Invoke-Ssh $net.address $keyPath 'umask 077; mktemp -d /tmp/mibebi.XXXXXXXX') | Select-Object -Last 1).Trim()
        if($stage -notmatch '^/tmp/mibebi\.[A-Za-z0-9]+$'){throw 'Remote staging path invalid.'}
        $envText | & ssh -i $keyPath -o BatchMode=yes -o StrictHostKeyChecking=yes "ubuntu@$($net.address)" "umask 077; tr -d '\r' > '$stage/waha.env'" | Out-Null
        if($LASTEXITCODE -ne 0){throw 'Protected environment transfer failed.'}
        foreach($name in @('docker-compose.yml','bootstrap.sh','deploy-waha.sh','healthcheck.sh')){
            Copy-ToServer (Join-Path (Join-Path $script:ProjectRoot 'remote') $name) $net.address $keyPath "$stage/$name"
        }
        $null=Invoke-Ssh $net.address $keyPath "sudo bash '$stage/bootstrap.sh'"
        $null=Invoke-Ssh $net.address $keyPath "sudo install -m 0600 '$stage/waha.env' /opt/waha/.env && sudo install -m 0644 '$stage/docker-compose.yml' /opt/waha/docker-compose.yml && sudo install -m 0750 '$stage/deploy-waha.sh' /opt/waha/deploy-waha.sh && sudo install -m 0750 '$stage/healthcheck.sh' /opt/waha/healthcheck.sh"
        $null=Invoke-Ssh $net.address $keyPath 'sudo bash /opt/waha/deploy-waha.sh'
        $creds.apiKey | & ssh -i $keyPath -o BatchMode=yes -o StrictHostKeyChecking=yes "ubuntu@$($net.address)" 'sudo bash /opt/waha/healthcheck.sh --authenticated' | Out-Null
        if($LASTEXITCODE -ne 0){throw 'WAHA authenticated readiness check failed.'}
        $state.deploymentStatus='DEPLOYED_HEALTHY';$state.serverPublicAddress=$net.address;$state.phase='Deploy'
        $state | Add-Member -Force -NotePropertyName deploymentVerifiedAt -NotePropertyValue ((Get-Date).ToUniversalTime().ToString('o'))
        $state | Add-Member -Force -NotePropertyName serverSpecification -NotePropertyValue ([pscustomobject]@{shape=$instance.data.shape;ocpus=$instance.data.'shape-config'.ocpus;memoryGB=$instance.data.'shape-config'.'memory-in-gbs';architecture=if($instance.data.shape -eq 'VM.Standard.A1.Flex'){'ARM64'}else{'AMD64'}})
        Set-State $state
        Write-ProjectLog 'WAHA infrastructure health and authenticated API checks passed. QR pairing and WhatsApp functional tests remain pending.'
    }catch{
        $state.deploymentStatus='FAILED';$state.phase='Deploy';Set-State $state;throw
    }finally{
        if($stage -and $stage -match '^/tmp/mibebi\.[A-Za-z0-9]+$'){
            try{$null=Invoke-Ssh $net.address $keyPath "rm -rf -- '$stage'"}catch{Write-ProjectLog 'Protected staging cleanup failed; review server manually.' 'WARN'}
        }
    }
}
Export-ModuleMember -Function *
