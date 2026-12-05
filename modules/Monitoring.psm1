$script:ProjectRoot=Split-Path $PSScriptRoot -Parent
function Invoke-Monitoring($Config) {
    $state=Get-State
    if (!$state.instanceId) { throw 'No VPS exists to monitor.' }
    if ($state.deploymentStatus -ne 'DEPLOYED_HEALTHY') { throw 'Monitoring starts only after WAHA deployment health checks succeed.' }
    $net=Get-InstancePublicAddress $state.instanceId
    $key=Join-Path $script:ProjectRoot $Config.sshPrivateKeyPath
    if ($state.monitoringStatus -eq 'RUNNING') {
        $check=Invoke-Ssh $net.address $key 'sudo bash -c ''if pgrep -f "^bash /usr/local/sbin/mibebi-monitor.sh" >/dev/null; then echo MONITOR_RUNNING; else echo MONITOR_DONE; fi'''
        if(($check -join "`n") -match 'MONITOR_RUNNING'){Write-Host "24-hour server monitoring is running since $($state.monitoringStartedAt).";return}
        $local=Join-Path $script:ProjectRoot 'reports\08-monitoring-metrics.csv'
        $copy=& scp -i $key -o BatchMode=yes -o StrictHostKeyChecking=accept-new ('ubuntu@'+$net.address+':/var/log/mibebi-monitor.csv') $local 2>&1
        if($LASTEXITCODE -ne 0){throw 'Monitoring process ended but metrics could not be downloaded.'}
        $state.monitoringStatus='COMPLETED';$state.monitoringCompletedAt=(Get-Date).ToUniversalTime().ToString('o');Set-State $state
        Write-ProjectLog 'Monitoring data downloaded after the remote process completed.'
        return
    }
    $source=Join-Path $script:ProjectRoot 'remote\monitor.sh'
    Copy-ToServer $source $net.address $key '/tmp/mibebi-monitor.sh'
    $null=Invoke-Ssh $net.address $key 'sudo install -m 0750 /tmp/mibebi-monitor.sh /usr/local/sbin/mibebi-monitor.sh'
    $pidText=Invoke-Ssh $net.address $key 'sudo bash -c ''nohup bash /usr/local/sbin/mibebi-monitor.sh 24 300 >/var/log/mibebi-monitor-launch.log 2>&1 </dev/null & echo $!'''
    $pidLine=@($pidText | Where-Object { [string]$_ -match '^\d+$' } | Select-Object -Last 1)
    if(!$pidLine){throw 'Remote monitoring did not return a process ID.'}
    $state.monitoringStatus='RUNNING';$state.monitoringStartedAt=(Get-Date).ToUniversalTime().ToString('o');$state.monitoringPid=[int]$pidLine[0];$state.phase='Monitor';Set-State $state
    Write-ProjectLog "24-hour monitoring started on the server; PID $($state.monitoringPid)."
}
Export-ModuleMember -Function *
