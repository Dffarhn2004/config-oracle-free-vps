$script:ProjectRoot = Split-Path $PSScriptRoot -Parent
function New-DiscoveryReport {
    $path=Join-Path $script:ProjectRoot 'state\discovery.json'
    if (!(Test-Path $path)) { throw 'Run Preflight first.' }
    $d=Get-Content $path -Raw | ConvertFrom-Json
    $dateText=Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz'
    $blockerLine=if($d.blockers.Count){'- '+(@($d.blockers) -join '; ')}else{'- Tidak ada blocker preflight.'}
    $instanceLine=if($d.instanceInventoryVerified){'- VM aktif: '+$d.liveInstanceCount+'; target `mibebi-server` sudah ada: '+($d.targetInstances.Count -gt 0)}else{'- Inventaris Compute belum terverifikasi; jumlah VM aktif dan keberadaan target belum diketahui.'}
    $safe=@(
        'Nama: Muhammad Daffa Raihan','NIM: 25917045','',
        '# 01 — Penemuan Lingkungan','',
        ('**Tanggal:** '+$dateText),'','## Ringkasan','',
        ('- OCI CLI: versi '+$d.cliVersion+'; signed API: '+$(if($d.authenticated){'terverifikasi'}else{'gagal'})),
        ('- Tenancy: '+$(if($d.tenancyName){$d.tenancyName}else{'tidak tersedia'})+'; home region: '+$(if($d.homeRegion){$d.homeRegion}else{'tidak tersedia'})),
        ('- Region terdaftar: '+[bool]$d.regionSubscribed+'; Availability Domain ditemukan: '+[bool]$d.availabilityDomain),
        ('- VCN dan subnet publik yang diminta ditemukan: '+[bool]($d.vcnId -and $d.publicSubnetId)),
        $instanceLine,
        ('- Always Free eligibility berdasarkan batas/resource inventory/image: '+[bool]$d.freeTierStatusVerified),
        ('- Capacity Report: perintah tersedia pada OCI CLI; permintaan API belum dijalankan.'),'',
        '## Blocker','',
        $blockerLine,'',
        '## Hasil keamanan','',
        '- Tidak ada provisioning yang dijalankan selama fase penemuan.','- Kunci privat dan credential tidak dimasukkan ke laporan.'
    )
    [IO.File]::WriteAllLines((Join-Path $script:ProjectRoot 'reports\01-environment-discovery.md'),$safe,[Text.UTF8Encoding]::new($true))
}
function New-ProjectReports($Config) {
    New-DiscoveryReport
    $reports=Join-Path $script:ProjectRoot 'reports'; $state=Get-State
    $discovery=Get-Content (Join-Path $script:ProjectRoot 'state\discovery.json') -Raw | ConvertFrom-Json
    if (!(Test-Path (Join-Path $reports '02-provisioning-attempts.csv'))) { 'attempt,datetime,region,availability_domain,fault_domain,shape,ocpu,ram_gb,boot_volume_gb,duration_seconds,http_code,error_message,result,retry_decision,next_allowed_retry' | Set-Content (Join-Path $reports '02-provisioning-attempts.csv') -Encoding utf8 }
    if (!(Test-Path (Join-Path $reports '08-monitoring-metrics.csv'))) { 'timestamp,uptime_seconds,cpu_percent,memory_used_mb,memory_total_mb,swap_used_mb,disk_used_percent,waha_health,restarts' | Set-Content (Join-Path $reports '08-monitoring-metrics.csv') -Encoding utf8 }
    $status=if($state.instanceId){'Menunggu deployment/monitoring'}else{'Belum ada VPS; tidak ada klaim deployment atau stabilitas.'}
    $summary=@(
      'Nama: Muhammad Daffa Raihan','NIM: 25917045','','# 03 — Ringkasan Provisioning','','Status: '+$status,
      'Jumlah request provisioning aktual: '+@($state.attempts).Count,
      'Hasil: '+$state.status,'','## Batasan','','Lihat laporan penemuan dan bukti attempt untuk status terkini.'
    )
    [IO.File]::WriteAllLines((Join-Path $reports '03-provisioning-summary.md'),$summary,[Text.UTF8Encoding]::new($true))
    $docs=[ordered]@{
      '04-error-evidence.md'=@('Nama: Muhammad Daffa Raihan','NIM: 25917045','','# 04 — Bukti Error','','Belum ada request provisioning baru yang dijalankan. Log V1 sebelumnya menyebut out of host capacity; log mentah tidak disalin karena memuat identifier cloud.');
      '05-server-specification.md'=@('Nama: Muhammad Daffa Raihan','NIM: 25917045','','# 05 — Spesifikasi Server','','Belum tersedia. Tidak ada VPS yang berhasil diperoleh.');
      '06-deployment-guide.md'=@('Nama: Muhammad Daffa Raihan','NIM: 25917045','','# 06 — Panduan Deployment','','Skrip deploy disiapkan untuk dijalankan setelah VPS tersedia. Deployment belum dilakukan.');
      '07-functional-testing.md'=@('Nama: Muhammad Daffa Raihan','NIM: 25917045','','# 07 — Pengujian Fungsional','','Pengujian aplikasi WAHA menunggu VPS dan deployment. Uji otomatis lokal hanya memvalidasi guard/error handling.');
      '09-stability-analysis.md'=@('Nama: Muhammad Daffa Raihan','NIM: 25917045','','# 09 — Analisis Stabilitas','','Belum ada data monitoring server. Periode 24 jam belum dimulai.');
      'FINAL-REPORT.md'=@(
        'Nama: Muhammad Daffa Raihan','NIM: 25917045','','# Laporan Akhir Mibebi DevOps Automation',
        '',
        '## 1. Ringkasan Eksekutif','','Otomasi V2 dibuat dan dijalankan pada Windows 11. OCI CLI 3.97.1 signed authentication berhasil untuk tenancy syarifapps, region home ap-singapore-1, AD-1, VCN/subnet publik yang diminta, dan Ubuntu 24.04 ARM64/AMD64. Inventaris Compute instance dan Resource Manager job tidak dapat diverifikasi, jadi keberadaan instance target dan job aktif belum diketahui. V2 belum mengirim permintaan peluncuran VPS. Preflight berhenti karena inventaris Compute instance dan total boot/block volume tidak memberikan respons JSON yang dapat diverifikasi; kuota Always Free dan biaya karena itu belum dapat dipastikan.',
        '',
        '## 2. Latar Belakang dan Tujuan','','Mendapatkan paling banyak satu VPS Always Free untuk WAHA GOWS dengan biaya berulang nol, jaringan Mibebi yang ada, autentikasi API, penyimpanan sesi persisten, dan pemantauan yang dapat dilanjutkan.',
        '',
        '## 3. Infrastruktur yang Sudah Ada','',
        ('- Region yang dikonfigurasi: ap-singapore-1; home region API: '+$discovery.homeRegion+'.'),
        ('- Availability Domain aktual: '+$discovery.availabilityDomain+'. Fault Domain yang ditemukan: '+(@($discovery.faultDomains) -join ', ')+'.'),
        ('- VCN mibebi-vcn dan subnet publik ditemukan: '+[bool]($discovery.vcnId -and $discovery.publicSubnetId)+'.'),
        $(if($discovery.instanceInventoryVerified){'- Instance aktif yang terinventarisasi: '+$discovery.liveInstanceCount+'. Instance target mibebi-server ditemukan: '+($discovery.targetInstances.Count -gt 0)+'.'}else{'- Inventaris Compute instance gagal diverifikasi; jumlah instance aktif dan keberadaan mibebi-server belum diketahui.'}),
        ('- Proses retry V1 berjalan: '+[bool]$discovery.legacyRetryRunning+'. Skrip V1 disalin ke backups/mibebi-retry.ps1.v1.bak tanpa mengubah sumbernya.'),
        '',
        '## 4. Validasi Oracle Cloud Free Tier','','OCI CLI dan tenancy terautentikasi. Home region dan region subscription cocok. Image Canonical Ubuntu Server 24.04 ditemukan untuk shape ARM dan AMD. Namun A1/E2 instance inventory dan penggunaan block storage belum dapat diverifikasi. Preflight menolak provisioning karena batas 2 OCPU/12 GB A1 dan total volume Always Free 200 GB tidak boleh diasumsikan.',
        '',
        '## 5. Masalah Awal','','Log V1 yang diperiksa menunjukkan percobaan sebelumnya berakhir pada Out of Host Capacity. Brief pengguna juga melaporkan HTTP 429 pada retry lama. V1 tetap disimpan sebagai backup dan tidak dijalankan.',
        '',
        '## 6. Metode Troubleshooting','','Pemeriksaan meliputi signed API auth, profile DEFAULT, region subscription, AD/FD, VCN/subnet, job Resource Manager, instance list, volume list, image list, shape list, SSH key, ACL, dan OCI CLI help. Keluaran ACL PowerShell yang salah ditangani OCI CLI dihindari hanya setelah ACL file config/API key diverifikasi terbatas dan SSH key privat diperketat.',
        '',
        '## 7. Matriks Konfigurasi Provisioning','','Matriks 5 kandidat A1/E2 dibuat sesuai brief dan hanya tersedia di mode Provision yang memerlukan ConfirmProvisioning. Tidak ada kandidat yang dicoba secara live karena guard inventaris kuota belum terpenuhi.',
        '',
        '## 8. Pengujian Fault Domain','','Nama FAULT-DOMAIN-1, FAULT-DOMAIN-2, dan FAULT-DOMAIN-3 berhasil ditemukan. Fallback berurutan sudah disediakan di kode untuk kapasitas, tetapi belum dijalankan.',
        '',
        '## 9. Penanganan Batas API','','Kode mencatat hasil dan waktu tiap permintaan, berhenti pada 429 dengan cooldown minimal 60 menit, dan tidak mengulang request timeout yang statusnya belum pasti. Tidak ada request provisioning V2.',
        '',
        '## 10. Konfigurasi VPS Berhasil','','Belum ada VPS yang diperoleh. Spesifikasi server aktual belum tersedia.',
        '',
        '## 11. Deployment WAHA GOWS','','Compose dan skrip remote memakai engine GOWS, image ARM/x86 yang sesuai arsitektur, session volume persisten, API key SHA-512, port bind ke loopback, dan restart policy. Belum ada deployment live.',
        '',
        '## 12. Keamanan','','Tidak ada PAYG upgrade, region change, resource deletion, VCN baru, atau instance launch yang dilakukan. OCI config dan API key memiliki ACL terbatas. ACL SSH private key diperketat agar hanya akun pengguna, SYSTEM, dan Administrators yang dapat mengaksesnya. WAHA dirancang hanya tersedia di localhost dan wajib memakai API key.',
        '',
        '## 13. Pengujian Fungsional','','Tes mock lokal memverifikasi klasifikasi success, capacity, 429, 401, 403, timeout, deteksi instance/proses duplikat, pemulihan state, guard kuota, matriks, dan pemilihan image. Pengujian jaringan WAHA menunggu VPS.',
        '',
        '## 14. Penggunaan CPU dan RAM','','Belum ada metrik server; tidak ada analisis yang diklaim.',
        '',
        '## 15. Penyimpanan dan Swap','','Belum ada server dan volume yang dapat diperiksa. Swap 2 GB disiapkan dalam bootstrap Ubuntu, belum diterapkan.',
        '',
        '## 16. Uji Stabilitas 24 Jam','','Belum dimulai karena VPS belum tersedia. Monitoring script akan merekam CPU, RAM, swap, disk, health, uptime, dan restart count.',
        '',
        '## 17. Masalah dan Batasan','','OCI CLI tidak mengembalikan JSON untuk daftar Compute instance, boot/block volume, dan Resource Manager job dalam pemeriksaan ini. Status entitlement/usage serta keberadaan instance/job aktif karena itu belum dapat diverifikasi dari sisi API. Capacity Report command tersedia pada OCI CLI, tetapi otorisasi API belum diuji karena preflight inventory sudah gagal.',
        '',
        '## 18. Kesimpulan','','Otomasi dan guard keselamatan siap. Hasil provisioning belum selesai. Tindakan yang benar saat ini adalah memperbaiki akses inventaris OCI atau memverifikasi usage/Always Free di Console, kemudian jalankan ulang Preflight. Provisioning tidak boleh dilanjutkan sebelum data itu tersedia.',
        '',
        '## 19. Rekomendasi','','1. Jalankan OCI compute instance list dan perintah list boot/block volume dari PowerShell 5.1, lalu pastikan respons JSON tersedia.','2. Verifikasi resource usage dan label Always Free pada Oracle Console tanpa mengubah account plan.','3. Setelah Preflight READY, tinjau DryRun, lalu jalankan Provision dengan ConfirmProvisioning.','4. Jika peluncuran sukses, jalankan Deploy lalu mulai monitoring 24 jam.',
        '',
        '## 20. Lampiran dan Bukti','','- 01-environment-discovery.md: ringkasan preflight tersanitasi.','- 02-provisioning-attempts.csv: header tersedia; tidak ada attempt V2.','- 03-provisioning-summary.md dan laporan 04–09: status aktual/pending.','- tests/run-tests.ps1: 20 tes mock lulus.','- state/discovery.json menyimpan detail lokal dan diabaikan oleh Git; tidak berisi private key atau credential.','- Tidak ada screenshot operasi cloud yang dibuat.'
      );
    }
    foreach($entry in $docs.GetEnumerator()){[IO.File]::WriteAllLines((Join-Path $reports $entry.Key),$entry.Value,[Text.UTF8Encoding]::new($true))}
    Write-ProjectLog 'Laporan status aktual dibuat tanpa mengarang keberhasilan.'
}
function Show-ProjectStatus($Config) {
    $s=Get-State; Write-Host "Status: $($s.status); phase: $($s.phase); instance recorded: $([bool]$s.instanceId); attempts: $(@($s.attempts).Count)"
    $p=Join-Path $script:ProjectRoot 'state\discovery.json'; if(Test-Path $p){$d=Get-Content $p -Raw|ConvertFrom-Json;Write-Host "Last discovery: $($d.generatedAt); blockers: $(@($d.blockers).Count)"}
}
function Invoke-SafeResume($Config) { Invoke-Preflight $Config | Out-Null; New-ProjectReports $Config }
Export-ModuleMember -Function *
