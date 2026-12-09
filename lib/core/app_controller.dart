import 'dart:async';

import 'input_engine.dart';
import 'native_bridge.dart';
import 'protocol.dart';
import 'settings.dart';
import 'udp_sender.dart';

/// Owns every long-lived object and keeps them in sync with [AppSettings].
class AppController {
  AppController() {
    sender = UdpSender(state);
    engine = InputEngine(
      settings: settings,
      state: state,
      sender: sender,
      bridge: bridge,
    );
  }

  final AppSettings settings = AppSettings();
  final PadState state = PadState();
  final NativeBridge bridge = NativeBridge();
  late final UdpSender sender;
  late final InputEngine engine;

  StreamSubscription<double>? _motionSub;
  String _endpoint = '';
  String _audioKey = '';
  bool _busy = false;
  bool _again = false;

  Future<void> init() async {
    await settings.load();
    settings.addListener(_onSettings);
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
    // --- network
    final String endpoint = '${settings.serverIp}:${settings.serverPort}';
    if (endpoint != _endpoint) {
      _endpoint = endpoint;
      if (settings.serverIp.trim().isNotEmpty) {
        await sender.start(settings.serverIp, settings.serverPort);
      } else {
        sender.stop();
      }
    }
    final bool audioWanted = !settings.audioMuted;
    if (sender.audioOn != audioWanted) {
      sender.audioOn = audioWanted;
      sender.sendControl();
    }

    // --- haptics
    bridge.setHapticsStrength(
      settings.hapticsEnabled ? settings.hapticsStrength : 0.0,
    );

    // --- audio
    final String audioKey = '${settings.audioPort}:${settings.audioBufferMs}';
    if (audioKey != _audioKey) {
      _audioKey = audioKey;
      await bridge.startAudio(settings.audioPort, settings.audioBufferMs);
    }
    bridge.setAudioVolume(settings.audioVolume);
    bridge.setAudioMode(settings.audioMode);
    bridge.setAudioMuted(settings.audioMuted);

    // --- motion (only while racing mode + gyro are on)
    final bool wantMotion = settings.racingMode && settings.gyroEnabled;
    if (wantMotion && _motionSub == null) {
      engine.resetMotion();
      _motionSub = bridge.motionAngle.listen(
        engine.onMotionAngle,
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
    engine.releaseAll();
  }

  void resume() {
    bridge.restartHaptics();
    sender.sendControl();
  }
}
