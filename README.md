# Pardus 25 ("yirmibes") RISC-V (`riscv64`) Port Projesi

Türkiye'nin millî işletim sistemi **Pardus 25 (BİLGE / `yirmibes`)** için **%100 ücretsiz ve açık kaynaklı araçlarla** oluşturulmuş, tekrarlanabilir **64-bit RISC-V (`riscv64`)** derleme, imaj üretme, donanım desteği ve doğrulama altyapısıdır.

## Hedef Platformlar

1. **QEMU `virt` (UEFI / EDK2 + OpenSBI + GRUB2):** Herhangi bir ek donanım olmadan Windows veya Linux üzerinde ücretsiz test ve geliştirme.
2. **BeagleV-Ahead (T-Head TH1520, 4× Xuantie C910 1.85 GHz, 4 GB RAM):** Gerçek RISC-V donanımı üzerinde USB `fastboot` veya microSD ile önyükleme ve kanıtlama.

## Teknik Mimari Özeti

* **Taban Sistem:** Debian 13 ("Trixie") resmi `riscv64` arşivi (`RVA20U64` / `RV64GC` profili, ~66.169 paket).
* **Pardus Katmanı:** `depo.pardus.org.tr/pardus` (`yirmibes`) içindeki mimari bağımsız (`Architecture: all`) paketler + `deb-src`'den `riscv64` için yeniden derlenen 17 çekirdek/masaüstü kaynak paketi + `riscv64` uyumlu `base-files`.
* **Kullanılan Açık Kaynak Araçlar:** `mmdebstrap`, `sbuild`, `reprepro`, `qemu-user-static`, `qemu-system-riscv64`, `opensbi`, `grub-efi-riscv64`, `u-boot`, mainline Linux `6.12 LTS`, `android-platform-tools` (`fastboot`), `gpg`, Python 3 ve ücretsiz GitHub Actions CI.

## Klasör Yapısı

```text
pardus/
├── configs/
│   ├── sources/        # DEB822 APT kaynak ve öncelik (pinning) ayarları
│   ├── packages/       # Yeniden derlenecek kaynak paketler ve sistem profilleri
│   └── beaglev-ahead/  # BeagleV-Ahead extlinux ve TH1520 çekirdek yapılandırması
├── scripts/            # Adım adım derleme, imaj üretimi, QEMU ve fastboot betikleri
├── tests/              # Hedef RISC-V sistem içinde çalışacak doğrulama & kanıt betiği
├── docs/               # Mimari ve BeagleV-Ahead yazdırma/UART kılavuzları
└── .github/workflows/  # Ücretsiz GitHub Actions ile uçtan uca CI derleme & boot testi
```

## Adım Adım Çalıştırma

### 1. Canlı Depo ve Bağımlılık Denetimi (Windows veya Linux)
```powershell
python scripts/00-audit-upstream.py
```

### 2. Derleme Seçenekleri (Tamamen Ücretsiz)

* **Seçenek A — Ücretsiz GitHub Actions CI (Windows BIOS/WSL değişikliği gerekmez):**
  Depoyu herkese açık bir GitHub reposuna gönderip `.github/workflows/build-and-verify-qemu.yml` ve `build-beaglev-ahead.yml` akışlarını çalıştırın. Çıktılar otomatik olarak indirilebilir artifact ve kanıt raporlarıyla üretilir.
* **Seçenek B — Yerel Linux / WSL2 (Debian/Ubuntu) Üzerinde:**
  ```bash
  sudo ./scripts/01-build-packages.sh p0
  ./scripts/02-build-apt-repo.sh
  sudo ./scripts/03-build-rootfs.sh server    # veya: xfce
  sudo ./scripts/04-build-qemu-image.sh server
  ./scripts/06-verify-qemu.sh out/pardus25-riscv64-server-qemu-uefi.img
  ./scripts/07-generate-sbom-proof.sh
  ```

### 3. Windows Üzerinde QEMU ile Canlı Çalıştırma
```powershell
# Ücretsiz açık kaynak QEMU kurulumu (tek sefer)
winget install --id SoftwareFreedomConservancy.QEMU

# İmajı başlatma
.\scripts\run-qemu.ps1 -ImagePath .\out\pardus25-riscv64-server-qemu-uefi.img
```

### 4. BeagleV-Ahead Kartına Yazdırma
Ayrıntılı USB `fastboot`, microSD ve UART seri konsol adımları için `docs/beaglev-ahead-flashing.md` dosyasına bakın.

## Lisans

Bu depodaki özgün betik ve yapılandırmalar `GPL-3.0-or-later` SPDX lisansı altında sunulmaktadır. Üçüncü taraf Debian, Pardus, Linux, U-Boot ve OpenSBI bileşenleri kendi açık kaynak lisanslarına tabidir.
