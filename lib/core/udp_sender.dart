import 'dart:async';
import 'dart:io';

import 'protocol.dart';

/// Sends controller state to the PC over raw UDP.
///
/// * A 120 Hz heartbeat timer always sends the full state (the server drops
///   duplicates and uses it as a keep-alive / watchdog feed).
/// * Every state change calls [requestSend], which sends immediately (coalesced
///   to one packet per event-loop turn) instead of waiting for the next tick.
class UdpSender {
  UdpSender(this.state);

  final PadState state;
  final PacketCodec _codec = PacketCodec();

  RawDatagramSocket? _socket;
  InternetAddress? _address;
  int _port = 5005;
  int _seq = 0;
  int _tick = 0;
  bool _scheduled = false;
  Timer? _timer;

  /// Whether the PC should stream audio (re-announced every ~2 s).
  bool audioOn = true;

  String status = 'Not connected';
  int packetsSent = 0;

  bool get isRunning => _socket != null;

  Future<void> start(String ip, int port) async {
    stop();
    final addr = InternetAddress.tryParse(ip.trim());
    if (addr == null) {
      status = 'Invalid IP address';
      return;
    }
    try {
      final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _socket = socket;
      _address = addr;
      _port = port;
      _seq = 0;
      _tick = 0;
      status = 'Sending to ${addr.address}:$port';
      sendControl();
      _timer = Timer.periodic(const Duration(microseconds: 8333), (_) {
        _tick++;
        sendNow();
        if (_tick % 240 == 0) {
          sendControl();
        }
      });
    } catch (e) {
      status = 'Socket error: $e';
    }
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _socket?.close();
    _socket = null;
    _address = null;
    status = 'Not connected';
  }

  /// Send now (used by the heartbeat timer and by flagged packets).
  void sendNow({int flags = 0}) {
    final socket = _socket;
    final address = _address;
    if (socket == null || address == null) return;
    final packet = _codec.encodeInput(_seq, state, flags: flags);
    _seq = (_seq + 1) & 0xFFFF;
    socket.send(packet, address, _port);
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

  /// Tell the server to release everything (sent three times against packet loss).
  void sendNeutral() {
    for (int i = 0; i < 3; i++) {
      sendNow(flags: PacketCodec.flagNeutral);
    }
  }

  void sendControl() {
    final socket = _socket;
    final address = _address;
    if (socket == null || address == null) return;
    socket.send(_codec.encodeControl(audioOn: audioOn), address, _port);
  }
}
