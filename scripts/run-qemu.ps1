# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
  Boots a Pardus 25 (yirmibes) RISC-V UEFI image on Windows using free open-source QEMU.
.EXAMPLE
  .\scripts\run-qemu.ps1 -ImagePath .\out\pardus25-riscv64-server-qemu-uefi.img
.EXAMPLE
  .\scripts\run-qemu.ps1 -ImagePath .\out\pardus25-riscv64-xfce-qemu-uefi.img -Graphic -MemoryMB 4096
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$ImagePath,

    [string]$FirmwareDir = ".\out\firmware",
    [int]$MemoryMB = 2048,
    [int]$Cpus = 4,
    [int]$SshPort = 2222,
    [switch]$Graphic
)

$ErrorActionPreference = "Stop"

# Locate qemu-system-riscv64.exe
$qemu = Get-Command qemu-system-riscv64.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
if (-not $qemu) {
    $defaultPath = "C:\Program Files\qemu\qemu-system-riscv64.exe"
    if (Test-Path $defaultPath) {
        $qemu = $defaultPath
    } else {
        Write-Error "qemu-system-riscv64.exe bulunamadi. Ucretsiz acik kaynak QEMU kurulumu icin: winget install --id SoftwareFreedomConservancy.QEMU"
    }
}

if (-not (Test-Path $ImagePath)) {
    Write-Error "Disk imaji bulunamadi: $ImagePath"
}

$codeFd = Join-Path $FirmwareDir "RISCV_VIRT_CODE.fd"
$varsFd = Join-Path $FirmwareDir "RISCV_VIRT_VARS.fd"

foreach ($f in @($codeFd, $varsFd)) {
    if (-not (Test-Path $f)) {
        Write-Error "Gerekli EDK2 UEFI firmware dosyasi bulunamadi: $f (CI ciktisindaki firmware/ klasorunu out/firmware/ icine koyun)"
    }
}

# Create a local writable copy of NVRAM vars
$varsWork = Join-Path $env:TEMP "pardus25-riscv-vars.fd"
if (-not (Test-Path $varsWork)) {
    Copy-Item $varsFd $varsWork
}

# QEMU virt,acpi=off uses OpenSBI fw_dynamic + EDK2 UEFI with clean Device Tree handoff to Linux 6.12
$argsList = @(
    "-machine", "virt,acpi=off",
    "-cpu", "rv64",
    "-smp", "$Cpus",
    "-m", "$MemoryMB",
    "-drive", "if=pflash,format=raw,unit=0,file=$codeFd,readonly=on",
    "-drive", "if=pflash,format=raw,unit=1,file=$varsWork",
    "-drive", "file=$ImagePath,format=raw,if=none,id=hd0",
    "-device", "virtio-blk-device,drive=hd0",
    "-netdev", "user,id=net0,hostfwd=tcp::$SshPort-:22",
    "-device", "virtio-net-device,netdev=net0"
)

if ($Graphic) {
    $argsList += @(
        "-device", "virtio-gpu-pci",
        "-device", "qemu-xhci",
        "-device", "usb-kbd",
        "-device", "usb-tablet",
        "-serial", "stdio"
    )
} else {
    $argsList += @("-nographic")
}

Write-Host "[*] Pardus 25 RISC-V QEMU baslatiliyor..." -ForegroundColor Cyan
Write-Host "    Image    : $ImagePath"
Write-Host "    SSH      : ssh -p $SshPort pardus@127.0.0.1  (parola: pardus)"
Write-Host "    Cikmak   : Ctrl+A sonra X" -ForegroundColor Yellow
& $qemu @argsList
