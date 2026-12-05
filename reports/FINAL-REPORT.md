Nama: Muhammad Daffa Raihan
NIM: 25917045

# Laporan Akhir Mibebi DevOps Automation

## 1. Ringkasan Eksekutif

Otomasi V2 dibuat dan dijalankan pada Windows 11. OCI CLI 3.97.1 signed authentication berhasil untuk tenancy syarifapps, region home ap-singapore-1, AD-1, VCN/subnet publik yang diminta, dan Ubuntu 24.04 ARM64/AMD64. Inventaris Compute instance dan Resource Manager job tidak dapat diverifikasi, jadi keberadaan instance target dan job aktif belum diketahui. V2 belum mengirim permintaan peluncuran VPS. Preflight berhenti karena inventaris Compute instance dan total boot/block volume tidak memberikan respons JSON yang dapat diverifikasi; kuota Always Free dan biaya karena itu belum dapat dipastikan.

## 2. Latar Belakang dan Tujuan

Mendapatkan paling banyak satu VPS Always Free untuk WAHA GOWS dengan biaya berulang nol, jaringan Mibebi yang ada, autentikasi API, penyimpanan sesi persisten, dan pemantauan yang dapat dilanjutkan.

## 3. Infrastruktur yang Sudah Ada

- Region yang dikonfigurasi: ap-singapore-1; home region API: ap-singapore-1.
- Availability Domain aktual: iGsL:AP-SINGAPORE-1-AD-1. Fault Domain yang ditemukan: FAULT-DOMAIN-1, FAULT-DOMAIN-2, FAULT-DOMAIN-3.
- VCN mibebi-vcn dan subnet publik ditemukan: True.
- Inventaris Compute instance gagal diverifikasi; jumlah instance aktif dan keberadaan mibebi-server belum diketahui.
- Proses retry V1 berjalan: False. Skrip V1 disalin ke backups/mibebi-retry.ps1.v1.bak tanpa mengubah sumbernya.

## 4. Validasi Oracle Cloud Free Tier

OCI CLI dan tenancy terautentikasi. Home region dan region subscription cocok. Image Canonical Ubuntu Server 24.04 ditemukan untuk shape ARM dan AMD. Namun A1/E2 instance inventory dan penggunaan block storage belum dapat diverifikasi. Preflight menolak provisioning karena batas 2 OCPU/12 GB A1 dan total volume Always Free 200 GB tidak boleh diasumsikan.

## 5. Masalah Awal

Log V1 yang diperiksa menunjukkan percobaan sebelumnya berakhir pada Out of Host Capacity. Brief pengguna juga melaporkan HTTP 429 pada retry lama. V1 tetap disimpan sebagai backup dan tidak dijalankan.

## 6. Metode Troubleshooting

Pemeriksaan meliputi signed API auth, profile DEFAULT, region subscription, AD/FD, VCN/subnet, job Resource Manager, instance list, volume list, image list, shape list, SSH key, ACL, dan OCI CLI help. Keluaran ACL PowerShell yang salah ditangani OCI CLI dihindari hanya setelah ACL file config/API key diverifikasi terbatas dan SSH key privat diperketat.

## 7. Matriks Konfigurasi Provisioning

Matriks 5 kandidat A1/E2 dibuat sesuai brief dan hanya tersedia di mode Provision yang memerlukan ConfirmProvisioning. Tidak ada kandidat yang dicoba secara live karena guard inventaris kuota belum terpenuhi.

## 8. Pengujian Fault Domain

Nama FAULT-DOMAIN-1, FAULT-DOMAIN-2, dan FAULT-DOMAIN-3 berhasil ditemukan. Fallback berurutan sudah disediakan di kode untuk kapasitas, tetapi belum dijalankan.

## 9. Penanganan Batas API

Kode mencatat hasil dan waktu tiap permintaan, berhenti pada 429 dengan cooldown minimal 60 menit, dan tidak mengulang request timeout yang statusnya belum pasti. Tidak ada request provisioning V2.

## 10. Konfigurasi VPS Berhasil

Belum ada VPS yang diperoleh. Spesifikasi server aktual belum tersedia.

## 11. Deployment WAHA GOWS

Compose dan skrip remote memakai engine GOWS, image ARM/x86 yang sesuai arsitektur, session volume persisten, API key SHA-512, port bind ke loopback, dan restart policy. Belum ada deployment live.

## 12. Keamanan

Tidak ada PAYG upgrade, region change, resource deletion, VCN baru, atau instance launch yang dilakukan. OCI config dan API key memiliki ACL terbatas. ACL SSH private key diperketat agar hanya akun pengguna, SYSTEM, dan Administrators yang dapat mengaksesnya. WAHA dirancang hanya tersedia di localhost dan wajib memakai API key.

## 13. Pengujian Fungsional

Tes mock lokal memverifikasi klasifikasi success, capacity, 429, 401, 403, timeout, deteksi instance/proses duplikat, pemulihan state, guard kuota, matriks, dan pemilihan image. Pengujian jaringan WAHA menunggu VPS.

## 14. Penggunaan CPU dan RAM

Belum ada metrik server; tidak ada analisis yang diklaim.

## 15. Penyimpanan dan Swap

Belum ada server dan volume yang dapat diperiksa. Swap 2 GB disiapkan dalam bootstrap Ubuntu, belum diterapkan.

## 16. Uji Stabilitas 24 Jam

Belum dimulai karena VPS belum tersedia. Monitoring script akan merekam CPU, RAM, swap, disk, health, uptime, dan restart count.

## 17. Masalah dan Batasan

OCI CLI tidak mengembalikan JSON untuk daftar Compute instance, boot/block volume, dan Resource Manager job dalam pemeriksaan ini. Status entitlement/usage serta keberadaan instance/job aktif karena itu belum dapat diverifikasi dari sisi API. Capacity Report command tersedia pada OCI CLI, tetapi otorisasi API belum diuji karena preflight inventory sudah gagal.

## 18. Kesimpulan

Otomasi dan guard keselamatan siap. Hasil provisioning belum selesai. Tindakan yang benar saat ini adalah memperbaiki akses inventaris OCI atau memverifikasi usage/Always Free di Console, kemudian jalankan ulang Preflight. Provisioning tidak boleh dilanjutkan sebelum data itu tersedia.

## 19. Rekomendasi

1. Jalankan OCI compute instance list dan perintah list boot/block volume dari PowerShell 5.1, lalu pastikan respons JSON tersedia.
2. Verifikasi resource usage dan label Always Free pada Oracle Console tanpa mengubah account plan.
3. Setelah Preflight READY, tinjau DryRun, lalu jalankan Provision dengan ConfirmProvisioning.
4. Jika peluncuran sukses, jalankan Deploy lalu mulai monitoring 24 jam.

## 20. Lampiran dan Bukti

- 01-environment-discovery.md: ringkasan preflight tersanitasi.
- 02-provisioning-attempts.csv: header tersedia; tidak ada attempt V2.
- 03-provisioning-summary.md dan laporan 04â€“09: status aktual/pending.
- tests/run-tests.ps1: 20 tes mock lulus.
- state/discovery.json menyimpan detail lokal dan diabaikan oleh Git; tidak berisi private key atau credential.
- Tidak ada screenshot operasi cloud yang dibuat.
