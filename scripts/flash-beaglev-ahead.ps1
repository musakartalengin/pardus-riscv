# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
  Flashes Pardus 25 (yirmibes) RISC-V onto BeagleV-Ahead eMMC via free open-source Android fastboot.
.EXAMPLE
  .\scripts\flash-beaglev-ahead.ps1 -DeployDir .\out\beaglev-ahead-server
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$DeployDir
)

$ErrorActionPreference = "Stop"

$fastboot = Get-Command fastboot.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
if (-not $fastboot) {
    Write-Error "fastboot.exe bulunamadi. Ucretsiz acik kaynak kurulum: winget install --id Google.PlatformTools"
}

$uboot = Join-Path $DeployDir "u-boot-with-spl.bin"
$boot  = Join-Path $DeployDir "boot.ext4"
$root  = Join-Path $DeployDir "root.ext4"

foreach ($f in @($uboot, $boot, $root)) {
    if (-not (Test-Path $f)) {
        Write-Error "Eksik BeagleV-Ahead dosyasi: $f"
    }
}

Write-Host "[*] Bagli fastboot cihazlari kontrol ediliyor..." -ForegroundColor Cyan
$devices = & $fastboot devices
if (-not $devices) {
    Write-Error "Hicbir fastboot cihazi algilanmadi. BeagleV-Ahead USB Boot butonuna basili tutup USB-C ile baglayin."
}
Write-Host $devices

Write-Warning "DIKKAT: Bu islem BeagleV-Ahead uzerindeki eMMC bellegini tamamen bicimlendirecek ve Pardus 25 RISC-V yazacaktir!"
$ans = Read-Host "Devam etmek icin 'EVET' yazin"
if ($ans -ne "EVET") {
    Write-Host "Islem iptal edildi."
    exit 0
}

Write-Host "[1/6] RAM uzerine U-Boot SPL yukleniyor..." -ForegroundColor Cyan
& $fastboot flash ram $uboot
& $fastboot reboot
Write-Host "[2/6] Kartin fastboot modunda yeniden baslamasi bekleniyor (10 sn)..." -ForegroundColor Yellow
Start-Sleep -Seconds 10

Write-Host "[3/6] eMMC bolum tablosu olusturuluyor (oem format)..." -ForegroundColor Cyan
& $fastboot oem format

Write-Host "[4/6] U-Boot yaziliyor..." -ForegroundColor Cyan
& $fastboot flash uboot $uboot

Write-Host "[5/6] Boot bolumu (OpenSBI + Linux 6.12 + DTB + extlinux) yaziliyor..." -ForegroundColor Cyan
& $fastboot flash boot $boot

Write-Host "[6/6] Pardus 25 RISC-V kok dosya sistemi (root.ext4) yaziliyor..." -ForegroundColor Cyan
& $fastboot flash root $root

Write-Host "[+] Yazdirma tamamlandi! Kart yeniden baslatiliyor..." -ForegroundColor Green
& $fastboot reboot
Write-Host "    UART Seri Konsol: 115200 8N1 | Kullanici: pardus | Parola: pardus" -ForegroundColor Green
