import 'dart:async';

import 'package:flutter/services.dart';

/// Thin wrapper over the Swift channels defined in ios_native/AppDelegate.swift.
class NativeBridge {
  static const MethodChannel _haptics = MethodChannel('psctl/haptics');
  static const MethodChannel _audio = MethodChannel('psctl/audio');
  static const EventChannel _motion = EventChannel('psctl/motion');

  void _fire(MethodChannel channel, String method, [Map<String, dynamic>? args]) {
    channel.invokeMethod<void>(method, args).catchError((Object _) {});
  }

  // ---------------------------------------------------------------- haptics

  Future<bool> hapticsSupported() async {
    try {
      return (await _haptics.invokeMethod<bool>('isSupported')) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// One-shot tick. [intensity] and [sharpness] are 0..1.
  void tap(double intensity, double sharpness) {
    _fire(_haptics, 'tap', <String, dynamic>{
      'intensity': intensity,
      'sharpness': sharpness,
    });
  }

  /// Continuous vibration for a stick/pedal. [magnitude] 0..1 drives both
  /// intensity and sharpness natively. 0 stops it.
  void analog(int id, double magnitude) {
    _fire(_haptics, 'analog', <String, dynamic>{
      'id': id,
      'magnitude': magnitude,
    });
  }

  void setHapticsStrength(double value) {
    _fire(_haptics, 'setStrength', <String, dynamic>{'value': value});
  }

  void stopHaptics() => _fire(_haptics, 'stopAll');

  void restartHaptics() => _fire(_haptics, 'restart');

  // ------------------------------------------------------------------ audio

  Future<void> startAudio(int port, int bufferMs) async {
    try {
      await _audio.invokeMethod<void>('start', <String, dynamic>{
        'port': port,
        'bufferMs': bufferMs,
      });
    } catch (_) {
      // Port busy or audio session error: the controller keeps working.
    }
  }

  void stopAudio() => _fire(_audio, 'stop');

  void setAudioVolume(double value) {
    _fire(_audio, 'setVolume', <String, dynamic>{'value': value});
  }

  /// 0 = speaker, 1 = haptic only, 2 = both.
  void setAudioMode(int mode) {
    _fire(_audio, 'setMode', <String, dynamic>{'mode': mode});
  }

  void setAudioMuted(bool muted) {
    _fire(_audio, 'setMuted', <String, dynamic>{'muted': muted});
  }

  // ----------------------------------------------------------------- motion

  /// Angle (radians) of the gravity vector in the screen plane, ~100 Hz.
  Stream<double> get motionAngle =>
      _motion.receiveBroadcastStream().map((dynamic e) => (e as num).toDouble());
}
