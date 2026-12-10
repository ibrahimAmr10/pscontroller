import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../models/layout_model.dart';
import 'edit_layout_screen.dart';
import 'themes.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    return AnimatedBuilder(
      // Rebuild on settings changes AND when the USB link goes up/down.
      animation: Listenable.merge(<Listenable>[s, app.bridge.usbConnected]),
      builder: (BuildContext context, Widget? _) {
        return Scaffold(
          appBar: AppBar(
            title: const Text('Settings'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Done'),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: <Widget>[
              _section(context, 'USB connection'),
              _usbCard(context),
              OutlinedButton.icon(
                onPressed: app.reconnect,
                icon: const Icon(Icons.refresh),
                label: const Text('Reconnect'),
              ),

              _section(context, 'Driving'),
              SwitchListTile(
                title: const Text('Racing mode (pedals + steering)'),
                value: s.racingMode,
                onChanged: (bool v) => s.change(() => s.racingMode = v),
              ),
              SwitchListTile(
                title: const Text('Gyroscope steering'),
                subtitle: const Text('Tilt the phone like a steering wheel'),
                value: s.gyroEnabled,
                onChanged: (bool v) => s.change(() => s.gyroEnabled = v),
              ),
              SegmentedButton<int>(
                segments: const <ButtonSegment<int>>[
                  ButtonSegment<int>(value: 0, label: Text('Classic')),
                  ButtonSegment<int>(value: 1, label: Text('Full Tilt')),
                ],
                selected: <int>{s.gyroDrivingMode},
                onSelectionChanged: (Set<int> v) =>
                    s.change(() => s.gyroDrivingMode = v.first),
              ),
              if (s.gyroDrivingMode == 1) ...<Widget>[
                _slider('Pedal max angle', s.pedalMaxAngle, 15, 45,
                    (double v) => s.change(() => s.pedalMaxAngle = v),
                    decimals: 0),
                _slider('Pedal sensitivity', s.pedalSensitivity, 0.5, 2.0,
                    (double v) => s.change(() => s.pedalSensitivity = v)),
                _slider('Pedal deadzone', s.pedalDeadzone, 1, 8,
                    (double v) => s.change(() => s.pedalDeadzone = v),
                    decimals: 0),
              ],
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: app.engine.recenter,
                  icon: const Icon(Icons.screen_rotation_alt),
                  label: const Text('Re-centre steering'),
                ),
              ),

              _section(context, 'Analog'),
              _slider('Analog sensitivity', s.analogSensitivity, 0.5, 2.0,
                  (double v) => s.change(() => s.analogSensitivity = v)),
              _slider('Gyro sensitivity', s.gyroSensitivity, 0.5, 2.0,
                  (double v) => s.change(() => s.gyroSensitivity = v)),
              _slider('Deadzone', s.deadzone, 0.0, 0.15,
                  (double v) => s.change(() => s.deadzone = v),
                  percent: true),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: () => s.change(s.resetSensitivity),
                  icon: const Icon(Icons.restore),
                  label: const Text('Reset to Default'),
                ),
              ),

              _section(context, 'Haptics'),
              SwitchListTile(
                title: const Text('Proportional haptics'),
                value: s.hapticsEnabled,
                onChanged: (bool v) => s.change(() => s.hapticsEnabled = v),
              ),
              _slider('Strength', s.hapticsStrength, 0.0, 1.0,
                  (double v) => s.change(() => s.hapticsStrength = v),
                  percent: true),
              SwitchListTile(
                title: const Text('Stick / pedal haptics'),
                value: s.analogHaptics,
                onChanged: (bool v) {
                  app.bridge.stopHaptics();
                  s.change(() => s.analogHaptics = v);
                },
              ),
              ExpansionTile(
                title: const Text('Per-control strength'),
                children: <Widget>[
                  _slider('Apply to all', s.hapticOf('all'), 0, 1,
                      (double v) => s.change(() {
                            for (final String id in <String>['all', ...kSpecs.keys]) {
                              s.hapticMap[id] = v;
                            }
                          }),
                      percent: true),
                  for (final ElementSpec e in kSpecs.values)
                    _slider(e.label, s.hapticOf(e.id), 0, 1,
                        (double v) => s.change(() => s.hapticMap[e.id] = v),
                        percent: true),
                  TextButton(
                    onPressed: () => s.change(s.hapticMap.clear),
                    child: const Text('Reset haptics'),
                  ),
                ],
              ),
              _section(context, 'Floating sticks'),
              for (final String id in s.floating.keys) ...<Widget>[
                SwitchListTile(
                  title: Text('${kSpecs[id]!.label}: floating'),
                  value: s.floating[id]!,
                  onChanged: (bool v) => s.change(() => s.floating[id] = v),
                ),
                if (s.floating[id]!)
                  _slider('Zone radius', s.floatZone[id]!, 0.2, 1.2,
                      (double v) => s.change(() => s.floatZone[id] = v)),
              ],

              _section(context, 'PC audio on the phone'),
              SwitchListTile(
                title: const Text('Mute (stops the stream)'),
                value: s.audioMuted,
                onChanged: (bool v) => s.change(() => s.audioMuted = v),
              ),
              _slider('Volume', s.audioVolume, 0.0, 1.0,
                  (double v) => s.change(() => s.audioVolume = v),
                  percent: true),
              const SizedBox(height: 4),
              SegmentedButton<int>(
                segments: const <ButtonSegment<int>>[
                  ButtonSegment<int>(value: 0, label: Text('Speaker')),
                  ButtonSegment<int>(value: 1, label: Text('Haptic')),
                  ButtonSegment<int>(value: 2, label: Text('Both')),
                ],
                selected: <int>{s.audioMode},
                onSelectionChanged: (Set<int> v) =>
                    s.change(() => s.audioMode = v.first),
              ),
              // Over USB the jitter is tiny; the native player keeps at most
              // 4 x 5 ms queued, so the useful range is 5..15 ms.
              _slider('Jitter buffer (ms)', s.audioBufferMs.toDouble(), 5, 15,
                  (double v) =>
                      s.change(() => s.audioBufferMs = (v / 5).round() * 5),
                  divisions: 2, decimals: 0),

              _section(context, 'Theme'),
              Wrap(
                spacing: 8,
                children: <Widget>[
                  for (final PadTheme t in kThemes)
                    ChoiceChip(
                      label: Text(t.name),
                      selected: s.themeId == t.id,
                      onSelected: (_) => s.change(() => s.themeId = t.id),
                    ),
                ],
              ),

              _section(context, 'Layout'),
              Wrap(
                spacing: 8,
                children: <Widget>[
                  FilledButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => EditLayoutScreen(app: app)),
                    ),
                    icon: const Icon(Icons.open_with),
                    label: Text(
                        'Edit ${s.racingMode ? 'racing' : 'normal'} layout'),
                  ),
                  OutlinedButton.icon(
                    onPressed: s.resetActiveLayout,
                    icon: const Icon(Icons.restore),
                    label: const Text('Reset layout'),
                  ),
                ],
              ),
              for (int n = 1; n <= 3; n++)
                Row(
                  children: <Widget>[
                    Expanded(child: Text('Saved layout $n')),
                    TextButton(
                        onPressed: () => s.saveSlot(n),
                        child: const Text('Save')),
                    TextButton(
                        onPressed: s.hasSlot(n) ? () => s.loadSlot(n) : null,
                        child: const Text('Load')),
                  ],
                ),
              const SizedBox(height: 32),
            ],
          ),
        );
      },
    );
  }

  Widget _usbCard(BuildContext context) {
    final bool connected = app.sender.isConnected;
    final Color color = connected ? Colors.greenAccent : Colors.amberAccent;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(connected ? Icons.usb : Icons.usb_off, color: color),
                const SizedBox(width: 10),
                Text(
                  app.sender.status,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(color: color),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'No Wi-Fi or Personal Hotspot needed. Connect the cable, tap Trust, '
              'keep this app open on screen, and run server.py on the PC '
              '(it starts the USB tunnels by itself).',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Text(
              'Listening on TCP ${AppController.controlPort} (control) and '
              '${AppController.audioPort} (audio).',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(BuildContext context, String title) => Padding(
        padding: const EdgeInsets.only(top: 22, bottom: 6),
        child: Text(title, style: Theme.of(context).textTheme.titleMedium),
      );

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged, {
    bool percent = false,
    int? divisions,
    int decimals = 2,
  }) {
    final double shown = value.clamp(min, max).toDouble();
    final String text =
        percent ? '${(shown * 100).round()}%' : shown.toStringAsFixed(decimals);
    return Row(
      children: <Widget>[
        SizedBox(width: 140, child: Text(label)),
        Expanded(
          child: Slider(
            value: shown,
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
        SizedBox(width: 48, child: Text(text, textAlign: TextAlign.end)),
      ],
    );
  }
}
