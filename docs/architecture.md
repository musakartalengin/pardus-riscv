# Mimari ve Önyükleme Tasarımı

## 1. İki Katmanlı Paket Mimarisi

Pardus 25 (`yirmibes`), Debian 13 ("Trixie") üzerine kurulu bir dağıtım katmanıdır:

1. **Taban Katman (`Debian 13 Trixie riscv64`):** ~66.169 adet resmi `riscv64` (RVA20U64 / RV64GC) paketi, Linux 6.12 LTS çekirdeği, OpenSBI, GRUB2 EFI, systemd, XFCE 4.20, GNOME 48, Firefox ESR ve LibreOffice.
2. **Pardus Katmanı (`yirmibes-riscv64`):**
   * `depo.pardus.org.tr/pardus` (`yirmibes/main` + `yirmibes/contrib`) içindeki tüm mimari bağımsız (`Architecture: all`) Pardus paketleri.
   * `deb-src http://depo.pardus.org.tr/pardus yirmibes main` üzerinden `riscv64` için yeniden derlenen 17 mimariye bağımlı kaynak paket + `riscv64` uyumlu `base-files` (`usr-merge` `/lib -> usr/lib`, `/lib64` olmadan temiz RISC-V düzeni).

## 2. Hedef Önyükleme Zincirleri

### A. QEMU `virt` (RISC-V BRS / UEFI)
```text
QEMU virt ROM
  -> OpenSBI fw_jump.bin (M-Mode)
  -> EDK2 UEFI (RISCV_VIRT_CODE.fd)
  -> GRUB2 EFI (/EFI/BOOT/BOOTRISCV64.EFI + pardus-bilge-grub-theme)
  -> Linux 6.12 (linux-image-riscv64) + initrd.img
  -> systemd -> Pardus 25 (yirmibes) riscv64
```

### B. BeagleV-Ahead (T-Head TH1520 Quad-Core Xuantie C910)
```text
TH1520 BootROM
  -> U-Boot SPL + U-Boot (u-boot-with-spl.bin)
  -> Companion Firmware (light_aon_fpga.bin, light_c906_audio.bin)
  -> OpenSBI (fw_dynamic.bin, revyos/thead-opensbi)
  -> extlinux/extlinux.conf (/dev/mmcblk0p2 boot.ext4)
  -> Mainline Linux 6.12 LTS (Image + th1520-beaglev-ahead.dtb, CONFIG_ARCH_THEAD=y)
  -> systemd -> Pardus 25 (yirmibes) riscv64 (/dev/mmcblk0p3 root.ext4)
```

## 3. Bilinen Donanım Notları (TH1520)

* TH1520 çekirdekleri `RV64GC` + `XTheadMae`/`XTheadCmo`/`XTheadPmu` donanım uzantılarını kullanır; Linux 6.12 LTS çekirdeğinde `CONFIG_ARCH_THEAD=y` ve ilgili `CONFIG_ERRATA_THEAD_*` seçenekleri açıktır.
* `CONFIG_ARCH_R9A07G043` seçeneği TH1520 üzerinde `CONFIG_DMA_GLOBAL_POOL` aracılığıyla SDHCI ADMA'yı bozduğu için çekirdek yapılandırmasında (`configs/beaglev-ahead/kernel-th1520.fragment`) özellikle kapalı tutulur.
