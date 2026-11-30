#Requires -Version 5.1
<#
.SYNOPSIS
    Upgrade semua paket winget yang punya update, dengan log dan laporan
    mana yang berhasil dan mana yang gagal.

.DESCRIPTION
    Wrapper untuk `winget upgrade --all` yang lebih enak dipakai:

    - Menampilkan dulu daftar paket yang punya update (mode -DryRun
      berhenti di sini, tanpa menginstal apa pun).
    - Meng-upgrade paket satu per satu, jadi satu paket yang gagal
      tidak menggagalkan paket lain, dan hasilnya tercatat per paket.
    - Mencatat semua langkah ke file log (default di folder temp).
    - Filter -Include / -Exclude (wildcard, dicocokkan ke Id dan Name)
      dan -Id (hanya paket tertentu).
    - Keluaran -AsJson / -ExportCsv untuk diolah lebih lanjut.

    Exit code: 0 = tidak ada update atau semua upgrade berhasil;
    1 = satu atau lebih upgrade gagal; 2 = error (winget tidak
    ditemukan / argumen salah / log tidak bisa ditulis).

    Butuh winget (Windows 10 1709+ / Windows 11, biasanya sudah
    terpasang bersama "App Installer" dari Microsoft Store).

.EXAMPLE
    PS> .\Update-WingetPackage.ps1 -DryRun
    Lihat dulu apa saja yang akan di-upgrade, tanpa menginstal.

.EXAMPLE
    PS> .\Update-WingetPackage.ps1 -AcceptAgreements
    Upgrade semua paket; setujui perjanjian sumber & paket otomatis.

.EXAMPLE
    PS> .\Update-WingetPackage.ps1 -Exclude '*Microsoft.*' -ExportCsv hasil.csv
    Upgrade semua kecuali paket Microsoft, simpan hasilnya ke CSV.
#>

[CmdletBinding()]
param(
    # Hanya upgrade paket yang Id-nya cocok (bisa diulang). Kalau kosong, semua paket.
    [string[]]$Id,

    # Hanya paket yang Id atau Name-nya cocok wildcard ini (bisa diulang).
    [string[]]$Include,

    # Lewati paket yang Id atau Name-nya cocok wildcard ini (bisa diulang).
    [string[]]$Exclude,

    # Hanya tampilkan daftar update, jangan menginstal apa pun.
    [switch]$DryRun,

    # Teruskan --accept-source-agreements dan --accept-package-agreements ke winget.
    [switch]$AcceptAgreements,

    # Jangan pakai --silent saat menginstal (tampilkan UI installer).
    [switch]$Interactive,

    # Path file log. Default: <temp>\winget-upgrade-YYYYMMdd-HHmmss.log
    [string]$LogPath,

    # Jangan menulis file log.
    [switch]$NoLog,

    # Keluarkan hasil sebagai JSON, bukan teks.
    [switch]$AsJson,

    # Simpan hasil per paket ke file CSV.
    [string]$ExportCsv,

    # Jangan tampilkan daftar paket, hanya ringkasan.
    [switch]$Quiet,

    # Path ke executable winget (untuk testing atau instalasi non-standar).
    [string]$WingetPath = 'winget'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:LogFile = $null

function Write-Log {
    param([string]$Message)
    $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$stamp] $Message"
    if ($script:LogFile) {
        try { Add-Content -LiteralPath $script:LogFile -Value $line -ErrorAction Stop }
        catch { Write-Warning "Tidak bisa menulis log ke $($script:LogFile): $($_.Exception.Message)" }
    }
    Write-Verbose $line
}

function Write-Info {
    param([string]$Message)
    Write-Log $Message
    if (-not $Quiet) { Write-Host $Message }
}

function Test-WildcardMatch {
    param([string]$Value, [string[]]$Patterns)
    foreach ($pattern in $Patterns) {
        if ($Value -like $pattern) { return $true }
    }
    return $false
}

function Get-AvailableUpgrade {
    param([string]$Winget)
    # `winget upgrade` (mode daftar) mencetak tabel:
    #   Name  Id  Version  Available  Source
    # dipisahkan garis "----". Baris yang tidak cocok pola tabel dilewati
    # (mis. "No applicable update found." kalau tidak ada update).
    $listArgs = @('upgrade')
    if ($AcceptAgreements) { $listArgs += '--accept-source-agreements' }
    $raw = & $Winget @listArgs 2>&1 | Out-String
    $listExit = $LASTEXITCODE
    Write-Log "winget upgrade (daftar) exit code: $listExit"
    if ($listExit -ne 0) {
        Write-Log "output winget: $raw"
        throw "winget upgrade gagal (exit code $listExit). Output: $($raw.Trim())"
    }

    $upgrades = @()
    $lines = $raw -split "`r?`n"
    foreach ($line in $lines) {
        if ($line -match '^\s*$') { continue }
        if ($line -match '^-+\s*$') { continue }
        if ($line -match '^\s*Name\s+Id\s+Version\s+Available\s+Source\s*$') { continue }
        # Kolom dipisah 2 spasi atau lebih; Name boleh mengandung spasi tunggal.
        if ($line -match '^(?<Name>.+?)\s{2,}(?<Id>\S+)\s{2,}(?<Version>\S+)\s{2,}(?<Available>\S+)\s{2,}(?<Source>\S+)\s*$') {
            $upgrades += [pscustomobject]@{
                Name             = $Matches.Name.Trim()
                Id               = $Matches.Id
                Version          = $Matches.Version
                AvailableVersion = $Matches.Available
                Source           = $Matches.Source
            }
        }
        else {
            Write-Log "baris daftar winget dilewati (tidak cocok pola tabel): $line"
        }
    }
    return @($upgrades)
}

function Invoke-PackageUpgrade {
    param(
        [string]$Winget,
        [pscustomobject]$Package
    )
    $upgradeArgs = @('upgrade', '--id', $Package.Id, '--exact')
    if (-not $Interactive) { $upgradeArgs += '--silent' }
    if ($AcceptAgreements) {
        $upgradeArgs += '--accept-source-agreements'
        $upgradeArgs += '--accept-package-agreements'
    }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $out = & $Winget @upgradeArgs 2>&1 | Out-String
    $code = $LASTEXITCODE
    $sw.Stop()
    Write-Log "upgrade $($Package.Id): exit $code ($([math]::Round($sw.Elapsed.TotalSeconds, 1)) dtk)"
    if ($code -ne 0) {
        Write-Log "output upgrade $($Package.Id): $($out.Trim())"
    }
    return [pscustomobject]@{
        Name             = $Package.Name
        Id               = $Package.Id
        FromVersion      = $Package.Version
        ToVersion        = $Package.AvailableVersion
        Status           = if ($code -eq 0) { 'Upgraded' } else { 'Failed' }
        ExitCode         = $code
        DurationSeconds  = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    }
}

# --- validasi awal ------------------------------------------------------------
if ($Id -and ($Include -or $Exclude)) {
    Write-Host 'Peringatan: -Id dipakai bersama -Include/-Exclude; semua filter diterapkan (irisan).' -ForegroundColor Yellow
}

$wingetCmd = Get-Command $WingetPath -ErrorAction SilentlyContinue
if (-not $wingetCmd) {
    Write-Host "ERROR: winget tidak ditemukan ('$WingetPath')." -ForegroundColor Red
    Write-Host 'winget terpasang bersama "App Installer" dari Microsoft Store (Windows 10 1709+ / Windows 11).'
    exit 2
}

if (-not $NoLog) {
    if (-not $LogPath) {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $LogPath = Join-Path ([System.IO.Path]::GetTempPath()) "winget-upgrade-$stamp.log"
    }
    try {
        New-Item -ItemType File -Force -Path $LogPath -ErrorAction Stop | Out-Null
        $script:LogFile = $LogPath
    }
    catch {
        Write-Host "ERROR: tidak bisa menulis file log '$LogPath': $($_.Exception.Message)" -ForegroundColor Red
        exit 2
    }
}

try {
    $wingetVersion = (& $WingetPath --version 2>&1 | Out-String).Trim()
}
catch {
    $wingetVersion = '(tidak bisa dibaca)'
}
Write-Log "winget-upgrade dimulai; winget $wingetVersion"

# --- daftar update ------------------------------------------------------------
try {
    $available = @(Get-AvailableUpgrade -Winget $WingetPath)
}
catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    Write-Log "ERROR: $($_.Exception.Message)"
    exit 2
}

$selected = @($available | Where-Object {
    $pkg = $_
    if ($Id -and $pkg.Id -notin $Id) { return $false }
    if ($Include -and -not ((Test-WildcardMatch $pkg.Id $Include) -or (Test-WildcardMatch $pkg.Name $Include))) { return $false }
    if ($Exclude -and ((Test-WildcardMatch $pkg.Id $Exclude) -or (Test-WildcardMatch $pkg.Name $Exclude))) { return $false }
    return $true
})
$skipped = $available.Count - $selected.Count
Write-Log "update tersedia: $($available.Count); dipilih: $($selected.Count); dilewati filter: $skipped"

if ($selected.Count -eq 0) {
    $message = if ($available.Count -eq 0) { 'Tidak ada update winget yang tersedia.' } else { 'Tidak ada paket yang cocok dengan filter.' }
    Write-Log $message
    if (-not $AsJson) { Write-Host $message -ForegroundColor Green }
    if ($AsJson) { @() | ConvertTo-Json -Depth 3 }
    if ($script:LogFile -and -not $AsJson) { Write-Host "Log: $($script:LogFile)" }
    exit 0
}

if (-not $Quiet -and -not $AsJson) {
    Write-Host ''
    Write-Host 'Paket yang akan di-upgrade:'
    $selected | Format-Table -AutoSize `
        @{ Label = 'Name'; Expression = { $_.Name } },
        @{ Label = 'Id'; Expression = { $_.Id } },
        @{ Label = 'Version'; Expression = { $_.Version } },
        @{ Label = 'Available'; Expression = { $_.AvailableVersion } } | Out-String | Write-Host
}

if ($DryRun) {
    Write-Info "Dry run: $($selected.Count) paket akan di-upgrade (tidak ada yang diinstal)."
    if ($AsJson) {
        $selected | ForEach-Object {
            [pscustomobject]@{
                Name = $_.Name; Id = $_.Id
                FromVersion = $_.Version; ToVersion = $_.AvailableVersion
                Status = 'Pending'; ExitCode = $null; DurationSeconds = $null
            }
        } | ConvertTo-Json -Depth 3
    }
    if ($script:LogFile -and -not $AsJson) { Write-Host "Log: $($script:LogFile)" }
    exit 0
}

# --- upgrade satu per satu ----------------------------------------------------
$results = @()
foreach ($pkg in $selected) {
    Write-Info "Upgrading $($pkg.Name) ($($pkg.Id)) $($pkg.Version) -> $($pkg.AvailableVersion) ..."
    $result = Invoke-PackageUpgrade -Winget $WingetPath -Package $pkg
    $results += $result
    if ($result.Status -eq 'Upgraded') {
        Write-Info "  OK $($pkg.Id) -> $($pkg.AvailableVersion)"
    }
    else {
        Write-Host "  GAGAL $($pkg.Id) (exit $($result.ExitCode))" -ForegroundColor Red
    }
}

$okCount = @($results | Where-Object { $_.Status -eq 'Upgraded' }).Count
$failCount = $results.Count - $okCount
$summary = "Selesai: $($results.Count) paket diproses, $okCount berhasil, $failCount gagal."
Write-Log $summary

if ($ExportCsv) {
    $results | Export-Csv -LiteralPath $ExportCsv -NoTypeInformation -Encoding UTF8
    Write-Log "hasil ditulis ke CSV: $ExportCsv"
}

if ($AsJson) {
    $results | ConvertTo-Json -Depth 3
}
else {
    Write-Host ''
    $results | Format-Table -AutoSize `
        @{ Label = 'Name'; Expression = { $_.Name } },
        @{ Label = 'Id'; Expression = { $_.Id } },
        @{ Label = 'From'; Expression = { $_.FromVersion } },
        @{ Label = 'To'; Expression = { $_.ToVersion } },
        @{ Label = 'Status'; Expression = { $_.Status } } | Out-String | Write-Host
    if ($failCount -eq 0) {
        Write-Host $summary -ForegroundColor Green
    }
    else {
        Write-Host $summary -ForegroundColor Yellow
        Write-Host 'Paket yang gagal:' -ForegroundColor Yellow
        $results | Where-Object { $_.Status -eq 'Failed' } | ForEach-Object {
            Write-Host "  - $($_.Id) (exit $($_.ExitCode))" -ForegroundColor Yellow
        }
    }
}

if ($script:LogFile -and -not $AsJson) { Write-Host "Log: $($script:LogFile)" }
if ($failCount -gt 0) { exit 1 } else { exit 0 }
