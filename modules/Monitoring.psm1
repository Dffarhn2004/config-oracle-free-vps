$script:ProjectRoot=Split-Path $PSScriptRoot -Parent
function Invoke-Monitoring($Config) {
    $state=Get-State
    if(!$state.instanceId){throw 'No reconciled VPS to monitor.'}
    if($state.deploymentStatus -ne 'DEPLOYED_HEALTHY'){throw 'Verify WAHA deployment before monitoring.'}
    $net=Get-InstancePublicAddress $state.instanceId
    $key=Join-Path $script:ProjectRoot $Config.sshPrivateKeyPath
    Assert-SshPrivateKeyAcl $key|Out-Null
    $source=Join-Path $script:ProjectRoot 'remote\monitor.sh'
    $remoteStatus=((Invoke-Ssh $net.address $key 'if sudo test -x /usr/local/sbin/mibebi-monitor.sh; then sudo bash /usr/local/sbin/mibebi-monitor.sh status; else echo NOT_STARTED; fi')|Select-Object -Last 1).Trim()
    if($remoteStatus -eq 'NOT_STARTED'){
        $stage=((Invoke-Ssh $net.address $key 'umask 077; mktemp -d /tmp/mibebi.XXXXXXXX')|Select-Object -Last 1).Trim()
        if($stage -notmatch '^/tmp/mibebi\.[A-Za-z0-9]+$'){throw 'Unexpected staging path.'}
        try{
            Copy-ToServer $source $net.address $key "$stage/monitor.sh"
            $null=Invoke-Ssh $net.address $key "sudo install -m 0750 '$stage/monitor.sh' /usr/local/sbin/mibebi-monitor.sh"
            $remoteStatus=((Invoke-Ssh $net.address $key "sudo bash /usr/local/sbin/mibebi-monitor.sh install $([int]$Config.monitoringDurationHours)")|Select-Object -Last 1).Trim()
        }finally{try{$null=Invoke-Ssh $net.address $key "rm -rf -- '$stage'"}catch{}}
    }
    if($remoteStatus -notin @('RUNNING','COMPLETED','INCOMPLETE')){throw "Unknown remote monitoring status: $remoteStatus"}
    $lines=Invoke-Ssh $net.address $key 'sudo cat /var/lib/mibebi-monitor/metrics.csv'
    $local=Join-Path $script:ProjectRoot 'reports\08-monitoring-metrics.csv'
    [IO.File]::WriteAllLines($local,[string[]]@($lines),[Text.UTF8Encoding]::new($true))
    $rows=@(Import-Csv -LiteralPath $local)
    $started=((Invoke-Ssh $net.address $key 'sudo cat /var/lib/mibebi-monitor/started')|Select-Object -Last 1).Trim()
    $state.monitoringStartedAt=[DateTimeOffset]::FromUnixTimeSeconds([long]$started).UtcDateTime.ToString('o')
    $duration=0;$maxGap=0
    if($rows.Count -ge 2){
        $duration=[long]$rows[-1].epoch-[long]$rows[0].epoch
        for($i=1;$i -lt $rows.Count;$i++){$maxGap=[math]::Max($maxGap,([long]$rows[$i].epoch-[long]$rows[$i-1].epoch))}
    }
    if($remoteStatus -eq 'COMPLETED' -and ($duration -lt $Config.monitoringDurationHours*3600 -or $rows.Count -lt [math]::Floor($Config.monitoringDurationHours*12*0.95) -or $maxGap -gt 900)){$remoteStatus='INCOMPLETE'}
    $state.monitoringStatus=$remoteStatus;$state.phase='Monitor'
    $state | Add-Member -Force -NotePropertyName monitoringEvidence -NotePropertyValue ([pscustomobject]@{samples=$rows.Count;durationSeconds=$duration;maxGapSeconds=$maxGap})
    if($remoteStatus -eq 'COMPLETED'){$state.monitoringCompletedAt=(Get-Date).ToUniversalTime().ToString('o')}
    Set-State $state
    Write-ProjectLog "Monitoring $remoteStatus; samples=$($rows.Count), actual span seconds=$duration. WhatsApp pairing and message tests remain separate."
}
Export-ModuleMember -Function *
