import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/layout_model.dart';

/// All user settings, persisted locally with shared_preferences.
class AppSettings extends ChangeNotifier {
  // Professional balanced defaults (linear response, 2 % deadzone).
  static const double defaultAnalogSensitivity = 1.0;
  static const double defaultGyroSensitivity = 1.0;
  static const double defaultDeadzone = 0.02;

  late SharedPreferences _prefs;

  // Connection
  String serverIp = '';
  int serverPort = 5005;
  int audioPort = 5006;

  // Look
  String themeId = 'classic';

  // Analog / motion
  double analogSensitivity = defaultAnalogSensitivity;
  double gyroSensitivity = defaultGyroSensitivity;
  double deadzone = defaultDeadzone;
  bool racingMode = false;
  bool gyroEnabled = true;

  /// 0 = Classic (steering only), 1 = Full Tilt (steering + pedals).
  int gyroDrivingMode = 0;
  double pedalMaxAngle = 30;
  double pedalSensitivity = 1.0;
  double pedalDeadzone = 3;
  bool get fullTilt => racingMode && gyroEnabled && gyroDrivingMode == 1;

  // Haptics
  bool hapticsEnabled = true;
  double hapticsStrength = 1.0;
  bool analogHaptics = true;
  Map<String, double> hapticMap = <String, double>{};
  double hapticOf(String id) => hapticMap[id] ?? 1.0;

  Map<String, bool> floating = <String, bool>{'stick_l': false, 'stick_r': false};
  Map<String, double> floatZone = <String, double>{'stick_l': 0.5, 'stick_r': 0.5};

  // Audio
  double audioVolume = 1.0;
  bool audioMuted = false;

  /// 0 = phone speaker, 1 = haptic only, 2 = both.
  int audioMode = 0;
  int audioBufferMs = 20;

  // Layouts (one per mode, edited independently)
  Map<String, ElementLayout> normalLayout = defaultNormalLayout();
  Map<String, ElementLayout> racingLayout = defaultRacingLayout();

  Map<String, ElementLayout> get activeLayout =>
      racingMode ? racingLayout : normalLayout;

  /// Elements shown on the controller screen right now.
  Set<String> get visibleIds {
    if (!racingMode) return normalLayout.keys.toSet();
    return racingLayout.keys
        .where((String k) => !(gyroEnabled && k == 'stick_l'))
        .toSet();
  }

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    analogHaptics = _prefs.getBool('analogHaptics') ?? true;
    try {
      (jsonDecode(_prefs.getString('hapticMap') ?? '{}') as Map<String, dynamic>)
          .forEach((String k, dynamic v) => hapticMap[k] = (v as num).toDouble());
    } catch (_) {}
    for (final String id in floating.keys.toList()) {
      floating[id] = _prefs.getBool('float_$id') ?? false;
      floatZone[id] = _prefs.getDouble('zone_$id') ?? 0.5;
    }
    serverIp = _prefs.getString('serverIp') ?? '';
    serverPort = _prefs.getInt('serverPort') ?? 5005;
    audioPort = _prefs.getInt('audioPort') ?? 5006;
    themeId = _prefs.getString('themeId') ?? 'classic';
    analogSensitivity =
        _prefs.getDouble('analogSensitivity') ?? defaultAnalogSensitivity;
    gyroSensitivity =
        _prefs.getDouble('gyroSensitivity') ?? defaultGyroSensitivity;
    deadzone = _prefs.getDouble('deadzone') ?? defaultDeadzone;
    racingMode = _prefs.getBool('racingMode') ?? false;
    gyroEnabled = _prefs.getBool('gyroEnabled') ?? true;
    gyroDrivingMode = _prefs.getInt('gyroDrivingMode') ?? 0;
    pedalMaxAngle = _prefs.getDouble('pedalMaxAngle') ?? 30;
    pedalSensitivity = _prefs.getDouble('pedalSensitivity') ?? 1.0;
    pedalDeadzone = _prefs.getDouble('pedalDeadzone') ?? 3;
    hapticsEnabled = _prefs.getBool('hapticsEnabled') ?? true;
    hapticsStrength = _prefs.getDouble('hapticsStrength') ?? 1.0;
    audioVolume = _prefs.getDouble('audioVolume') ?? 1.0;
    audioMuted = _prefs.getBool('audioMuted') ?? false;
    audioMode = _prefs.getInt('audioMode') ?? 0;
    audioBufferMs = _prefs.getInt('audioBufferMs') ?? 20;
    normalLayout = _loadLayout('layoutNormal', defaultNormalLayout());
    racingLayout = _loadLayout('layoutRacing', defaultRacingLayout());
  }

  Map<String, ElementLayout> _loadLayout(
    String key,
    Map<String, ElementLayout> defaults,
  ) {
    final Map<String, ElementLayout> result =
        Map<String, ElementLayout>.from(defaults);
    final String? raw = _prefs.getString(key);
    if (raw == null) return result;
    try {
      final Map<String, dynamic> decoded =
          jsonDecode(raw) as Map<String, dynamic>;
      decoded.forEach((String id, dynamic value) {
        if (result.containsKey(id)) {
          result[id] = ElementLayout.fromJson(
            Map<String, dynamic>.from(value as Map<dynamic, dynamic>),
          );
        }
      });
    } catch (_) {
      // corrupted data: keep defaults
    }
    return result;
  }

  String _encodeLayout(Map<String, ElementLayout> layout) => jsonEncode(
        layout.map(
          (String id, ElementLayout l) =>
              MapEntry<String, dynamic>(id, l.toJson()),
        ),
      );

  Future<void> _save() async {
    await _prefs.setBool('analogHaptics', analogHaptics);
    await _prefs.setString('hapticMap', jsonEncode(hapticMap));
    for (final String id in floating.keys) {
      await _prefs.setBool('float_$id', floating[id]!);
      await _prefs.setDouble('zone_$id', floatZone[id]!);
    }
    await _prefs.setString('serverIp', serverIp);
    await _prefs.setInt('serverPort', serverPort);
    await _prefs.setInt('audioPort', audioPort);
    await _prefs.setString('themeId', themeId);
    await _prefs.setDouble('analogSensitivity', analogSensitivity);
    await _prefs.setDouble('gyroSensitivity', gyroSensitivity);
    await _prefs.setDouble('deadzone', deadzone);
    await _prefs.setBool('racingMode', racingMode);
    await _prefs.setBool('gyroEnabled', gyroEnabled);
    await _prefs.setInt('gyroDrivingMode', gyroDrivingMode);
    await _prefs.setDouble('pedalMaxAngle', pedalMaxAngle);
    await _prefs.setDouble('pedalSensitivity', pedalSensitivity);
    await _prefs.setDouble('pedalDeadzone', pedalDeadzone);
    await _prefs.setBool('hapticsEnabled', hapticsEnabled);
    await _prefs.setDouble('hapticsStrength', hapticsStrength);
    await _prefs.setDouble('audioVolume', audioVolume);
    await _prefs.setBool('audioMuted', audioMuted);
    await _prefs.setInt('audioMode', audioMode);
    await _prefs.setInt('audioBufferMs', audioBufferMs);
  }

  /// Mutate settings, notify listeners and persist.
  Future<void> change(void Function() mutate) async {
    mutate();
    notifyListeners();
    await _save();
  }

  /// "Reset to Default" for the analog / gyro / deadzone controls.
  void resetSensitivity() {
    analogSensitivity = defaultAnalogSensitivity;
    gyroSensitivity = defaultGyroSensitivity;
    deadzone = defaultDeadzone;
    pedalMaxAngle = 30;
    pedalSensitivity = 1.0;
    pedalDeadzone = 3;
  }

  // ---------------------------------------------------------------- layouts

  /// Update one element of the active layout. Call [commitLayouts] when a drag
  /// or slider interaction ends so it is written to disk only once.
  void setElementLayout(String id, ElementLayout layout) {
    activeLayout[id] = layout;
    notifyListeners();
  }

  Future<void> commitLayouts() async {
    await _prefs.setString('layoutNormal', _encodeLayout(normalLayout));
    await _prefs.setString('layoutRacing', _encodeLayout(racingLayout));
  }

  String _slotKey(int n) => 'slot${n}_${racingMode ? 'racing' : 'normal'}';
  bool hasSlot(int n) => _prefs.containsKey(_slotKey(n));
  Future<void> saveSlot(int n) async {
    await _prefs.setString(_slotKey(n), _encodeLayout(activeLayout));
    notifyListeners();
  }

  Future<void> loadSlot(int n) async {
    if (racingMode) {
      racingLayout = _loadLayout(_slotKey(n), defaultRacingLayout());
    } else {
      normalLayout = _loadLayout(_slotKey(n), defaultNormalLayout());
    }
    notifyListeners();
    await commitLayouts();
  }

  Future<void> resetActiveLayout() async {
    if (racingMode) {
      racingLayout = defaultRacingLayout();
    } else {
      normalLayout = defaultNormalLayout();
    }
    notifyListeners();
    await commitLayouts();
  }
}
