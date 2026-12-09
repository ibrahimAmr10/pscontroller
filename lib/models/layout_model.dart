import 'dart:ui';

import '../core/protocol.dart';

enum ElementKind { dpad, stick, symbol, round, shoulder, pill, pedal }

enum PadSymbol { triangle, circle, cross, square }

/// Static description of a controller element.
class ElementSpec {
  const ElementSpec(
    this.id,
    this.kind,
    this.aspect,
    this.label, {
    this.bit = 0,
    this.symbol,
  });

  final String id;
  final ElementKind kind;

  /// width / height of the visual shape.
  final double aspect;
  final String label;

  /// Button bit sent to the PC (0 for sticks, dpad and pedals).
  final int bit;
  final PadSymbol? symbol;
}

const Map<String, ElementSpec> kSpecs = <String, ElementSpec>{
  'dpad': ElementSpec('dpad', ElementKind.dpad, 1.0, 'D-Pad'),
  'stick_l': ElementSpec('stick_l', ElementKind.stick, 1.0, 'Left stick'),
  'stick_r': ElementSpec('stick_r', ElementKind.stick, 1.0, 'Right stick'),
  'cross': ElementSpec('cross', ElementKind.symbol, 1.0, 'Cross',
      bit: Btn.cross, symbol: PadSymbol.cross),
  'circle': ElementSpec('circle', ElementKind.symbol, 1.0, 'Circle',
      bit: Btn.circle, symbol: PadSymbol.circle),
  'square': ElementSpec('square', ElementKind.symbol, 1.0, 'Square',
      bit: Btn.square, symbol: PadSymbol.square),
  'triangle': ElementSpec('triangle', ElementKind.symbol, 1.0, 'Triangle',
      bit: Btn.triangle, symbol: PadSymbol.triangle),
  'l1': ElementSpec('l1', ElementKind.shoulder, 2.4, 'L1', bit: Btn.l1),
  'r1': ElementSpec('r1', ElementKind.shoulder, 2.4, 'R1', bit: Btn.r1),
  'l2': ElementSpec('l2', ElementKind.shoulder, 2.4, 'L2', bit: Btn.l2),
  'r2': ElementSpec('r2', ElementKind.shoulder, 2.4, 'R2', bit: Btn.r2),
  'share': ElementSpec('share', ElementKind.pill, 2.2, 'SHARE', bit: Btn.share),
  'options':
      ElementSpec('options', ElementKind.pill, 2.2, 'OPTIONS', bit: Btn.options),
  'touchpad':
      ElementSpec('touchpad', ElementKind.pill, 3.6, 'TOUCHPAD', bit: Btn.touchpad),
  'ps': ElementSpec('ps', ElementKind.round, 1.0, 'PS', bit: Btn.ps),
  'l3': ElementSpec('l3', ElementKind.round, 1.0, 'L3', bit: Btn.l3),
  'r3': ElementSpec('r3', ElementKind.round, 1.0, 'R3', bit: Btn.r3),
  'pedal_brake': ElementSpec('pedal_brake', ElementKind.pedal, 0.42, 'BRAKE'),
  'pedal_gas': ElementSpec('pedal_gas', ElementKind.pedal, 0.42, 'GAS'),
};

/// Back-to-front drawing order.
const List<String> kDrawOrder = <String>[
  'pedal_brake',
  'pedal_gas',
  'l2',
  'r2',
  'l1',
  'r1',
  'dpad',
  'stick_l',
  'stick_r',
  'cross',
  'circle',
  'square',
  'triangle',
  'share',
  'options',
  'touchpad',
  'ps',
  'l3',
  'r3',
];

/// Position/size of one element. Everything is relative (0.0 .. 1.0):
///  * [cx], [cy]  centre as a fraction of the pad area width / height
///  * [size]      visual HEIGHT as a fraction of the pad area height
///                (width = height * aspect, so shapes keep their proportions)
///  * [hitPad]    extra touch margin on every side, as a fraction of the height
class ElementLayout {
  const ElementLayout(this.cx, this.cy, this.size, [this.hitPad = 0.02]);

  final double cx;
  final double cy;
  final double size;
  final double hitPad;

  ElementLayout copyWith({double? cx, double? cy, double? size, double? hitPad}) {
    return ElementLayout(
      cx ?? this.cx,
      cy ?? this.cy,
      size ?? this.size,
      hitPad ?? this.hitPad,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'cx': cx,
        'cy': cy,
        'size': size,
        'hitPad': hitPad,
      };

  factory ElementLayout.fromJson(Map<String, dynamic> j) {
    return ElementLayout(
      (j['cx'] as num).toDouble(),
      (j['cy'] as num).toDouble(),
      (j['size'] as num).toDouble(),
      (j['hitPad'] as num?)?.toDouble() ?? 0.02,
    );
  }

  Rect visualRect(Size area, double aspect) {
    final double h = size * area.height;
    final double w = h * aspect;
    return Rect.fromCenter(
      center: Offset(cx * area.width, cy * area.height),
      width: w,
      height: h,
    );
  }

  Rect hitRect(Size area, double aspect) =>
      visualRect(area, aspect).inflate(hitPad * area.height);

  bool hits(Offset p, Size area, ElementSpec spec) {
    final Rect v = visualRect(area, spec.aspect);
    final double pad = hitPad * area.height;
    switch (spec.kind) {
      case ElementKind.stick:
      case ElementKind.symbol:
      case ElementKind.round:
        return (p - v.center).distance <= v.width / 2 + pad;
      case ElementKind.dpad:
      case ElementKind.shoulder:
      case ElementKind.pill:
      case ElementKind.pedal:
        return v.inflate(pad).contains(p);
    }
  }
}

Map<String, ElementLayout> defaultNormalLayout() => <String, ElementLayout>{
      'l2': const ElementLayout(0.09, 0.10, 0.15),
      'l1': const ElementLayout(0.09, 0.27, 0.15),
      'r2': const ElementLayout(0.91, 0.10, 0.15),
      'r1': const ElementLayout(0.91, 0.27, 0.15),
      'dpad': const ElementLayout(0.13, 0.55, 0.34),
      'stick_l': const ElementLayout(0.34, 0.78, 0.30),
      'stick_r': const ElementLayout(0.66, 0.78, 0.30),
      'triangle': const ElementLayout(0.86, 0.43, 0.15),
      'cross': const ElementLayout(0.86, 0.75, 0.15),
      'square': const ElementLayout(0.785, 0.59, 0.15),
      'circle': const ElementLayout(0.935, 0.59, 0.15),
      'share': const ElementLayout(0.31, 0.10, 0.10),
      'touchpad': const ElementLayout(0.50, 0.13, 0.17),
      'options': const ElementLayout(0.69, 0.10, 0.10),
      'ps': const ElementLayout(0.50, 0.60, 0.12),
      'l3': const ElementLayout(0.42, 0.45, 0.10),
      'r3': const ElementLayout(0.58, 0.45, 0.10),
    };

Map<String, ElementLayout> defaultRacingLayout() => <String, ElementLayout>{
      'pedal_brake': const ElementLayout(0.09, 0.64, 0.58),
      'pedal_gas': const ElementLayout(0.91, 0.64, 0.58),
      'l1': const ElementLayout(0.09, 0.10, 0.15),
      'r1': const ElementLayout(0.91, 0.10, 0.15),
      'dpad': const ElementLayout(0.26, 0.42, 0.28),
      'stick_l': const ElementLayout(0.26, 0.78, 0.28),
      'stick_r': const ElementLayout(0.50, 0.80, 0.24),
      'triangle': const ElementLayout(0.74, 0.42, 0.14),
      'cross': const ElementLayout(0.74, 0.72, 0.14),
      'square': const ElementLayout(0.665, 0.57, 0.14),
      'circle': const ElementLayout(0.815, 0.57, 0.14),
      'share': const ElementLayout(0.31, 0.10, 0.10),
      'options': const ElementLayout(0.69, 0.10, 0.10),
      'ps': const ElementLayout(0.50, 0.40, 0.12),
    };
