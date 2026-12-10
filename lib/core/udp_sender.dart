import 'dart:async';
import 'dart:typed_data';

import 'native_bridge.dart';
import 'protocol.dart';

/// Sends controller state to the PC through the native USB (TCP) connection.
///
/// The class keeps its historical name so input_engine.dart needs no change,
/// but there is no UDP and no network socket any more: bytes go to Swift via
/// the `psctl/usb` channel, and **nothing is sent unless the USB link is up**.
///
/// * A 120 Hz heartbeat sends the full state (the PC uses it as a watchdog feed).
/// * Every state change calls [requestSend], which sends immediately (coalesced
///   to one packet per event-loop turn) instead of waiting for the next tick.
class UdpSender {
  UdpSender(this.state, this.bridge);

  final PadState state;
  final NativeBridge bridge;
  final PacketCodec _codec = PacketCodec();

  int _seq = 0;
  int _tick = 0;
  bool _scheduled = false;
  Timer? _timer;

  /// Whether the PC should stream audio (re-announced every ~2 s).
  bool audioOn = true;

  int packetsSent = 0;

  bool get isConnected => bridge.usbConnected.value;

  String get status =>
      isConnected ? 'USB Connected' : 'Waiting for USB cable...';

  bool get isRunning => _timer != null;

  void start() {
    stop();
    _seq = 0;
    _tick = 0;
    bridge.usbConnected.addListener(_onUsbChanged);
    _timer = Timer.periodic(const Duration(microseconds: 8333), (_) {
      if (!isConnected) return;
      _tick++;
      sendNow();
      if (_tick % 240 == 0) {
        sendControl();
      }
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    bridge.usbConnected.removeListener(_onUsbChanged);
  }

  /// A new PC connection: announce the audio state and the current inputs at once.
  void _onUsbChanged() {
    if (isConnected) {
      sendControl();
      sendNow();
    }
  }

  /// Send now (used by the heartbeat timer and by flagged packets).
  void sendNow({int flags = 0}) {
    if (!isConnected) return;
    final Uint8List packet = _codec.encodeInput(_seq, state, flags: flags);
    _seq = (_seq + 1) & 0xFFFF;
    bridge.sendUsb(Uint8List.fromList(packet));
    packetsSent++;
  }

  /// Called on every input change: one packet per event-loop turn.
  void requestSend() {
    if (_scheduled) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      sendNow();
    });
  }

  /// Tell the PC to release everything (sent three times against packet loss).
  void sendNeutral() {
    for (int i = 0; i < 3; i++) {
      sendNow(flags: PacketCodec.flagNeutral);
    }
  }

  void sendControl() {
    if (!isConnected) return;
    bridge.sendUsb(_codec.encodeControl(audioOn: audioOn));
  }
}
