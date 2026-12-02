# linux-live-bench

> **Non-destructive 10-stage Linux Live USB hardware benchmark suite & custom Ventoy dark theme for comparing Linux distributions on laptops — especially older hardware — before installing anything to disk.**

Created, designed, and hardware-tested by **[in4mat](https://github.com/in4mat)**.

---

## Why `linux-live-bench`?

Choosing the best Linux distribution for an older or secondary laptop (such as a Haswell/Skylake ThinkPad, Latitude, or EliteBook) is rarely decided by marketing claims or synthetic single-metric tests. On real laptops, two distributions with nearly identical kernels can differ by **nearly an hour of battery runtime during 1080p video**, drop hundreds of Wayland frames, leave a discrete NVIDIA GPU awake on battery, or suffer from Wi-Fi power-save quirks.

`linux-live-bench` turns a single **Ventoy multi-boot USB stick** into a repeatable, hands-off benchmarking lab:

- **Zero-write safety guarantee:** Never mounts, partitions, formats, or writes to your laptop's internal drives. Internal SSDs are tested strictly **read-only** via `dd iflag=direct` into `/dev/null`.
- **Repeatable 10-stage methodology:** Every distribution runs the exact same sequence, with standardized 50% display backlight, direct kernel `sysfs` battery power readings (`power_now` — bypassing `upowerd`'s 30-second cache), and non-Cloudflare throughput mirrors.
- **Human-readable battery results:** Converts median wattage into estimated runtime (`~Xh YYmin`) based on your laptop's actual remaining Wh capacity and battery health.
- **Zero-scroll Obsidian TUI & clean ASCII logs:** In-place `/dev/tty` widgets (progress bars, comet scanner, live sparklines, flashing AC adapter beacon with live plug-in guard and stale-Enter buffer drain) on screen, while saving clean plain-text logs and an append-only `results-summary.csv` with zero ANSI/CR noise.
- **Laptop-safe audio cues:** Synthesizes 5 distinct 392–880 Hz chimes at 50% single-mixer volume so you can step away and walk back only when prompted to unplug/reconnect AC power.
- **Custom Ventoy GRUB2 Dark Theme:** Includes an obsidian dark boot menu theme (`ventoy-theme/`) ready to drop onto your Ventoy partition.

---

## What the 10 Stages Measure

| Stage | What it tests | Why it matters |
| :---: | :--- | :--- |
| **1/10** | Pre-installed tools, CPU governor/turbo, thermals, fan RPM, audio stack, `systemd-analyze` boot time | Shows out-of-the-box readiness & defaults |
| **2/10** | Out-of-the-box `vainfo` (VA-API hardware video decode) | Checks whether hardware acceleration works without extra packages |
| **3/10** | RAM-only install of missing benchmark tools (`apt-get` / `pacman` / `dnf` / `zypper`) | Standardizes tools in Live RAM (vanishes on reboot) |
| **4/10** | Post-install VA-API auto-detection (`i965` / `iHD` / `radeonsi`) | Confirms H.264/HEVC/VP9 hardware decode support |
| **5/10** | USB network & peripheral adapter detection (`lsusb`) | Verifies external USB Wi-Fi/Ethernet dongles are visible |
| **6/10** | Built-in Wi-Fi telemetry, 100× gateway ping, 2 non-Cloudflare mirrors (100 MB + 200 MB) + automatic A/B `power_save` test | Isolates real Wi-Fi driver throughput without CDN stalls |
| **7/10** | 5-minute hands-off settle + idle RAM footprint (`MemTotal - MemAvailable`) | Measures true settled desktop memory usage |
| **8/10** | CPU 1T & multi-thread SHA-256, real-video `gzip`, scheduler wake-up jitter under 100% load (`med` & `p99`), tmpfs R/W, 2000-file VFS (`op/s`), **read-only** SSD & USB direct read, GPU PCI `runtime_status`, Voice-to-Text readiness (`AVX2+FMA`, FP32 `kops/s`, PipeWire mic, Wayland/X11 text injection), sysfs disk/ALPM/ZRAM | Exposes scheduler smoothness, cold-read SSD degradation, awake discrete GPUs, and local STT readiness |
| **9/10** | 60 s fullscreen 1080p H.264 video (`mpv` VA-API vs software decode) with CPU % & frame-drop diagnostics | Catches Wayland compositor/VA-API frame-drop regressions |
| **10/10** | Direct `sysfs` battery power draw at 50% backlight: 3 min idle (18×10 s) + 3 min 1080p VA-API video (10 s warm-up + 18×10 s), Wh health, `~Xh YYmin` runtime, on-battery dGPU check, `dmesg` error scan & CSV scorecard | Measures real-world battery life and catches awake dGPUs |

---

## Repository & USB Directory Hierarchy

```text
linux-live-bench/
├── linux-live-bench.sh          # Main 10-stage benchmark suite
├── start.sh                     # Double-click / Alt+F2 terminal launcher
├── Launch-Benchmark.desktop     # FreeDesktop launcher entry
├── media/                       # Local 1080p test video (big_buck_bunny_1080p_h264.mov)
├── results/                     # Auto-organized by laptop model (e.g. results/thinkpad-w540/)
├── docs/
│   └── POST-INSTALL-CHECKLIST.md # Universal post-install tuning checklist
├── ventoy-theme/
│   ├── ventoy.json              # Example Ventoy theme & menu alias config
│   └── theme/                   # Obsidian dark GRUB2 theme + 25 PNG assets
├── LICENSE                      # MIT License (Copyright 2026 in4mat)
└── README.md
```

> **Note:** No Linux `.iso` images, test videos, or private benchmark logs are stored in this repository (`media/*` and `results/*` are git-ignored). Always download fresh ISOs directly from their official upstream projects below.

---

## Quick Start: Build Your Benchmark USB Stick

### 1. Prepare a Ventoy USB Drive (16–32 GB recommended)

1. Download [Ventoy](https://www.ventoy.net/en/download.html) and install it onto your USB drive.
   - *Tip:* Leave **2 GB of unallocated space** at the end of the drive (`-r 2048` in `Ventoy2Disk.sh`) and format it as an `exFAT` or `FAT32` partition labeled **`BENCH`** (so it stays cleanly writable even when a Live ISO locks the main Ventoy partition read-only).
2. Copy the benchmark suite (`linux-live-bench.sh`, `start.sh`, `Launch-Benchmark.desktop`) onto your `BENCH` partition (or into a folder on the `Ventoy` partition).
3. *(Optional)* Copy `ventoy-theme/ventoy.json` and `ventoy-theme/theme/` into `/ventoy/` on the `Ventoy` partition for the obsidian dark boot menu.
4. *(Recommended)* Pre-download the standard 1080p H.264 test clip ([Big Buck Bunny 1080p H.264](https://download.blender.org/peach/bigbuckbunny_movies/big_buck_bunny_1080p_h264.mov.zip)), unzip `big_buck_bunny_1080p_h264.mov`, and place it inside **`media/`** (`media/big_buck_bunny_1080p_h264.mov`) so every distro tests offline from the exact same file. (If omitted, the script also checks the root directory or downloads it automatically into `/tmp`.)

### 2. Download Official Linux Live ISOs (Examples)

Drop any Linux Live ISOs you want to compare onto the `Ventoy` partition:

- **CachyOS Desktop (KDE / Arch-based):** https://cachyos.org/download/
- **Debian Live (KDE / MATE / Xfce / LXQt):** https://www.debian.org/CD/live/
- **Fedora Workstation / Spins:** https://fedoraproject.org/
- **Linux Mint (Cinnamon / MATE / Xfce):** https://linuxmint.com/download.php
- **Ubuntu / Kubuntu / Xubuntu:** https://ubuntu.com/download/desktop
- **Omarchy (Hyprland / Arch-based):** https://omarchy.org/

### 3. Boot & Run

1. Boot your target laptop from the Ventoy USB stick (`F12` / boot menu) and pick a Live ISO.
2. Connect to Wi-Fi (5 GHz preferred) or Ethernet.
3. Mount your `BENCH` partition (if not auto-mounted) and run:
   ```bash
   udisksctl mount -b /dev/disk/by-label/BENCH
   bash /run/media/*/BENCH/start.sh
   ```
   *(Or double-click `Launch-Benchmark.desktop`.)*
4. Enter `sudo` password once if prompted (on Debian Live: `live`), hear the short start chime, and step away until the audio/visual beacon asks you to **unplug AC power** for Stage 10.
5. After each run, inspect `results/<hardware-model>/results-<profile>-YYYYMMDD-HHMM.txt` and compare all tested systems on that laptop side by side in `results/<hardware-model>/summary.csv`.

---

## CLI Options & Helper Modes

```bash
# Run built-in automated unit & 70-column layout tests
bash linux-live-bench.sh --selftest

# Static preview of all ASCII frames, scorecard & AC beacons
bash linux-live-bench.sh --preview

# 8-second live animation preview (+ audio chime test with --demo-audio)
bash linux-live-bench.sh --demo
bash linux-live-bench.sh --demo-audio

# Run on an already-installed Linux OS without shutting down afterward
bash linux-live-bench.sh --allow-local --no-poweroff

# Override auto-detected profile name, VA-API driver, or download mirrors
BENCH_VAAPI_DRIVER=i965 bash linux-live-bench.sh custom-profile-name
```

---

## Example Real-World Findings (ThinkPad W540, 3-Round Repeatability)

Developed and field-tested across **3 full repeatability rounds** on a 2013 Lenovo ThinkPad W540 (Intel Core i7 Haswell 4C/8T, 20 GB RAM, Intel HD 4600 + NVIDIA Quadro K1100M, 57.1 Wh battery):

- **Video battery life:** CachyOS KDE achieved **~2h 56min (19.5 W)** vs Debian Testing KDE at **~1h 59min (28.8 W)** — **+57 minutes (+47.9%)** consistently across 3/3 rounds.
- **Wayland VA-API quality:** CachyOS (`i965 2.4.5`) dropped **0 frames** across all 3 rounds vs Debian (`i965 2.4.1`) dropping **440–466 frames**.
- **Hardware bottlenecks exposed before installing:** The suite caught both an awake discrete NVIDIA Quadro K1100M (`nouveau / active` on battery on every Live ISO) and severe Samsung 840/PM841 SSD cold-read degradation (`22–48 MB/s`), saving hours of post-install guesswork.

Once you pick your winning distribution, follow the included **[Post-Install Tuning Checklist](docs/POST-INSTALL-CHECKLIST.md)** to address those exact hardware bottlenecks after installation.

---

## Credits & License

- **Author, Concept, UX Design & Hardware Testing:** **in4mat**
- **License:** [MIT](LICENSE)
