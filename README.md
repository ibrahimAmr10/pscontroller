# 🎮 iOS Wireless Controller (PS / PC)

A low-latency, high-precision virtual game controller for iOS built with **Flutter** and **Swift**, designed to turn your iPhone into a responsive wireless gamepad with advanced haptics, motion steering, and real-time audio streaming.

---

## ✨ Key Features

* **⚡ 120Hz ProMotion Support:** Unlocked full refresh rate (`CADisableMinimumFrameDurationOnPhone`) for ultra-responsive touch input and minimal visual latency.
* **📳 Advanced CoreHaptics Feedback:**
  * Pressure-sensitive button feedback (falls back to touch radius on unsupported devices).
  * Continuous dynamic vibration and sharpness scaling for analog sticks and triggers.
  * **Audio-to-Haptic Mode:** Converts incoming game audio intensity into real-time tactile vibrations.
* **🏎️ Drift-Free Gyro Steering:** Uses `CMDeviceMotion.gravity` (screen-plane gravity vector) instead of raw gyroscope integration to prevent drift, complete with a quick **Re-centre** button.
* **🔊 Real-Time UDP Audio Streaming:** Receives low-latency audio over UDP and plays it natively via `AVAudioEngine` with a configurable jitter buffer (default: `20 ms`).
* **🎯 Linear Precision & Custom Hitboxes:** Exact linear response curve with a hard 2% deadzone, multi-touch pointer tracking, and customizable button layouts.

---

## 🏗️ Project Structure

```text
├── .github/workflows/
│   └── build_ios.yml          # Automated macOS CI/CD workflow to build the iOS .ipa
├── lib/
│   ├── main.dart              # App entry point
│   ├── core/
│   │   ├── app_controller.dart
│   │   ├── input_engine.dart  # Multi-touch & deadzone processing
│   │   ├── native_bridge.dart # Flutter <-> Swift MethodChannel bridge
│   │   ├── protocol.dart      # Binary UDP packet structure & bitmasks
│   │   ├── settings.dart      # User preferences & sensitivity configs
│   │   └── udp_sender.dart    # Low-latency network transmission
│   ├── models/
│   │   └── layout_model.dart  # Customizable button coordinates & sizes
│   └── ui/
│       ├── controller_painter.dart
│       ├── controller_screen.dart
│       ├── edit_layout_screen.dart
│       ├── settings_screen.dart
│       └── themes.dart
├── AppDelegate.swift          # Native CoreHaptics, CoreMotion & AVAudioEngine handler
└── pubspec.yaml
```

---

## 🚀 Building & Installation

1. **Automated Build (GitHub Actions):**
   * Push changes to the `main` branch or manually trigger the workflow under the **Actions** tab.
   * The workflow generates the iOS project (pinned to **Flutter 3.41.x**), injects `AppDelegate.swift`, configures `Info.plist`, and compiles an unsigned `.ipa`.
2. **Sideloading to iPhone:**
   * Download the `.ipa` artifact from the completed workflow run.
   * Install it on your iOS device using **AltStore**, **Sideloadly**, or **TrollStore**.
3. **Server Setup:**
   * Run the companion `server.py` on your PC, ensure both devices are on the same local network, and enter your PC's local IP address in the app settings.
