$script:ProjectRoot = Split-Path $PSScriptRoot -Parent
function Invoke-Ssh([string]$Address,[string]$KeyPath,[string]$Command) {
    $out=& ssh -i $KeyPath -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new "ubuntu@$Address" $Command 2>&1
    if ($LASTEXITCODE -ne 0) { throw ('SSH command failed: '+(($out|ForEach-Object {[string]$_}) -join ' ')) }
    return $out
}
function Copy-ToServer([string]$Source,[string]$Address,[string]$KeyPath,[string]$Destination) {
    $out=& scp -i $KeyPath -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new $Source ('ubuntu@'+$Address+':'+$Destination) 2>&1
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
function Save-EncryptedWahaCredentials([string]$ApiKey,[string]$DashboardPassword) {
    $dir=Join-Path $env:USERPROFILE 'Documents\mibebi-devops'
    if (!(Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $payload=[pscustomobject]@{apiKey=(ConvertTo-SecureString $ApiKey -AsPlainText -Force | ConvertFrom-SecureString);dashboardPassword=(ConvertTo-SecureString $DashboardPassword -AsPlainText -Force | ConvertFrom-SecureString);savedAt=(Get-Date).ToUniversalTime().ToString('o')}
    $secretFile=Join-Path $dir 'waha-credentials.dpapi.json'
    [IO.File]::WriteAllText($secretFile,(ConvertTo-Json $payload),[Text.UTF8Encoding]::new($false))
    $userGrant=$env:USERDOMAIN+'\'+$env:USERNAME+':(F)'
    $null=& icacls $secretFile /inheritance:r /grant:r $userGrant 'NT AUTHORITY\SYSTEM:(F)' 'BUILTIN\Administrators:(F)'
    if($LASTEXITCODE -ne 0){throw 'Could not restrict encrypted credential file ACL.'}
}
function Invoke-WahaDeployment($Config) {
    $state=Get-State
    if (!$state.instanceId) { throw 'No verified instance ID is recorded; WAHA deployment cannot begin.' }
    $instance=Invoke-OciJson @('compute','instance','get','--instance-id',$state.instanceId)
    if($instance.data.'lifecycle-state' -ne 'RUNNING'){throw 'Target instance is not RUNNING; deployment stopped.'}
    $net=Get-InstancePublicAddress $state.instanceId
    $keyPath=Join-Path $script:ProjectRoot $Config.sshPrivateKeyPath
    Assert-SshPrivateKeyAcl $keyPath | Out-Null
    if(!(Get-Command ssh -ErrorAction SilentlyContinue) -or !(Get-Command scp -ErrorAction SilentlyContinue)){throw 'Windows OpenSSH client (ssh/scp) is unavailable.'}
    $apiBytes=New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($apiBytes)
    $apiKey=[Convert]::ToBase64String($apiBytes).TrimEnd('=').Replace('+','-').Replace('/','_')
    $dashBytes=New-Object byte[] 24; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($dashBytes)
    $dashboard=[Convert]::ToBase64String($dashBytes).TrimEnd('=').Replace('+','-').Replace('/','_')
    $sha=[Security.Cryptography.SHA512]::Create(); $hash=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($apiKey))).Replace('-','').ToLowerInvariant()
    $image=if($instance.data.shape -eq 'VM.Standard.A1.Flex'){'devlikeapro/waha:gows-arm'}elseif($instance.data.shape -eq 'VM.Standard.E2.1.Micro'){'devlikeapro/waha:gows'}else{throw 'Instance shape is not in the approved WAHA GOWS image map.'}
    $envText=@('WAHA_API_KEY=sha512:'+ $hash,'WAHA_DASHBOARD_PASSWORD='+$dashboard,'WAHA_IMAGE='+$image) -join [Environment]::NewLine
    $envPath=[IO.Path]::GetTempFileName()
    try {
        [IO.File]::WriteAllText($envPath,$envText,[Text.UTF8Encoding]::new($false))
        $remote=Join-Path $script:ProjectRoot 'remote'
        Copy-ToServer $envPath $net.address $keyPath '/tmp/mibebi-waha.env'
        Copy-ToServer (Join-Path $remote 'docker-compose.yml') $net.address $keyPath '/tmp/mibebi-docker-compose.yml'
        Copy-ToServer (Join-Path $remote 'bootstrap.sh') $net.address $keyPath '/tmp/mibebi-bootstrap.sh'
        Copy-ToServer (Join-Path $remote 'deploy-waha.sh') $net.address $keyPath '/tmp/mibebi-deploy-waha.sh'
        Copy-ToServer (Join-Path $remote 'healthcheck.sh') $net.address $keyPath '/tmp/mibebi-healthcheck.sh'
        $null=Invoke-Ssh $net.address $keyPath 'sudo bash /tmp/mibebi-bootstrap.sh'
        $null=Invoke-Ssh $net.address $keyPath 'sudo install -m 0600 /tmp/mibebi-waha.env /opt/waha/.env && sudo install -m 0644 /tmp/mibebi-docker-compose.yml /opt/waha/docker-compose.yml && sudo install -m 0750 /tmp/mibebi-deploy-waha.sh /opt/waha/deploy-waha.sh && sudo install -m 0750 /tmp/mibebi-healthcheck.sh /opt/waha/healthcheck.sh && rm -f /tmp/mibebi-waha.env'
        Save-EncryptedWahaCredentials $apiKey $dashboard
        $null=Invoke-Ssh $net.address $keyPath 'sudo bash /opt/waha/deploy-waha.sh'
        $null=Invoke-Ssh $net.address $keyPath 'sudo bash /opt/waha/healthcheck.sh'
        $state.deploymentStatus='DEPLOYED_HEALTHY'; $state.serverPublicAddress=$net.address; $state.phase='Deploy'; Set-State $state
        Write-ProjectLog 'WAHA GOWS deployment passed health and unauthenticated API rejection checks.'
    } catch {
        $state.deploymentStatus='FAILED'; $state.phase='Deploy'; Set-State $state
        throw
    } finally { if(Test-Path $envPath){Remove-Item -LiteralPath $envPath -Force} }
}
Export-ModuleMember -Function *
