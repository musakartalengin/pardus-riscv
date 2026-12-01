# BeagleV-Ahead Üzerinde Pardus 25 RISC-V Kurulum ve Test Rehberi

Bu rehber, üretilen `out/beaglev-ahead/` paketinin **%100 ücretsiz ve açık kaynaklı araçlarla** Windows veya Linux üzerinden **BeagleV-Ahead** kartına yazdırılmasını ve seri konsoldan doğrulanmasını açıklar.

## 1. Gereksinimler

* **BeagleV-Ahead** kartı (T-Head TH1520, 4 GB RAM, 16 GB eMMC)
* Kartla birlikte gelen **USB-C / USB 3 veri kablosu** (eMMC yazdırma için)
* **3.3V USB-UART (FTDI / CP2102 / CH340)** dönüştürücü ve 3 jumper kablo (seri konsol ve kanıt logları için — tavsiye edilir)
* **Android Platform Tools (`fastboot`)** — Windows'ta ücretsiz kurulum:
  ```powershell
  winget install --id Google.PlatformTools
  ```
* Seri terminal aracı (Windows'ta ücretsiz açık kaynak **PuTTY** veya Python `pyserial` / `miniterm`; Linux'ta `tio` veya `picocom`).

## 2. UART Seri Konsol Bağlantısı (3.3V)

BeagleV-Ahead debug UART başlığına (115200 baud, 8N1, akış kontrolü kapalı):

| USB-UART Dönüştürücü | BeagleV-Ahead Debug Pin |
| :--- | :--- |
| `TXD` | `RX` |
| `RXD` | `TX` |
| `GND` | `GND` |

> **Uyarı:** `VCC / 5V` pinini **bağlamayın**, yalnızca `TX`, `RX` ve `GND` bağlayın.

## 3. USB `fastboot` ile eMMC'ye Yazdırma

1. Kartın güç kablosunu çıkarın.
2. microSD yuvasının yanındaki **USB Boot butonuna basılı tutarak** USB-C kablosunu bilgisayarınıza bağlayın, ~2 saniye sonra butonu bırakın.
3. Windows PowerShell üzerinden yazdırma betiğini çalıştırın:
   ```powershell
   .\scripts\flash-beaglev-ahead.ps1 -DeployDir .\out\beaglev-ahead
   ```
   Betik sırasıyla:
   * `fastboot flash ram u-boot-with-spl.bin` ve yeniden başlatma
   * `fastboot oem format` (eMMC bölümlendirme)
   * `fastboot flash uboot u-boot-with-spl.bin`
   * `fastboot flash boot boot.ext4` (OpenSBI + Linux 6.12 + DTB + `extlinux.conf`)
   * `fastboot flash root root.ext4` (Pardus 25 `yirmibes` `riscv64` kök dosya sistemi)
   * `fastboot reboot`

## 4. İlk Açılış ve Kanıt Doğrulama

Seri konsolda (115200 8N1) OpenSBI başlığı, Linux 6.12 önyüklemesi ve giriş istemi görünecektir:
* **Kullanıcı adı:** `pardus`
* **Parola:** `pardus` (ilk girişte `passwd` ile değiştirin)

Giriş yaptıktan sonra sistem içi otomatik kanıt ve doğrulama testini çalıştırın:
```bash
sudo /usr/local/bin/pardus-riscv-verify
```

Bu betik donanım ISA bilgisini, ELF mimarisini, `/etc/os-release` kimliğini, `apt` depo durumunu, systemd servis sağlığını ve yeniden derlenen Pardus ikililerini doğrulayıp `/tmp/pardus-riscv-proof.txt` raporunu üretir.
