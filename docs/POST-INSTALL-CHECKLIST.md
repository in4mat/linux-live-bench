# Post-Install Tuning Checklist for Laptops

> Universal post-install guide by **in4mat** (part of `linux-live-bench`).  
> Built from real-world findings uncovered during multi-round Live USB benchmarking on older laptops (such as Haswell/Skylake ThinkPads), with commands for **Arch / CachyOS** and **Debian / Ubuntu**.

---

## 1. Hybrid GPU / Discrete NVIDIA Power Drain (Optimus)

Many older workstation laptops (e.g. ThinkPad W540/W541, Dell Precision, HP ZBook) lack an `Integrated Only` switch in BIOS and leave the discrete GPU (`nouveau` / `active`) awake on battery, wasting **4–6 W** (+1 to +1.5 hours of lost battery life).

### Check current GPU PCI power state
```bash
lspci -k | grep -A3 -E "VGA|3D|Display"
for d in /sys/bus/pci/devices/*; do
  [ -r "$d/class" ] || continue
  case "$(cat "$d/class")" in
    0x0300*|0x0302*)
      printf '%s  drv=%-10s  pwr=%-10s  ctrl=%s\n' \
        "$(basename "$d")" \
        "$(basename "$(readlink -f "$d/driver" 2>/dev/null || echo none)")" \
        "$(cat "$d/power/runtime_status" 2>/dev/null || echo '?')" \
        "$(cat "$d/power/control" 2>/dev/null || echo '?')"
      ;;
  esac
done
```

### BIOS settings (when available)
- `Video Mode on Dock`: keep **`Standard`** (routes through integrated Intel/AMD graphics).
- `Discrete GFX Perf Mode`: set to **`Balanced`** (instead of `High Performance`).
- If your BIOS offers `Graphics Device → Integrated Only`, enable it when you do not need the discrete GPU.

### Put unused NVIDIA dGPU to sleep (`D3cold` / `suspended`) on Linux
If you only need integrated Intel/AMD graphics and want maximum battery life:

1. Enable runtime PM for NVIDIA PCI devices via `udev` (`/etc/udev/rules.d/80-nvidia-pm.rules`):
   ```udev
   # Allow PCI runtime power management (D3cold) for NVIDIA GPU & audio function
   ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", ATTR{class}=="0x03[0-9]*", ATTR{power/control}="auto"
   ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", ATTR{class}=="0x040300", ATTR{power/control}="auto"
   ```
2. Reload rules and reboot:
   ```bash
   sudo udevadm control --reload-rules
   ```
3. Verify after reboot that the dGPU reports `pwr=suspended` (on battery and idle desktop).
   - *Note:* If your laptop's older Kepler/Maxwell Quadro/GeForce stays `active` under `nouveau` even with `power/control=auto`, you can either install the legacy NVIDIA driver with RTD3/PRIME offload, or remove the PCI device at boot (or use `acpi_call`) when strictly running iGPU-only.

---

## 2. SSD Health, Cold-Read Degradation & Periodic TRIM

Older SATA SSDs (notably 2013–2015 Samsung 840 / 840 EVO / PM841 / MZ7TD drives) suffer from **cold-block read degradation**, dropping sequential reads from ~500 MB/s down to **20–50 MB/s** on untouched blocks.

### Step A — Check SMART health before installing
```bash
sudo smartctl -a /dev/sda | grep -E "Model|Wear|Reallocated|Pending|Uncorrectable|Power_On"
```

### Step B — Full discard before a clean install (DESTRUCTIVE!)
> **WARNING:** `blkdiscard` permanently erases every block on the target disk. Run it **only** from a Live USB on a drive with **no data to keep**, immediately before launching the OS installer.

```bash
# Replace /dev/sdX with your target SSD (NEVER run on your USB stick!)
sudo blkdiscard /dev/sdX
```

### Step C — Enable weekly TRIM after installation
```bash
sudo systemctl enable --now fstrim.timer
sudo fstrim -av
```

### Step D — Verify restored read speed (read-only)
```bash
sudo dd if=/dev/sda of=/dev/null bs=4M count=128 iflag=direct status=progress
```

---

## 3. Hardware Video Acceleration (VA-API)

Without working VA-API, 1080p video decoding falls back to CPU/software rendering and can jump laptop power draw by **+8 to +10 W**.

### Arch / CachyOS
```bash
# Intel Haswell/Broadwell (Gen7/Gen8) -> libva-intel-driver (i965)
# Intel Skylake+ (Gen9+)              -> intel-media-driver (iHD)
sudo pacman -S --needed libva-utils libva-intel-driver intel-media-driver
```

### Debian / Ubuntu
```bash
sudo apt-get update && sudo apt-get install -y vainfo i965-va-driver intel-media-va-driver
```

### Verify
```bash
vainfo | grep -iE "driver version|VAProfileH264|VAProfileVP9|VAProfileHEVC"
# On Intel Haswell/Ivy Bridge, set LIBVA_DRIVER_NAME=i965 in /etc/environment if auto-detect picks iHD
```

---

## 4. Battery Longevity & Power Profiles

- **Power daemon:** Use either `power-profiles-daemon` (integrates cleanly with KDE Plasma / GNOME slider) **or** `tlp` (do not run both simultaneously).
- **ThinkPad battery charge thresholds** (extends lithium-ion lifespan when mostly plugged in):
  ```bash
  # Example: start charging below 75%, stop at 80%
  echo 75 | sudo tee /sys/class/power_supply/BAT0/charge_control_start_threshold
  echo 80 | sudo tee /sys/class/power_supply/BAT0/charge_control_end_threshold
  ```
  *(On KDE Plasma 6, you can also configure charge thresholds directly under System Settings → Power Management → Advanced Power Settings.)*

---

## 5. ZRAM Compressed Swap

ZRAM keeps 8–20 GB laptops snappy under heavy browser tabs without hammering aging SSDs.

- **CachyOS:** Pre-configured out of the box (`zram-generator`). Verify with `zramctl` and `swapon --show`.
- **Debian / Ubuntu:**
  ```bash
  sudo apt-get install -y zram-tools
  ```

---

## 6. External USB Wi-Fi 6 Adapters (e.g. `AIC8800D80` / `a69c:5721`)

Many inexpensive USB Wi-Fi 6 dongles (AIC8800D80 / Realtek RTL8852AU) require an out-of-tree DKMS kernel module.

### Check USB ID
```bash
lsusb | grep -iE "a69c|368b|0bda|wireless|wi-fi"
```

### Arch / CachyOS (install matching kernel headers first!)
```bash
# Replace linux-cachyos-headers with linux-headers if using stock Arch kernel
sudo pacman -S --needed linux-cachyos-headers dkms base-devel
# Then install the matching AUR package (example for AIC8800D80):
paru -S aic8800d80-dkms
```

### Debian / Ubuntu
```bash
sudo apt-get install -y linux-headers-$(uname -r) dkms build-essential git
# Build/install the upstream DKMS driver for your specific USB chipset
```

---

## 7. Local Voice-to-Text (Dictation) Setup

If Stage 8 of `linux-live-bench` confirmed **`AVX2 + FMA`** and **`OK PipeWire`** microphone detection, your laptop can run fast offline speech-to-text (e.g. `whisper.cpp`, `faster-whisper`, or `voxtype`).

1. **Verify microphone input:**
   ```bash
   wpctl status
   wpctl get-volume @DEFAULT_AUDIO_SOURCE@
   ```
2. **Install a Wayland/X11 text-injection helper:**
   - **Wayland (KDE / Hyprland / Sway):** `ydotool` (works universally across compositors including KDE Plasma) or `wtype` + `wl-clipboard` (`wl-copy`).
   - **X11 (MATE / Xfce / LXQt):** `xdotool` + `xclip`.
   ```bash
   # Arch / CachyOS example:
   sudo pacman -S --needed wl-clipboard ydotool
   # Debian / Ubuntu example:
   sudo apt-get install -y wl-clipboard ydotool
   ```
3. **Re-run `linux-live-bench` on the installed OS** (non-destructively) to verify every optimization actually improved your real wattage, SSD read speed, and frame drops:
   ```bash
   bash linux-live-bench.sh --allow-local --no-poweroff
   ```
