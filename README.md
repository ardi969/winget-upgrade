# winget-upgrade

Upgrade semua paket winget yang punya update — satu perintah, dengan
log dan laporan mana yang berhasil dan mana yang gagal. Wrapper yang
lebih enak dipakai daripada `winget upgrade --all` mentah.

`winget upgrade --all` berhenti di satu paket yang gagal dengan
pesan yang sulit dibaca, dan tidak meninggalkan jejak apa yang sudah
di-upgrade. Script ini meng-upgrade paket **satu per satu**, jadi
satu paket yang gagal tidak menggagalkan paket lain, dan hasilnya
tercatat per paket di layar, file log, dan (kalau diminta) CSV/JSON.

```text
PS> .\Update-WingetPackage.ps1 -DryRun

Paket yang akan di-upgrade:

Name          Id                Version Available
----          --                ------- ---------
Notepad++     Notepad++.Notepad++ 8.6.4   8.6.5
Git           Git.Git             2.44.0  2.45.1

Dry run: 2 paket akan di-upgrade (tidak ada yang diinstal).
Log: C:\Users\Hamdan\AppData\Local\Temp\winget-upgrade-20261130-093000.log
```

## Syarat

- Windows 10 (1709+) / Windows 11 dengan winget — biasanya sudah
  terpasang bersama "App Installer" dari Microsoft Store.
- Windows PowerShell 5.1 atau PowerShell 7+.
- Tidak butuh hak admin untuk sebagian besar paket, tapi beberapa
  installer tetap memintanya sendiri.

## Install

Tidak perlu install apa-apa, cukup unduh `Update-WingetPackage.ps1`:

```powershell
# kalau ExecutionPolicy memblokir script, sekali saja:
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

## Penggunaan

```powershell
.\Update-WingetPackage.ps1 [opsi]
```

| Opsi | Keterangan |
| --- | --- |
| `-DryRun` | Hanya tampilkan daftar update, jangan menginstal apa pun |
| `-Id ID` | Hanya upgrade paket dengan Id ini (bisa diulang) |
| `-Include POLA` | Hanya paket yang Id/Nama-nya cocok wildcard ini (bisa diulang) |
| `-Exclude POLA` | Lewati paket yang Id/Nama-nya cocok wildcard ini (bisa diulang) |
| `-AcceptAgreements` | Teruskan `--accept-source-agreements` dan `--accept-package-agreements` ke winget (tanpa ini winget bisa berhenti meminta persetujuan) |
| `-Interactive` | Jangan pakai `--silent` saat menginstal (tampilkan UI installer) |
| `-LogPath FILE` | Path file log (default: `<temp>\winget-upgrade-YYYYMMdd-HHmmss.log`) |
| `-NoLog` | Jangan menulis file log |
| `-AsJson` | Keluarkan hasil per paket sebagai JSON, bukan teks |
| `-ExportCsv FILE` | Simpan hasil per paket ke file CSV |
| `-Quiet` | Jangan tampilkan daftar paket, hanya ringkasan |
| `-WingetPath PATH` | Path ke executable winget (untuk testing / instalasi non-standar) |

## Contoh

```powershell
# Lihat dulu apa saja yang akan di-upgrade
.\Update-WingetPackage.ps1 -DryRun

# Upgrade semua paket
.\Update-WingetPackage.ps1 -AcceptAgreements

# Upgrade semua kecuali paket Microsoft
.\Update-WingetPackage.ps1 -Exclude '*Microsoft.*' -ExportCsv hasil.csv

# Hanya upgrade Git dan Notepad++
.\Update-WingetPackage.ps1 -Id Git.Git -Id Notepad++.Notepad++

# Hasil JSON untuk diolah lebih lanjut (mis. dijadwalkan lewat Task Scheduler)
.\Update-WingetPackage.ps1 -AsJson -Quiet | ConvertFrom-Json
```

Contoh output JSON:

```json
[
  {
    "Name": "Git",
    "Id": "Git.Git",
    "FromVersion": "2.44.0",
    "ToVersion": "2.45.1",
    "Status": "Upgraded",
    "ExitCode": 0,
    "DurationSeconds": 12.4
  },
  {
    "Name": "Contoh Gagal",
    "Id": "Vendor.FailingApp",
    "FromVersion": "3.0.2",
    "ToVersion": "3.1.0",
    "Status": "Failed",
    "ExitCode": 1,
    "DurationSeconds": 2.1
  }
]
```

## Exit code

| Kode | Arti |
| --- | --- |
| 0 | Tidak ada update, atau semua upgrade berhasil |
| 1 | Satu atau lebih upgrade gagal (yang lain tetap jalan) |
| 2 | Error (winget tidak ditemukan / argumen salah / log tidak bisa ditulis) |

Exit code 1 sengaja dipakai supaya script ini bisa dijadwalkan
(mis. lewat Task Scheduler) dan kegagalan tetap ketahuan dari
status tugasnya.

## Cara kerja

1. Jalankan `winget upgrade` (mode daftar) dan parse tabel
   `Name / Id / Version / Available / Source` — baris yang tidak
   cocok pola tabel dilewati dan dicatat di log (mis. pesan
   "No applicable update found.").
2. Terapkan filter `-Id`, `-Include`, `-Exclude` (wildcard
   PowerShell, dicocokkan ke Id dan Name).
3. Kalau `-DryRun`, berhenti di sini dan laporkan daftarnya.
4. Upgrade tiap paket satu per satu dengan
   `winget upgrade --id <Id> --exact --silent` (tanpa `--silent`
   kalau `-Interactive`), catat exit code dan durasi tiap paket.
5. Tulis ringkasan (jumlah berhasil/gagal + daftar yang gagal),
   file log lengkap, dan CSV/JSON kalau diminta.

Perjanjian sumber (`--accept-source-agreements`) diteruskan ke
perintah daftar hanya kalau `-AcceptAgreements` dipakai; perjanjian
paket (`--accept-package-agreements`) hanya diteruskan ke perintah
instal, juga hanya dengan `-AcceptAgreements`.

## Pengujian

```powershell
pwsh -NoProfile -File tests\smoke.ps1
```

Smoke test memakai `winget` palsu (`tests/mockbin/winget`) yang
meniru output tabel `winget upgrade` asli dan perilaku upgrade per
paket, lalu memeriksa: parsing tabel (termasuk nama ber-spasi),
mode `-DryRun` (tanpa instal), upgrade per paket (satu gagal tidak
menggagalkan yang lain), filter `-Include`/`-Exclude`/`-Id`,
output JSON dan CSV, file log, exit code 0/1/2, dan daftar kosong.

**Catatan pengujian:** script diuji di PowerShell 7.4.6 di Linux
(semua asersi smoke test lulus) dengan mock winget — parsing tabel
dan logika filter/upgrade-nya teruji, tapi **belum diuji di Windows
asli dengan winget sungguhan**. Format tabel winget bisa sedikit
berbeda antar versi winget; kalau ada baris yang tidak ter-parse,
script mencatatnya di log dan tetap melanjutkan. Kalau menemukan
perilaku berbeda di Windows, silakan laporkan lewat Issues.

## Lisensi

MIT — lihat [LICENSE](LICENSE).
