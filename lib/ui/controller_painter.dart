import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/input_engine.dart';
import '../core/protocol.dart';
import '../models/layout_model.dart';
import 'themes.dart';

/// Draws the whole controller on one canvas (cheap, and repainted directly by
/// the [InputEngine] listenable without rebuilding any widget).
class ControllerPainter extends CustomPainter {
  ControllerPainter({
    required this.theme,
    required this.layout,
    required this.visible,
    this.engine,
    this.showHitboxes = false,
    this.selectedId,
    Listenable? repaint,
  }) : super(repaint: repaint);

  final PadTheme theme;
  final Map<String, ElementLayout> layout;
  final Set<String> visible;
  final InputEngine? engine;
  final bool showHitboxes;
  final String? selectedId;

  final Map<int, TextPainter> _textCache = <int, TextPainter>{};

  @override
  void paint(Canvas canvas, Size size) {
    for (final String id in kDrawOrder) {
      if (!visible.contains(id)) continue;
      final ElementLayout? lay = layout[id];
      final ElementSpec? spec = kSpecs[id];
      if (lay == null || spec == null) continue;
      _drawElement(canvas, size, spec, lay);
    }
    if (engine != null && engine!.steeringVisible) {
      _drawSteering(canvas, size, engine!.steering);
    }
  }

  // ------------------------------------------------------------ helpers

  Paint _fill(bool pressed) => Paint()
    ..style = PaintingStyle.fill
    ..color = pressed ? theme.buttonPressed : theme.button;

  Paint _stroke(double width) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..color = theme.outline;

  Paint _glow(double width) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = width * 2.2
    ..color = theme.outline.withAlpha(150)
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7);

  void _text(Canvas canvas, String text, Offset center, double fontSize,
      Color color) {
    final int key = Object.hash(text, fontSize.round(), color);
    TextPainter? tp = _textCache[key];
    if (tp == null) {
      tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: color,
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.5,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      _textCache[key] = tp;
    }
    tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
  }

  bool _isPressed(String id) => engine?.pressed.contains(id) ?? false;

  // ------------------------------------------------------------ dispatch

  void _drawElement(
      Canvas canvas, Size size, ElementSpec spec, ElementLayout lay) {
    final Rect r = lay.visualRect(size, spec.aspect);
    switch (spec.kind) {
      case ElementKind.dpad:
        _drawDpad(canvas, r, engine?.dpadMask ?? 0);
        break;
      case ElementKind.stick:
        final Offset? o = engine?.stickOrigin[spec.id];
        _drawStick(canvas, o == null ? r : r.shift(o - r.center),
            engine?.stickVec[spec.id] ?? Offset.zero);
        break;
      case ElementKind.symbol:
        _drawRoundButton(canvas, r, _isPressed(spec.id), '');
        _drawSymbol(
          canvas,
          r.center,
          r.width / 2 * 0.46,
          spec.symbol!,
          theme.symbolColor(spec.symbol!.name),
        );
        break;
      case ElementKind.round:
        _drawRoundButton(canvas, r, _isPressed(spec.id), spec.label);
        break;
      case ElementKind.shoulder:
        _drawRRectButton(canvas, r, _isPressed(spec.id), spec.label,
            r.height * 0.35, r.height * 0.42);
        break;
      case ElementKind.pill:
        _drawRRectButton(canvas, r, _isPressed(spec.id), spec.label,
            r.height / 2, r.height * 0.34);
        break;
      case ElementKind.pedal:
        _drawPedal(canvas, r, engine?.pedalValue[spec.id] ?? 0.0, spec.label);
        break;
    }

    if (showHitboxes) {
      final Paint hb = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0x66FFFFFF);
      final bool circular = spec.kind == ElementKind.stick ||
          spec.kind == ElementKind.symbol ||
          spec.kind == ElementKind.round;
      if (circular) {
        canvas.drawCircle(
            r.center, r.width / 2 + lay.hitPad * size.height, hb);
      } else {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
              lay.hitRect(size, spec.aspect), const Radius.circular(6)),
          hb,
        );
      }
    }
    if (selectedId == spec.id) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            r.inflate(5), Radius.circular(math.min(r.width, r.height) * 0.3)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = theme.accent,
      );
    }
  }

  // ------------------------------------------------------------- shapes

  void _drawRoundButton(Canvas canvas, Rect r, bool pressed, String label) {
    final Offset c = r.center;
    final double rad = r.width / 2;
    if (theme.glow) canvas.drawCircle(c, rad, _glow(2.0));
    canvas.drawCircle(c, rad, _fill(pressed));
    canvas.drawCircle(c, rad, _stroke(1.6));
    if (label.isNotEmpty) {
      _text(canvas, label, c, rad * 0.75, theme.label);
    }
  }

  void _drawRRectButton(Canvas canvas, Rect r, bool pressed, String label,
      double radius, double fontSize) {
    final RRect rr = RRect.fromRectAndRadius(r, Radius.circular(radius));
    if (theme.glow) canvas.drawRRect(rr, _glow(2.0));
    canvas.drawRRect(rr, _fill(pressed));
    canvas.drawRRect(rr, _stroke(1.6));
    _text(canvas, label, r.center, fontSize, theme.label);
  }

  void _drawSymbol(
      Canvas canvas, Offset c, double rad, PadSymbol symbol, Color color) {
    final Paint p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = rad * 0.22
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    switch (symbol) {
      case PadSymbol.circle:
        canvas.drawCircle(c, rad * 0.95, p);
        break;
      case PadSymbol.cross:
        canvas.drawLine(
            c + Offset(-rad * 0.85, -rad * 0.85), c + Offset(rad * 0.85, rad * 0.85), p);
        canvas.drawLine(
            c + Offset(rad * 0.85, -rad * 0.85), c + Offset(-rad * 0.85, rad * 0.85), p);
        break;
      case PadSymbol.square:
        canvas.drawRect(Rect.fromCenter(center: c, width: rad * 1.7, height: rad * 1.7), p);
        break;
      case PadSymbol.triangle:
        final Path path = Path()
          ..moveTo(c.dx, c.dy - rad)
          ..lineTo(c.dx + rad * 0.95, c.dy + rad * 0.7)
          ..lineTo(c.dx - rad * 0.95, c.dy + rad * 0.7)
          ..close();
        canvas.drawPath(path, p);
        break;
    }
  }

  void _drawStick(Canvas canvas, Rect r, Offset vec) {
    final Offset c = r.center;
    final double rad = r.width / 2;
    if (theme.glow) canvas.drawCircle(c, rad, _glow(2.0));
    canvas.drawCircle(c, rad, Paint()..color = theme.stickBase);
    canvas.drawCircle(c, rad, _stroke(1.6));
    // faint inner ring
    canvas.drawCircle(
      c,
      rad * 0.62,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = theme.outline.withAlpha(90),
    );
    final Offset knob = c + vec * (rad * 0.5);
    final double kr = rad * 0.48;
    canvas.drawCircle(knob, kr, Paint()..color = theme.stickKnob);
    canvas.drawCircle(
      knob,
      kr,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = theme.knobRing,
    );
    canvas.drawCircle(
      knob,
      kr * 0.55,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = theme.knobRing.withAlpha(110),
    );
  }

  void _drawDpad(Canvas canvas, Rect r, int mask) {
    final double arm = r.width / 3;
    final Offset c = r.center;
    final double rad = arm * 0.25;
    final RRect horizontal = RRect.fromRectAndRadius(
      Rect.fromCenter(center: c, width: r.width, height: arm),
      Radius.circular(rad),
    );
    final RRect vertical = RRect.fromRectAndRadius(
      Rect.fromCenter(center: c, width: arm, height: r.height),
      Radius.circular(rad),
    );
    final Path plus = Path()
      ..addRRect(horizontal)
      ..addRRect(vertical);

    if (theme.glow) canvas.drawPath(plus, _glow(2.0));
    canvas.drawPath(plus, _fill(false));

    final Paint hot = _fill(true);
    if (mask & DpadBit.up != 0) {
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTRB(c.dx - arm / 2, r.top, c.dx + arm / 2, c.dy),
              Radius.circular(rad)),
          hot);
    }
    if (mask & DpadBit.down != 0) {
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTRB(c.dx - arm / 2, c.dy, c.dx + arm / 2, r.bottom),
              Radius.circular(rad)),
          hot);
    }
    if (mask & DpadBit.left != 0) {
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTRB(r.left, c.dy - arm / 2, c.dx, c.dy + arm / 2),
              Radius.circular(rad)),
          hot);
    }
    if (mask & DpadBit.right != 0) {
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTRB(c.dx, c.dy - arm / 2, r.right, c.dy + arm / 2),
              Radius.circular(rad)),
          hot);
    }
    canvas.drawPath(plus, _stroke(1.6));

    // direction arrows
    final Paint arrow = Paint()..color = theme.label;
    final double a = arm * 0.20;
    final double d = r.width * 0.39;
    void tri(Offset tip, Offset b1, Offset b2) {
      canvas.drawPath(
        Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(b1.dx, b1.dy)
          ..lineTo(b2.dx, b2.dy)
          ..close(),
        arrow,
      );
    }

    tri(c + Offset(0, -d), c + Offset(-a, -d + a * 1.4), c + Offset(a, -d + a * 1.4));
    tri(c + Offset(0, d), c + Offset(-a, d - a * 1.4), c + Offset(a, d - a * 1.4));
    tri(c + Offset(-d, 0), c + Offset(-d + a * 1.4, -a), c + Offset(-d + a * 1.4, a));
    tri(c + Offset(d, 0), c + Offset(d - a * 1.4, -a), c + Offset(d - a * 1.4, a));
  }

  void _drawPedal(Canvas canvas, Rect r, double value, String label) {
    final RRect rr =
        RRect.fromRectAndRadius(r, Radius.circular(r.width * 0.22));
    if (theme.glow) canvas.drawRRect(rr, _glow(2.0));
    canvas.drawRRect(rr, _fill(false));
    if (value > 0) {
      final double h = r.height * value;
      canvas.save();
      canvas.clipRRect(rr);
      canvas.drawRect(
        Rect.fromLTRB(r.left, r.bottom - h, r.right, r.bottom),
        Paint()..color = theme.accent.withAlpha(170),
      );
      canvas.restore();
    }
    final Paint rib = Paint()
      ..color = theme.outline.withAlpha(160)
      ..strokeWidth = 2;
    for (int i = 1; i < 8; i++) {
      final double y = r.top + r.height * i / 8;
      canvas.drawLine(
        Offset(r.left + r.width * 0.18, y),
        Offset(r.right - r.width * 0.18, y),
        rib,
      );
    }
    canvas.drawRRect(rr, _stroke(1.8));
    _text(canvas, label, Offset(r.center.dx, r.top + r.height * 0.07),
        r.width * 0.2, theme.label);
  }

  void _drawSteering(Canvas canvas, Size size, double steering) {
    final double w = size.width * 0.22;
    final double y = size.height * 0.035;
    final Offset c = Offset(size.width / 2, y);
    canvas.drawLine(
      c + Offset(-w / 2, 0),
      c + Offset(w / 2, 0),
      Paint()
        ..color = theme.outline
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawLine(
      c + Offset(0, -6),
      c + Offset(0, 6),
      Paint()
        ..color = theme.label.withAlpha(150)
        ..strokeWidth = 2,
    );
    canvas.drawCircle(
      c + Offset(steering * w / 2, 0),
      6,
      Paint()..color = theme.accent,
    );
  }

  @override
  bool shouldRepaint(covariant ControllerPainter oldDelegate) => true;
}
