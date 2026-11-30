#Requires -Version 5.1
<#
.SYNOPSIS
    Smoke test Update-WingetPackage.ps1 memakai mock winget.

.DESCRIPTION
    Menjalankan script dengan `winget` palsu (tests/mockbin/winget)
    yang meniru output tabel `winget upgrade` asli dan perilaku
    upgrade per paket, lalu memeriksa: parsing tabel (termasuk nama
    ber-spasi), mode -DryRun (tanpa instal), upgrade per paket
    (satu gagal tidak menggagalkan yang lain), filter -Include /
    -Exclude / -Id, output JSON + CSV, file log, exit code 0/1/2,
    dan daftar kosong ("No applicable update found").

    Jalan di PowerShell 7 di Linux maupun di Windows. Di Linux, pwsh
    dicari dulu di PATH, kalau tidak ada dipakai ~/pwsh-test/pwsh.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$projectDir = Split-Path -Parent $scriptDir
$scriptPath = Join-Path $projectDir 'Update-WingetPackage.ps1'
$mockWinget = Join-Path $scriptDir 'mockbin/winget'

$pwsh = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
if (-not $pwsh) { $pwsh = Join-Path $HOME 'pwsh-test/pwsh' }
if (-not (Test-Path $pwsh)) {
    Write-Host 'FAIL pwsh tidak ditemukan (PATH maupun ~/pwsh-test/pwsh)'
    exit 1
}

$failures = 0
function Assert-True {
    param([bool]$Condition, [string]$Label, [string]$Detail = '')
    if ($Condition) { Write-Host "  OK   $Label" }
    else {
        Write-Host "  FAIL $Label $Detail"
        $script:failures++
    }
}
function Assert-Contains {
    param([string]$Output, [string]$Needle, [string]$Label)
    Assert-True ($Output -match [regex]::Escape($Needle)) $Label "(tidak ketemu: '$Needle')"
}

# pwsh di Linux menulis warning ke stdout saat stdout di-redirect;
# potong output JSON dari '[' pertama setelah membuang kode ANSI.
function Get-JsonOutput {
    param([string]$Raw)
    $clean = $Raw -replace "`e\[[0-9;]*m", ''
    $idx = $clean.IndexOf('[')
    if ($idx -lt 0) { return $null }
    return ($clean.Substring($idx) | ConvertFrom-Json)
}

$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('winget-upgrade-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $testRoot | Out-Null
try {
    $logPath = Join-Path $testRoot 'run.log'
    $csvPath = Join-Path $testRoot 'hasil.csv'

    Write-Host '== 1. -DryRun: daftar 4 paket, tanpa instal, exit 0 =='
    $out = & $pwsh -NoProfile -File $scriptPath -WingetPath $mockWinget -DryRun -LogPath $logPath 2>&1 | Out-String
    $code = $LASTEXITCODE
    Write-Host $out
    Assert-True ($code -eq 0) 'dry run: exit 0' "(dapat $code)"
    Assert-Contains $out 'My Spaced App' 'dry run: nama ber-spasi tampil'
    Assert-Contains $out 'Vendor.GoodApp' 'dry run: Vendor.GoodApp tampil'
    Assert-Contains $out 'Vendor.FailingApp' 'dry run: Vendor.FailingApp tampil'
    Assert-Contains $out 'Vendor.AnotherTool' 'dry run: Vendor.AnotherTool tampil'
    Assert-True ($out -notmatch 'Successfully installed') 'dry run: tidak ada instalasi'
    Assert-True (Test-Path $logPath) 'dry run: file log dibuat'
    $log = Get-Content $logPath -Raw
    Assert-Contains $log 'update tersedia: 4' 'log: 4 update tercatat'

    Write-Host '== 2. upgrade semua: 3 berhasil, 1 gagal, exit 1 =='
    $out = & $pwsh -NoProfile -File $scriptPath -WingetPath $mockWinget -LogPath $logPath -ExportCsv $csvPath 2>&1 | Out-String
    $code = $LASTEXITCODE
    Write-Host $out
    Assert-True ($code -eq 1) 'upgrade: exit 1 karena ada yang gagal' "(dapat $code)"
    Assert-Contains $out '3 berhasil, 1 gagal' 'upgrade: ringkasan 3 berhasil 1 gagal'
    Assert-Contains $out 'Vendor.FailingApp' 'upgrade: paket gagal disebut di ringkasan'
    Assert-True (Test-Path $csvPath) 'upgrade: file CSV dibuat'
    $csv = Import-Csv $csvPath
    Assert-True ($csv.Count -eq 4) 'CSV: 4 baris hasil' "(dapat $($csv.Count))"
    $failed = @($csv | Where-Object { $_.Status -eq 'Failed' })
    Assert-True ($failed.Count -eq 1 -and $failed[0].Id -eq 'Vendor.FailingApp') 'CSV: hanya FailingApp yang Failed'
    $upgraded = @($csv | Where-Object { $_.Status -eq 'Upgraded' })
    Assert-True ($upgraded.Count -eq 3) 'CSV: 3 paket Upgraded'
    $good = $csv | Where-Object { $_.Id -eq 'Vendor.GoodApp' }
    Assert-True ($good.FromVersion -eq '1.0.0' -and $good.ToVersion -eq '1.1.0') 'CSV: GoodApp 1.0.0 -> 1.1.0'

    Write-Host '== 3. -AsJson: hasil terstruktur =='
    $raw = & $pwsh -NoProfile -File $scriptPath -WingetPath $mockWinget -AsJson -LogPath $logPath 2>$null | Out-String
    $data = Get-JsonOutput -Raw $raw
    Assert-True ($null -ne $data) 'JSON: output bisa di-parse'
    Assert-True ($data.Count -eq 4) 'JSON: 4 hasil' "(dapat $($data.Count))"
    $failedJson = @($data | Where-Object { $_.Status -eq 'Failed' })
    Assert-True ($failedJson.Count -eq 1 -and $failedJson[0].Id -eq 'Vendor.FailingApp') 'JSON: FailingApp Failed'
    $spaced = $data | Where-Object { $_.Id -eq 'Vendor.SpacedApp' }
    Assert-True ($spaced.Name -eq 'My Spaced App' -and $spaced.Status -eq 'Upgraded') 'JSON: nama ber-spasi ter-parse benar'

    Write-Host '== 4. -Exclude: lewati paket gagal -> exit 0 =='
    $out = & $pwsh -NoProfile -File $scriptPath -WingetPath $mockWinget -Exclude '*Failing*' -LogPath $logPath 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 0) 'exclude: exit 0' "(dapat $LASTEXITCODE)"
    Assert-Contains $out '3 berhasil, 0 gagal' 'exclude: ringkasan 3 berhasil 0 gagal'
    Assert-True ($out -notmatch 'GAGAL Vendor.FailingApp') 'exclude: FailingApp tidak di-upgrade'

    Write-Host '== 5. -Include (wildcard nama) + -DryRun =='
    $out = & $pwsh -NoProfile -File $scriptPath -WingetPath $mockWinget -DryRun -Include '*Tool' -LogPath $logPath 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 0) 'include: exit 0' "(dapat $LASTEXITCODE)"
    Assert-Contains $out 'Vendor.AnotherTool' 'include: AnotherTool tampil'
    Assert-True ($out -notmatch 'Vendor.GoodApp') 'include: GoodApp tersaring'

    Write-Host '== 6. -Id: hanya satu paket =='
    $out = & $pwsh -NoProfile -File $scriptPath -WingetPath $mockWinget -Id 'Vendor.GoodApp' -LogPath $logPath 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 0) 'id: exit 0' "(dapat $LASTEXITCODE)"
    Assert-Contains $out '1 berhasil, 0 gagal' 'id: ringkasan 1 berhasil'
    Assert-True ($out -notmatch 'Vendor.AnotherTool') 'id: paket lain tidak diproses'

    Write-Host '== 7. daftar kosong -> exit 0 =='
    $env:MOCK_WINGET_EMPTY = '1'
    $out = & $pwsh -NoProfile -File $scriptPath -WingetPath $mockWinget -LogPath $logPath 2>&1 | Out-String
    $env:MOCK_WINGET_EMPTY = $null
    Assert-True ($LASTEXITCODE -eq 0) 'kosong: exit 0' "(dapat $LASTEXITCODE)"
    Assert-Contains $out 'Tidak ada update winget yang tersedia.' 'kosong: pesan tidak ada update'

    Write-Host '== 8. winget tidak ada -> exit 2 =='
    $out = & $pwsh -NoProfile -File $scriptPath -WingetPath '/tidak/ada/winget' -LogPath $logPath 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 2) 'winget hilang: exit 2' "(dapat $LASTEXITCODE)"
    Assert-Contains $out 'winget tidak ditemukan' 'winget hilang: pesan error jelas'
}
finally {
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -eq 0) {
    Write-Host "`nSMOKE TEST LULUS"
    exit 0
}
else {
    Write-Host "`nSMOKE TEST GAGAL ($failures kegagalan)"
    exit 1
}
