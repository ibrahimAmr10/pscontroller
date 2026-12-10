import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';

import '../models/layout_model.dart';
import 'native_bridge.dart';
import 'protocol.dart';
import 'settings.dart';
import 'udp_sender.dart';

class _Binding {
  _Binding(this.id);
  final String id;
}

/// Translates raw multi-touch pointer events into [PadState] changes,
/// haptics and UDP packets. One engine serves the whole controller surface,
/// so every finger is tracked by its pointer id (true multi-touch).
class InputEngine extends ChangeNotifier {
  InputEngine({
    required this.settings,
    required this.state,
    required this.sender,
    required this.bridge,
  });

  final AppSettings settings;
  final PadState state;
  final UdpSender sender;
  final NativeBridge bridge;

  Size _area = Size.zero;
  final Map<int, _Binding> _bindings = <int, _Binding>{};
  final Map<String, double> _lastHaptic = <String, double>{};

  // Visual state read by the painter.
  final Set<String> pressed = <String>{};
  final Map<String, Offset> stickVec = <String, Offset>{};
  final Map<String, Offset> stickOrigin = <String, Offset>{};
  final Map<String, double> pedalValue = <String, double>{};
  int dpadMask = 0;
  double steering = 0;
  int _touchL2 = 0, _touchR2 = 0, _tiltL2 = 0, _tiltR2 = 0;
  bool _suspended = false;
  double? _pitchBase;
  double? _lastPitch;

  bool get steeringVisible => settings.racingMode && settings.gyroEnabled;

  // Motion
  double? _baseline;
  double? _lastAngle;

  void setArea(Size size) {
    _area = size;
  }

  // ------------------------------------------------------------- hit test

  String? _hitTest(Offset p) {
    String? best;
    double bestScore = double.infinity;
    final Map<String, ElementLayout> layout = settings.activeLayout;
    for (final String id in settings.visibleIds) {
      final ElementLayout? lay = layout[id];
      final ElementSpec? spec = kSpecs[id];
      if (lay == null || spec == null) continue;
      if (!lay.hits(p, _area, spec)) continue;
      final Offset c = lay.visualRect(_area, spec.aspect).center;
      final double score = (p - c).distance / (lay.size * _area.height);
      if (score < bestScore) {
        best = id;
        bestScore = score;
      }
    }
    return best;
  }

  /// Floating stick: own screen half, below L1/R1, inside its zone circle.
  String? _floatTest(Offset p) {
    for (final String id in settings.floating.keys) {
      if (settings.floating[id] != true || !settings.visibleIds.contains(id)) {
        continue;
      }
      final bool left = id == 'stick_l';
      if (left != (p.dx < _area.width / 2)) continue;
      final ElementLayout? top = settings.activeLayout[left ? 'l1' : 'r1'];
      if (top != null && p.dy < top.visualRect(_area, 2.4).bottom) continue;
      final Offset home =
          settings.activeLayout[id]!.visualRect(_area, 1.0).center;
      if ((p - home).distance <= settings.floatZone[id]! * _area.height) {
        return id;
      }
    }
    return null;
  }

  bool _exclusive(ElementKind kind) =>
      kind == ElementKind.stick ||
      kind == ElementKind.dpad ||
      kind == ElementKind.pedal;

  // ------------------------------------------------------- pointer events

  void onDown(PointerDownEvent e) {
    final String? id =
        _hitTest(e.localPosition) ?? _floatTest(e.localPosition);
    if (id == null) return;
    final ElementSpec spec = kSpecs[id]!;
    if (_exclusive(spec.kind) &&
        _bindings.values.any((_Binding b) => b.id == id)) {
      return;
    }
    if (settings.floating[id] == true) stickOrigin[id] = e.localPosition;
    _bindings[e.pointer] = _Binding(id);
    _update(e, id, down: true);
  }

  void onMove(PointerMoveEvent e) {
    final _Binding? b = _bindings[e.pointer];
    if (b == null) return;
    _update(e, b.id, down: false);
  }

  void onUp(PointerEvent e) {
    final _Binding? b = _bindings.remove(e.pointer);
    if (b == null) return;
    _release(b.id);
  }

  void _update(PointerEvent e, String id, {required bool down}) {
    final ElementSpec spec = kSpecs[id]!;
    switch (spec.kind) {
      case ElementKind.symbol:
      case ElementKind.round:
      case ElementKind.shoulder:
      case ElementKind.pill:
        if (down) _pressButton(spec, e);
        break;
      case ElementKind.stick:
        _updateStick(id, e.localPosition);
        break;
      case ElementKind.dpad:
        _updateDpad(id, e.localPosition);
        break;
      case ElementKind.pedal:
        _updatePedal(id, e.localPosition);
        break;
    }
  }

  void _release(String id) {
    final ElementSpec spec = kSpecs[id]!;
    switch (spec.kind) {
      case ElementKind.symbol:
      case ElementKind.round:
      case ElementKind.shoulder:
      case ElementKind.pill:
        state.buttons &= ~spec.bit;
        if (id == 'l2') _touchL2 = 0;
        if (id == 'r2') _touchR2 = 0;
        _mix();
        pressed.remove(id);
        break;
      case ElementKind.stick:
        stickVec[id] = Offset.zero;
        stickOrigin.remove(id);
        if (id == 'stick_l') {
          if (!(settings.racingMode && settings.gyroEnabled)) {
            state.lx = 0;
            state.ly = 0;
          }
        } else {
          state.rx = 0;
          state.ry = 0;
        }
        _haptic(id, 0, force: true);
        break;
      case ElementKind.dpad:
        dpadMask = 0;
        state.dpad = 0;
        break;
      case ElementKind.pedal:
        if (id == 'pedal_brake') {
          _touchL2 = 0;
        } else {
          _touchR2 = 0;
        }
        _mix();
        _haptic(id, 0, force: true);
        break;
    }
    _changed();
  }

  // -------------------------------------------------------------- buttons

  /// Haptic strength follows the contact: pressure if the device reports it,
  /// otherwise the contact ellipse radius (bigger finger area = stronger).
  double _touchIntensity(PointerEvent e) {
    double x;
    if (e.pressureMax > e.pressureMin &&
        e.pressure > 0 &&
        e.pressure != e.pressureMax) {
      x = ((e.pressure - e.pressureMin) / (e.pressureMax - e.pressureMin))
          .clamp(0.0, 1.0)
          .toDouble();
    } else {
      final double r = e.radiusMajor;
      x = r > 0 ? ((r - 4.0) / 16.0).clamp(0.0, 1.0).toDouble() : 0.6;
    }
    return 0.3 + 0.7 * x;
  }

  void _pressButton(ElementSpec spec, PointerEvent e) {
    state.buttons |= spec.bit;
    if (spec.id == 'l2') _touchL2 = 255;
    if (spec.id == 'r2') _touchR2 = 255;
    _mix();
    pressed.add(spec.id);
    if (settings.hapticsEnabled) {
      bridge.tap(
        _touchIntensity(e) * settings.hapticOf(spec.id),
        spec.kind == ElementKind.symbol ? 0.7 : 0.5,
      );
    }
    _changed();
  }

  // --------------------------------------------------------------- sticks

  /// Linear response. Deadzone is a hard cut (no rescale), so the output at
  /// half travel is exactly 50 % at sensitivity 1.0.
  Offset _shape(Offset v) {
    if (v.distance < settings.deadzone) return Offset.zero;
    Offset o = v * settings.analogSensitivity;
    final double len = o.distance;
    if (len > 1.0) o = o / len;
    return o;
  }

  void _updateStick(String id, Offset pos) {
    final ElementLayout? lay = settings.activeLayout[id];
    if (lay == null) return;
    final Rect rect = lay.visualRect(_area, 1.0);
    final double travel = rect.width / 2 * 0.8;
    Offset v = (pos - (stickOrigin[id] ?? rect.center)) / travel;
    final double len = v.distance;
    if (len > 1.0) v = v / len;
    stickVec[id] = v;

    final Offset out = _shape(v);
    final int x = (out.dx * 32767).round().clamp(-32768, 32767).toInt();
    final int y = (-out.dy * 32767).round().clamp(-32768, 32767).toInt();
    if (id == 'stick_l') {
      state.lx = x;
      state.ly = y;
    } else {
      state.rx = x;
      state.ry = y;
    }
    _haptic(id, v.distance);
    _changed();
  }

  // ----------------------------------------------------------------- dpad

  void _updateDpad(String id, Offset pos) {
    final ElementLayout? lay = settings.activeLayout[id];
    if (lay == null) return;
    final Rect rect = lay.visualRect(_area, 1.0);
    final Offset d = pos - rect.center;
    final double dist = d.distance;
    int mask = 0;
    if (dist > rect.width * 0.10) {
      final double nx = d.dx / dist;
      final double ny = d.dy / dist;
      if (ny < -0.38) mask |= DpadBit.up;
      if (ny > 0.38) mask |= DpadBit.down;
      if (nx < -0.38) mask |= DpadBit.left;
      if (nx > 0.38) mask |= DpadBit.right;
    }
    if (mask != dpadMask) {
      dpadMask = mask;
      state.dpad = mask;
      if (mask != 0 && settings.hapticsEnabled) {
        bridge.tap(0.6 * settings.hapticOf(id), 0.6);
      }
      _changed();
    }
  }

  // --------------------------------------------------------------- pedals

  void _updatePedal(String id, Offset pos) {
    final ElementLayout? lay = settings.activeLayout[id];
    final ElementSpec? spec = kSpecs[id];
    if (lay == null || spec == null) return;
    final Rect rect = lay.visualRect(_area, spec.aspect);
    // Finger at the top of the pedal = fully pressed, bottom = released.
    final double v =
        (1.0 - (pos.dy - rect.top) / rect.height).clamp(0.0, 1.0).toDouble();
    final int byte = (v * 255).round();
    if (id == 'pedal_brake') {
      _touchL2 = byte;
    } else {
      _touchR2 = byte;
    }
    _mix();
    _haptic(id, v * 0.9);
    _changed();
  }

  // -------------------------------------------------------------- haptics

  int _hapticId(String id) {
    switch (id) {
      case 'stick_l':
        return 1;
      case 'stick_r':
        return 2;
      case 'pedal_brake':
        return 3;
      default:
        return 4;
    }
  }

  void _haptic(String id, double magnitude, {bool force = false}) {
    if (!(settings.hapticsEnabled && settings.analogHaptics) && !force) return;
    final double last = _lastHaptic[id] ?? -1.0;
    if (!force && (magnitude - last).abs() < 0.03) return;
    _lastHaptic[id] = magnitude;
    bridge.analog(_hapticId(id), magnitude * settings.hapticOf(id));
  }

  // --------------------------------------------------------------- motion

  /// Highest of touch and tilt wins.
  void _mix() {
    state.l2 = math.max(_touchL2, _tiltL2);
    state.r2 = math.max(_touchR2, _tiltR2);
    pedalValue['pedal_brake'] = state.l2 / 255;
    pedalValue['pedal_gas'] = state.r2 / 255;
  }

  void setSuspended(bool value) {
    _suspended = value;
    if (value) releaseAll();
  }

  void onMotion(({double roll, double pitch}) m) {
    _lastAngle = m.roll;
    _lastPitch = m.pitch;
    if (_suspended || !(settings.racingMode && settings.gyroEnabled)) return;
    _baseline ??= m.roll;
    _pitchBase ??= m.pitch;
    final int oldX = state.lx, oldL = state.l2, oldR = state.r2;

    // Near flat, roll is mostly noise: hold the last steering value.
    if (m.pitch.abs() < 80 * math.pi / 180) {
      final double raw = m.roll - _baseline!;
      final double d = math.atan2(math.sin(raw), math.cos(raw));
      double v = (d / (math.pi / 4)) * settings.gyroSensitivity;
      v = v.clamp(-1.0, 1.0).toDouble();
      steering = v.abs() < settings.deadzone ? 0 : v;
      state.lx = (steering * 32767).round();
      state.ly = 0;
    }

    _tiltL2 = _tiltR2 = 0;
    if (settings.fullTilt) {
      final double deg = (m.pitch - _pitchBase!) * 180 / math.pi;
      final double dz = settings.pedalDeadzone;
      final double span = math.max(1.0, settings.pedalMaxAngle - dz);
      final double p = ((deg.abs() - dz) / span * settings.pedalSensitivity)
          .clamp(0.0, 1.0)
          .toDouble();
      if (deg > 0) {
        _tiltR2 = (p * 255).round();
      } else {
        _tiltL2 = (p * 255).round();
      }
    }
    _mix();
    if (state.lx != oldX || state.l2 != oldL || state.r2 != oldR) _changed();
  }

  void recenter() {
    _baseline = _lastAngle;
    _pitchBase = _lastPitch;
    steering = 0;
    _tiltL2 = _tiltR2 = 0;
    if (settings.racingMode && settings.gyroEnabled) state.lx = 0;
    _mix();
    _changed();
  }

  void resetMotion() {
    _baseline = null;
    _pitchBase = null;
    steering = 0;
    _tiltL2 = _tiltR2 = 0;
    state.lx = 0;
    state.ly = 0;
    _mix();
    _changed();
  }

  // ---------------------------------------------------------------- misc

  void _changed() {
    notifyListeners();
    sender.requestSend();
  }

  /// Release every input (app paused, screen changed, connection reset).
  void releaseAll() {
    _bindings.clear();
    pressed.clear();
    stickVec.clear();
    stickOrigin.clear();
    pedalValue.clear();
    _lastHaptic.clear();
    _touchL2 = _touchR2 = _tiltL2 = _tiltR2 = 0;
    dpadMask = 0;
    steering = 0;
    state.reset();
    bridge.stopHaptics();
    sender.sendNeutral();
    notifyListeners();
  }
}
