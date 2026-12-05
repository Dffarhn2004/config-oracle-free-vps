$script:ProjectRoot=Split-Path $PSScriptRoot -Parent
function Write-Report([string]$Name,[string[]]$Lines){
    $dir=Join-Path $script:ProjectRoot 'reports'
    New-Item -ItemType Directory -Force -Path $dir|Out-Null
    if($Name.EndsWith('.md')){
        $identity=@(Get-Content -LiteralPath (Join-Path $script:ProjectRoot 'README.md') | Where-Object {$_ -match '^(Nama|NIM):'} | Select-Object -First 2)
        if($identity.Count){$Lines=$identity+@('')+$Lines}
    }
    [IO.File]::WriteAllLines((Join-Path $dir $Name),$Lines,[Text.UTF8Encoding]::new($true))
}
function Get-ReportDiscovery {
    $path=Join-Path $script:ProjectRoot 'state\discovery.json'
    if(Test-Path -LiteralPath $path){return Get-Content -LiteralPath $path -Raw|ConvertFrom-Json}
    return $null
}
function New-DiscoveryReport {
    $d=Get-ReportDiscovery
    if(!$d){Write-Report '01-environment-discovery.md' @('# Penemuan Lingkungan','Belum ada snapshot preflight.');return}
    $lines=@('# Penemuan Lingkungan','',"Waktu snapshot: $($d.generatedAt)","OCI CLI: $($d.cliVersion)","Autentikasi: $($d.authenticated)","Home region: $($d.homeRegion)","Region subscribed: $($d.regionSubscribed)","Availability Domain ditemukan: $([bool]$d.availabilityDomain)","VCN/subnet ditemukan: $([bool]($d.vcnId -and $d.publicSubnetId))","Inventaris instance terverifikasi: $($d.instanceInventoryVerified)","Inventaris job terverifikasi: $($d.jobInventoryVerified)","Inventaris storage terverifikasi: $($d.storage.verified)","Konfirmasi operator Free Tier: $($d.accountSubscriptionVerified)","Eligibility gabungan: $($d.freeTierStatusVerified)",'','## Blocker')
    foreach($b in @($d.blockers)){if($b){$lines+=('- '+(Get-SanitizedError $b))}}
    Write-Report '01-environment-discovery.md' $lines
}
function New-ProjectReports($Config) {
    New-DiscoveryReport
    $s=Get-State;$d=Get-ReportDiscovery
    $attempts=@($s.attempts)
    $accepted=@($attempts | Where-Object result -eq 'SUCCEEDED').Count
    $cap=@($attempts | Where-Object httpCode -eq 500).Count
    $rate=@($attempts | Where-Object httpCode -eq 429).Count
    $summary=@('# Ringkasan Provisioning','',"Status lokal: $($s.status)","Phase: $($s.phase)","Region yang dikonfigurasi: $($Config.region)","Percobaan tercatat: $($attempts.Count)","Launch diterima: $accepted","Capacity failure: $cap","HTTP 429: $rate","Instance tercatat: $([bool]$s.instanceId)","Cooldown berikutnya: $($s.nextAllowedRequestAt)",'','Launch diterima bukan bukti instance sudah RUNNING atau WAHA stabil.')
    if($s.pendingLaunch){$summary+='Ada intent request yang belum terselesaikan. Jangan membuat VPS baru sebelum rekonsiliasi.'}
    foreach($o in @($s.candidateOutcomes)){if($o){$summary+=("- "+$o.key+": "+$o.result+" — "+(Get-SanitizedError $o.reason))}}
    Write-Report '03-provisioning-summary.md' $summary
    $err=@('# Bukti Error','')
    foreach($a in $attempts){if($a.error){$err+=("- Attempt "+$a.attempt+" ["+$a.httpCode+"]: "+(Get-SanitizedError $a.error))}}
    if($err.Count -eq 2){$err+='Tidak ada error provisioning yang tercatat pada state saat ini.'}
    Write-Report '04-error-evidence.md' $err
    $csv=Join-Path $script:ProjectRoot 'reports\02-provisioning-attempts.csv'
    if($attempts.Count){
        $attempts | ForEach-Object {[pscustomobject]@{attempt=$_.attempt;datetime=$_.startedAt;region=$_.region;availability_domain=$_.availabilityDomain;fault_domain=$_.faultDomain;shape=$_.shape;ocpu=$_.ocpus;ram_gb=$_.memoryGB;boot_volume_gb=$_.bootVolumeGB;duration_seconds=$_.durationSeconds;http_code=$_.httpCode;error_message=(Get-SanitizedError $_.error);result=$_.result;retry_decision=$_.retryDecision;next_allowed_retry=$_.nextAllowedAt}} | Export-Csv -LiteralPath $csv -Encoding utf8 -NoTypeInformation
    }elseif(!(Test-Path $csv)){Write-Report '02-provisioning-attempts.csv' @('attempt,datetime,region,availability_domain,fault_domain,shape,ocpu,ram_gb,boot_volume_gb,duration_seconds,http_code,error_message,result,retry_decision,next_allowed_retry')}
    $spec=@('# Spesifikasi Server','')
    if($s.serverSpecification){$spec+=@("Shape: $($s.serverSpecification.shape)","OCPU: $($s.serverSpecification.ocpus)","RAM GB: $($s.serverSpecification.memoryGB)","Architecture: $($s.serverSpecification.architecture)")}
    elseif($s.instanceId){$spec+='Launch tercatat; spesifikasi aktual menunggu verifikasi instance RUNNING.'}else{$spec+='Belum ada instance yang tercatat.'}
    Write-Report '05-server-specification.md' $spec
    Write-Report '06-deployment-guide.md' @('# Deployment WAHA','',"Status deployment: $($s.deploymentStatus)",'Image GOWS harus lolos pemeriksaan arsitektur dan dipin menggunakan digest.','Akses awal melalui SSH tunnel; HTTPS publik hanya setelah tunnel/DNS yang sah tersedia.')
    $functional=@('# Pengujian Fungsional','',"Status health/API deployment: $($s.deploymentStatus)")
    if($s.deploymentVerifiedAt){$functional+="Verifikasi health dan API tercatat pada $($s.deploymentVerifiedAt)."}
    $functional+='Pairing, pengiriman/penerimaan pesan, pemulihan sesi, dan reboot harus memiliki bukti tersendiri. Tidak dianggap lulus hanya karena container sehat.'
    Write-Report '07-functional-testing.md' $functional
    $metricsPath=Join-Path $script:ProjectRoot 'reports\08-monitoring-metrics.csv'
    $rows=@();if(Test-Path $metricsPath){$rows=@(Import-Csv -LiteralPath $metricsPath)}
    $stability=@('# Analisis Stabilitas','',"Status monitoring: $($s.monitoringStatus)","Jumlah sampel lokal: $($rows.Count)")
    if($s.monitoringEvidence){$stability+=@("Rentang pengamatan aktual (detik): $($s.monitoringEvidence.durationSeconds)","Gap maksimum (detik): $($s.monitoringEvidence.maxGapSeconds)")}
    if($rows.Count){
        foreach($metric in @('cpu_percent','memory_used_mb','swap_used_mb','disk_used_percent')){
            $values=@($rows | ForEach-Object {if($_.$metric -match '^\d+(\.\d+)?$'){[double]::Parse($_.$metric,[Globalization.CultureInfo]::InvariantCulture)}})
            if($values.Count){$m=$values|Measure-Object -Average -Maximum;$stability+=("$metric : rata-rata "+[math]::Round($m.Average,2)+", maksimum "+$m.Maximum)}
        }
        $down=@($rows|Where-Object waha_health -eq 'down').Count
        $stability+="Sampel health down: $down"
    }else{$stability+='Belum ada data monitoring yang diunduh.'}
    if($s.monitoringStatus -ne 'COMPLETED'){$stability+='Durasi dan kelengkapan 24 jam belum terverifikasi.'}
    Write-Report '09-stability-analysis.md' $stability
    $final=@('# Laporan Mibebi DevOps Automation','',"Waktu laporan UTC: $((Get-Date).ToUniversalTime().ToString('o'))",'','## Tujuan','Mendapatkan satu VPS Always Free untuk WAHA GOWS.','')
    $final+=@('## Infrastruktur dan validasi','Lihat 01-environment-discovery.md untuk snapshot aktual.','')+$summary+@('')+$spec+@('')+$functional+@('')+$stability+@('','## Kesimpulan')
    if($s.instanceId -and $s.deploymentStatus -eq 'DEPLOYED_HEALTHY' -and $s.monitoringStatus -eq 'COMPLETED'){$final+='Infrastructure health dan cakupan monitoring tercatat. Kelulusan pengujian pesan dan HTTPS memerlukan bukti tambahan.'}
    else{$final+='Pekerjaan belum memenuhi seluruh definisi selesai. Lanjutkan fase yang tertunda sesuai state dan guard keamanan.'}
    Write-Report 'FINAL-REPORT.md' $final
    Write-ProjectLog 'Evidence-based reports generated.'
}
function Show-ProjectStatus($Config){
    $s=Get-State
    Write-Host "Status: $($s.status); phase: $($s.phase); attempts: $(@($s.attempts).Count); recorded instance: $([bool]$s.instanceId)"
    Write-Host "Deployment: $($s.deploymentStatus); monitoring: $($s.monitoringStatus); cooldown: $($s.nextAllowedRequestAt)"
    if($s.pendingLaunch){Write-Host 'Unresolved launch intent: inspect OCI before retry.'}
}
Export-ModuleMember -Function *
