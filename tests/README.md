# Doğrulama ve Test Kılavuzu

Bu klasör, Pardus 25 RISC-V portunun hem QEMU emülasyonunda hem de gerçek **BeagleV-Ahead** donanımında doğrulanması için kullanılan açık kaynaklı test bileşenlerini içerir.

## 1. Hızlı Sistem İçi Kanıt Testi (QEMU veya BeagleV-Ahead)

Hedef sistemde oturum açtıktan sonra:
```bash
sudo /usr/local/bin/pardus-riscv-verify
```
Üretilen kanıt dosyası: `/tmp/pardus-riscv-proof.txt`.

## 2. Otomatik Başsız (Headless) QEMU UEFI Önyükleme Testi (Linux / CI)

```bash
./scripts/06-verify-qemu.sh out/pardus25-riscv64-server-qemu-uefi.img
```
Bu betik:
1. OpenSBI + EDK2 UEFI + GRUB2 EFI ile imajı `qemu-system-riscv64` üzerinde başlatır.
2. Seri konsol üzerinden otomatik oturum açıp `/usr/local/bin/pardus-riscv-verify` çalıştırır.
3. `out/proof/qemu-boot.log` ve `out/proof/guest-verify.log` kanıt loglarını kaydeder.
4. Tek bir kontrol bile başarısız olursa sıfır olmayan çıkış kodu döndürerek CI hattını durdurur.

## 3. Genişletilmiş Açık Kaynak Testler (Hedef Sistem İçinde)

```bash
# Çekirdek stres ve kararlılık (stress-ng)
sudo apt install -y stress-ng
stress-ng --cpu 4 --vm 2 --vm-bytes 512M --timeout 300s --metrics-brief

# İkili güvenlik bayrakları (ELF hardening: PIE, RELRO, Canary)
sudo apt install -y checksec
checksec --file=/bin/bash --file=/usr/bin/python3

# Önyükleme süresi ve başarısız servis kontrolü
systemd-analyze
systemd-analyze blame | head -n 20
systemctl --failed
```
