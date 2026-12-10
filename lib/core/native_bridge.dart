import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Thin wrapper over the Swift channels defined in ios_native/AppDelegate.swift.
class NativeBridge {
  NativeBridge() {
    _usb.setMethodCallHandler(_onUsbCall);
  }

  static const MethodChannel _usb = MethodChannel('psctl/usb');
  static const MethodChannel _haptics = MethodChannel('psctl/haptics');
  static const MethodChannel _audio = MethodChannel('psctl/audio');
  static const EventChannel _motion = EventChannel('psctl/motion');

  /// true while the PC is connected through the USB tunnel (updated by Swift).
  final ValueNotifier<bool> usbConnected = ValueNotifier<bool>(false);

  void _fire(MethodChannel channel, String method, [Object? args]) {
    channel.invokeMethod<void>(method, args).catchError((Object _) {});
  }

  // -------------------------------------------------------------------- usb

  Future<dynamic> _onUsbCall(MethodCall call) async {
    if (call.method == 'stateChanged') {
      usbConnected.value = call.arguments == true;
    }
    return null;
  }

  /// Start (or keep) the TCP listener on [port]. Idempotent.
  Future<void> startUsb(int port) async {
    try {
      await _usb.invokeMethod<void>('start', <String, dynamic>{'port': port});
    } catch (_) {
      // listener errors are retried natively
    }
  }

  void stopUsb() => _fire(_usb, 'stop');

  /// Re-read the connection state from Swift (used at start-up / on resume).
  Future<void> syncUsbState() async {
    try {
      usbConnected.value = (await _usb.invokeMethod<bool>('isConnected')) ?? false;
    } catch (_) {
      usbConnected.value = false;
    }
  }

  /// Send raw bytes to the PC over the active USB connection.
  void sendUsb(Uint8List bytes) => _fire(_usb, 'send', bytes);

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

  /// Start (or keep) the TCP audio listener on [port]. Idempotent.
  Future<void> startAudio(int port, int bufferMs) async {
    try {
      await _audio.invokeMethod<void>('start', <String, dynamic>{
        'port': port,
        'bufferMs': bufferMs,
      });
    } catch (_) {
      // Audio session error: the controller keeps working without sound.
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
  Stream<({double roll, double pitch})> get motion =>
      _motion.receiveBroadcastStream().map((dynamic e) {
        final Map<dynamic, dynamic> m = e as Map<dynamic, dynamic>;
        return (
          roll: (m['roll'] as num).toDouble(),
          pitch: (m['pitch'] as num).toDouble(),
        );
      });
}
