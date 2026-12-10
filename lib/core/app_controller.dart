import 'dart:async';

import 'input_engine.dart';
import 'native_bridge.dart';
import 'protocol.dart';
import 'settings.dart';
import 'udp_sender.dart';

/// Owns every long-lived object and keeps them in sync with [AppSettings].
///
/// Connection model (USB only): the app listens on TCP ports 5005 (control)
/// and 5006 (audio); server.py on the PC reaches them through
/// `pymobiledevice3 usbmux forward`. There is no IP address to configure.
class AppController {
  AppController() {
    sender = UdpSender(state, bridge);
    engine = InputEngine(
      settings: settings,
      state: state,
      sender: sender,
      bridge: bridge,
    );
  }

  static const int controlPort = 5005;
  static const int audioPort = 5006;

  final AppSettings settings = AppSettings();
  final PadState state = PadState();
  final NativeBridge bridge = NativeBridge();
  late final UdpSender sender;
  late final InputEngine engine;

  StreamSubscription<({double roll, double pitch})>? _motionSub;
  String _audioKey = '';
  bool? _fullTilt;
  bool _background = false;
  bool _menu = false;
  bool _busy = false;
  bool _again = false;

  Future<void> init() async {
    await settings.load();
    settings.addListener(_onSettings);
    sender.start();
    await bridge.startUsb(controlPort);
    await bridge.syncUsbState();
    await _run();
  }

  void _onSettings() {
    if (_busy) {
      _again = true;
      return;
    }
    _run();
  }

  Future<void> _run() async {
    _busy = true;
    do {
      _again = false;
      await _apply();
    } while (_again);
    _busy = false;
  }

  Future<void> _apply() async {
    // --- audio on/off on the PC side (control packet over USB)
    final bool audioWanted = !settings.audioMuted;
    if (sender.audioOn != audioWanted) {
      sender.audioOn = audioWanted;
      sender.sendControl();
    }

    // --- haptics
    bridge.setHapticsStrength(
      settings.hapticsEnabled ? settings.hapticsStrength : 0.0,
    );

    // --- audio listener / playback
    final String audioKey = '${settings.audioBufferMs}';
    if (audioKey != _audioKey) {
      _audioKey = audioKey;
      await bridge.startAudio(audioPort, settings.audioBufferMs);
    }
    bridge.setAudioVolume(settings.audioVolume);
    bridge.setAudioMode(settings.audioMode);
    bridge.setAudioMuted(settings.audioMuted);

    if (_fullTilt != settings.fullTilt) {
      _fullTilt = settings.fullTilt;
      engine.resetMotion();
    }

    // --- motion (only while racing mode + gyro are on)
    final bool wantMotion = settings.racingMode && settings.gyroEnabled;
    if (wantMotion && _motionSub == null) {
      engine.resetMotion();
      _motionSub = bridge.motion.listen(
        engine.onMotion,
        onError: (Object _) {},
      );
    } else if (!wantMotion && _motionSub != null) {
      await _motionSub!.cancel();
      _motionSub = null;
      engine.resetMotion();
    }
  }

  /// App went to background / another screen: never leave inputs stuck.
  void pause() {
    _background = true;
    _sync();
  }

  void setMenu(bool open) {
    _menu = open;
    _sync();
  }

  void _sync() => engine.setSuspended(_background || _menu);

  Future<void> reconnect() async {
    bridge.stopUsb();
    bridge.stopAudio();
    await bridge.startUsb(controlPort);
    await bridge.startAudio(audioPort, settings.audioBufferMs);
    await bridge.syncUsbState();
  }

  /// Back in the foreground: iOS may have closed the listening sockets while
  /// the app was suspended, so (re)start both listeners. Both calls are idempotent.
  Future<void> resume() async {
    _background = false;
    _sync();
    bridge.restartHaptics();
    await bridge.startUsb(controlPort);
    await bridge.startAudio(audioPort, settings.audioBufferMs);
    await bridge.syncUsbState();
    sender.sendControl();
  }
}
