<div align="center">

<img src="assets/icon.svg" width="140" alt="PS Controller icon">

# PS Controller

**Turn your iPhone into a USB gamepad for Windows PC games.**

![Platform](https://img.shields.io/badge/app-iOS-black) ![Server](https://img.shields.io/badge/server-Windows%2010%2F11-0078D6) ![Link](https://img.shields.io/badge/link-USB-4c8dff)

[Download](../../releases/latest) · [Setup](#-setup) · [How it works](#-how-it-works) · [Build](#-build-from-source) · [العربية](#-نبذة-بالعربية)

</div>

---

## 💡 The idea

Play PC games without owning a physical gamepad. The iPhone is the controller; a small Python server on the PC exposes it to Windows as a virtual **DualShock 4** (default) or **Xbox 360** pad. Everything goes over the USB cable, so no Wi-Fi, hotspot or IP address is needed.

## ✨ Features

| Feature | Details |
|---|---|
| Multi-touch controls | Sticks, D-pad with diagonals, face and shoulder buttons, touchpad click |
| Racing mode | Analog gas/brake pedals and tilt steering with re-centre |
| Layout editor | Position, size and touch area of each element, saved per mode |
| Haptics | Button taps and continuous feedback for sticks and pedals (CoreHaptics) |
| PC audio on the phone | Speaker, haptics from audio, or both |
| Themes | Classic Black, 20th Anniversary Grey, Neon Translucent |
| Safety | Inputs are released after 0.5 s of silence or on disconnect |

<!--
## 📸 Screenshots
Add real screenshots to docs/screenshots/, then delete this comment's opening and closing lines.

| Normal | Racing |
|---|---|
| ![Normal mode](docs/screenshots/normal.png) | ![Racing mode](docs/screenshots/racing.png) |

| Settings | Layout editor |
|---|---|
| ![Settings](docs/screenshots/settings.png) | ![Layout editor](docs/screenshots/editor.png) |
-->

## ⚙️ How it works

```mermaid
flowchart LR
  subgraph iPhone
    A[Flutter UI] --> B[Swift bridge]
  end
  subgraph PC
    C[server.py] --> D[ViGEmBus virtual pad] --> E[Game]
    F[WASAPI loopback] --> C
  end
  B -- "input, TCP 5005" --> C
  C -- "audio, TCP 5006" --> B
```

1. The app listens on TCP ports 5005 and 5006.
2. The server opens USB tunnels with `pymobiledevice3 usbmux forward` and connects to the app.
3. The app sends a 20-byte state packet at 120 Hz, plus one on input changes.
4. The server feeds that state to the virtual pad.
5. PC audio is streamed back as 48 kHz stereo PCM in 5 ms frames.

## 🚀 Setup

**You need:** Windows 10/11, Python 3, the [ViGEmBus driver](https://github.com/nefarius/ViGEmBus/releases), iTunes or Apple Devices (for the USB driver), an iPhone (iOS 13+) and a data cable.

### iPhone
1. Download `PSController.ipa` from [Releases](../../releases/latest).
2. Sign and install it with [Sideloadly](https://sideloadly.io) or [AltStore](https://altstore.io).
3. On iOS 16+, enable **Developer Mode** (Settings → Privacy & Security).

> The IPA is unsigned. With a free Apple ID the install expires after 7 days and must be refreshed.

### PC
1. Download `PSController-server.zip` from the same release and extract it.
2. Run `pip install -r requirements.txt`.
3. Connect the iPhone, tap **Trust**, and open the app. Keep it in the foreground.
4. Run `start_server.bat`.

### Server options

| Option | Effect |
|---|---|
| `--mode x360` | Xbox 360 pad with 16-bit sticks (DS4 mode is 8-bit) |
| `--no-audio` | Disable audio streaming |
| `--list-audio` | List capture devices |
| `--audio-device NAME` | Pick a capture device |
| `--stats` | Show packet rate and gaps |
| `-v` | Verbose log |

## 🛠 Build from source

iOS apps can only be compiled on macOS with Xcode. Without a Mac, use GitHub Actions:

1. Fork the repository and enable Actions.
2. Run **Build iOS IPA (unsigned)** from the Actions tab.
3. Download the `PSController-ipa` artifact.

On a Mac, follow the steps in [`build_ios.yml`](.github/workflows/build_ios.yml).

**Maintainers:** pushing a tag such as `v1.0.0` builds the app and publishes a release.

## ⚠️ Limitations

- Windows only on the PC side.
- No DS4 gyro or touchpad coordinates, and no game rumble sent back to the phone.
- Muting audio stops the stream, so audio-based haptics stop too.

## 🩺 Troubleshooting

| Problem | Check |
|---|---|
| "Waiting for iPhone" | Data cable, **Trust**, app open on screen, Apple driver installed |
| Virtual pad not created | Install or repair ViGEmBus |
| No audio | Run `--list-audio`, then use `--audio-device` |

## 🇪🇬 نبذة بالعربية

البرنامج بيحوّل الآيفون لدراع تحكم لألعاب الكمبيوتر عن طريق كابل USB، من غير Wi-Fi. نزّل التطبيق وملفات السيرفر من صفحة Releases، وامشي على خطوات التثبيت اللي فوق.

---

<sub>Independent project, not affiliated with or endorsed by Sony or Apple. PlayStation and DualShock are trademarks of Sony Interactive Entertainment.</sub>
