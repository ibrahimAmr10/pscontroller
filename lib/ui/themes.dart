import 'package:flutter/painting.dart';

/// Visual theme that imitates a PlayStation 4 controller look.
class PadTheme {
  const PadTheme({
    required this.id,
    required this.name,
    required this.bgTop,
    required this.bgBottom,
    required this.button,
    required this.buttonPressed,
    required this.outline,
    required this.label,
    required this.stickBase,
    required this.stickKnob,
    required this.knobRing,
    required this.symbolTriangle,
    required this.symbolCircle,
    required this.symbolCross,
    required this.symbolSquare,
    required this.accent,
    this.glow = false,
  });

  final String id;
  final String name;
  final Color bgTop;
  final Color bgBottom;
  final Color button;
  final Color buttonPressed;
  final Color outline;
  final Color label;
  final Color stickBase;
  final Color stickKnob;
  final Color knobRing;
  final Color symbolTriangle;
  final Color symbolCircle;
  final Color symbolCross;
  final Color symbolSquare;
  final Color accent;

  /// Neon glow around outlines (translucent theme).
  final bool glow;

  Color symbolColor(String symbolName) {
    switch (symbolName) {
      case 'triangle':
        return symbolTriangle;
      case 'circle':
        return symbolCircle;
      case 'cross':
        return symbolCross;
      default:
        return symbolSquare;
    }
  }
}

const PadTheme kThemeClassic = PadTheme(
  id: 'classic',
  name: 'Classic Black',
  bgTop: Color(0xFF14161B),
  bgBottom: Color(0xFF0A0B0E),
  button: Color(0xFF2B2E36),
  buttonPressed: Color(0xFF50566A),
  outline: Color(0xFF3C404A),
  label: Color(0xFFB9BDC8),
  stickBase: Color(0xFF1E2026),
  stickKnob: Color(0xFF3A3E48),
  knobRing: Color(0xFF565B68),
  symbolTriangle: Color(0xFF3FC9A5),
  symbolCircle: Color(0xFFE5535F),
  symbolCross: Color(0xFF5B8CE6),
  symbolSquare: Color(0xFFE08BC4),
  accent: Color(0xFF4C8DFF),
);

const PadTheme kThemeAnniversary = PadTheme(
  id: 'anniversary',
  name: '20th Anniversary Grey',
  bgTop: Color(0xFFC9CED6),
  bgBottom: Color(0xFF9AA1AB),
  button: Color(0xFF7A808A),
  buttonPressed: Color(0xFF4A505A),
  outline: Color(0xFF5A606A),
  label: Color(0xFFF2F4F7),
  stickBase: Color(0xFF6B717B),
  stickKnob: Color(0xFF8A909A),
  knobRing: Color(0xFFB5BAC2),
  symbolTriangle: Color(0xFF1F7A63),
  symbolCircle: Color(0xFFA32F3A),
  symbolCross: Color(0xFF2B559A),
  symbolSquare: Color(0xFF8E4D7B),
  accent: Color(0xFF2A5FD0),
);

const PadTheme kThemeNeon = PadTheme(
  id: 'neon',
  name: 'Neon Translucent',
  bgTop: Color(0xFF07080F),
  bgBottom: Color(0xFF020308),
  button: Color(0x1F00E5FF),
  buttonPressed: Color(0x6600E5FF),
  outline: Color(0xFF00E5FF),
  label: Color(0xFF9DF6FF),
  stickBase: Color(0x1400E5FF),
  stickKnob: Color(0x3300E5FF),
  knobRing: Color(0xFF00E5FF),
  symbolTriangle: Color(0xFF39FFB0),
  symbolCircle: Color(0xFFFF3D6E),
  symbolCross: Color(0xFF4DA3FF),
  symbolSquare: Color(0xFFFF6BE5),
  accent: Color(0xFFFF2BD6),
  glow: true,
);

const List<PadTheme> kThemes = <PadTheme>[
  kThemeClassic,
  kThemeAnniversary,
  kThemeNeon,
];

PadTheme themeById(String id) {
  for (final PadTheme t in kThemes) {
    if (t.id == id) return t;
  }
  return kThemeClassic;
}
