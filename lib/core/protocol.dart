import 'dart:typed_data';

/// Button bit mask (must match server.py).
class Btn {
  static const int square = 1 << 0;
  static const int cross = 1 << 1;
  static const int circle = 1 << 2;
  static const int triangle = 1 << 3;
  static const int l1 = 1 << 4;
  static const int r1 = 1 << 5;
  static const int l2 = 1 << 6;
  static const int r2 = 1 << 7;
  static const int share = 1 << 8;
  static const int options = 1 << 9;
  static const int l3 = 1 << 10;
  static const int r3 = 1 << 11;
  static const int ps = 1 << 12;
  static const int touchpad = 1 << 13;
}

/// D-pad bit mask (diagonals are the OR of two directions).
class DpadBit {
  static const int up = 1;
  static const int right = 2;
  static const int down = 4;
  static const int left = 8;
}

/// Current controller state. Sticks are int16 (positive Y = up), triggers 0..255.
class PadState {
  int buttons = 0;
  int dpad = 0;
  int lx = 0;
  int ly = 0;
  int rx = 0;
  int ry = 0;
  int l2 = 0;
  int r2 = 0;

  void reset() {
    buttons = 0;
    dpad = 0;
    lx = 0;
    ly = 0;
    rx = 0;
    ry = 0;
    l2 = 0;
    r2 = 0;
  }
}

int _i16(int v) => v < -32768 ? -32768 : (v > 32767 ? 32767 : v);
int _u8(int v) => v < 0 ? 0 : (v > 255 ? 255 : v);

/// Builds the 20-byte input packet and the 4-byte control packet.
///
/// Layout (little-endian), identical to `struct "<BBHHBBhhhhBBH"` in server.py:
///   0 u8 magic=0xD4 | 1 u8 type=1 | 2 u16 seq | 4 u16 buttons | 6 u8 dpad
///   7 u8 flags | 8 i16 lx | 10 i16 ly | 12 i16 rx | 14 i16 ry
///   16 u8 l2 | 17 u8 r2 | 18 u16 checksum = sum(bytes[0..17]) & 0xFFFF
class PacketCodec {
  static const int magic = 0xD4;
  static const int typeInput = 0x01;
  static const int typeControl = 0x02;
  static const int flagNeutral = 0x01;
  static const int inputSize = 20;

  final Uint8List _buf = Uint8List(inputSize);
  late final ByteData _bd = ByteData.sublistView(_buf);

  /// The returned buffer is reused on every call - send it immediately.
  Uint8List encodeInput(int seq, PadState s, {int flags = 0}) {
    _bd.setUint8(0, magic);
    _bd.setUint8(1, typeInput);
    _bd.setUint16(2, seq & 0xFFFF, Endian.little);
    _bd.setUint16(4, s.buttons & 0xFFFF, Endian.little);
    _bd.setUint8(6, s.dpad & 0x0F);
    _bd.setUint8(7, flags & 0xFF);
    _bd.setInt16(8, _i16(s.lx), Endian.little);
    _bd.setInt16(10, _i16(s.ly), Endian.little);
    _bd.setInt16(12, _i16(s.rx), Endian.little);
    _bd.setInt16(14, _i16(s.ry), Endian.little);
    _bd.setUint8(16, _u8(s.l2));
    _bd.setUint8(17, _u8(s.r2));
    int sum = 0;
    for (int i = 0; i < 18; i++) {
      sum += _buf[i];
    }
    _bd.setUint16(18, sum & 0xFFFF, Endian.little);
    return _buf;
  }

  Uint8List encodeControl({required bool audioOn}) {
    return Uint8List.fromList(<int>[magic, typeControl, audioOn ? 1 : 0, 0]);
  }
}
