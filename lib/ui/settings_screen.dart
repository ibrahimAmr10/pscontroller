import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import 'edit_layout_screen.dart';
import 'themes.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.app});

  final AppController app;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _ip;
  late final TextEditingController _port;
  late final TextEditingController _audioPort;
  String? _error;

  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    final s = app.settings;
    _ip = TextEditingController(text: s.serverIp);
    _port = TextEditingController(text: s.serverPort.toString());
    _audioPort = TextEditingController(text: s.audioPort.toString());
  }

  @override
  void dispose() {
    _ip.dispose();
    _port.dispose();
    _audioPort.dispose();
    super.dispose();
  }

  Future<void> _applyConnection() async {
    final String ip = _ip.text.trim();
    final int? port = int.tryParse(_port.text.trim());
    final int? audioPort = int.tryParse(_audioPort.text.trim());
    if (!_isValidIpv4(ip)) {
      setState(() => _error = 'Enter a valid IPv4 address, e.g. 192.168.1.20');
      return;
    }
    if (port == null || port < 1 || port > 65535 ||
        audioPort == null || audioPort < 1 || audioPort > 65535) {
      setState(() => _error = 'Ports must be between 1 and 65535');
      return;
    }
    setState(() => _error = null);
    await app.settings.change(() {
      app.settings.serverIp = ip;
      app.settings.serverPort = port;
      app.settings.audioPort = audioPort;
    });
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Connection settings applied')),
      );
    }
  }

  /// Minimal IPv4 check (avoids importing dart:io just for validation).
  bool _isValidIpv4(String ip) {
    final List<String> parts = ip.split('.');
    if (parts.length != 4) return false;
    for (final String p in parts) {
      final int? n = int.tryParse(p);
      if (n == null || n < 0 || n > 255) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    return AnimatedBuilder(
      animation: s,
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
              _section('Connection (PC)'),
              TextField(
                controller: _ip,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'PC IP address',
                  helperText:
                      'Wi-Fi: the PC LAN IP shown by server.py. USB Personal Hotspot: usually 172.20.10.2.',
                  errorText: _error,
                ),
              ),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _port,
                      keyboardType: TextInputType.number,
                      decoration:
                          const InputDecoration(labelText: 'Control port (UDP)'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _audioPort,
                      keyboardType: TextInputType.number,
                      decoration:
                          const InputDecoration(labelText: 'Audio port (UDP)'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton(
                  onPressed: _applyConnection,
                  child: const Text('Apply'),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Status: ${app.sender.status}',
                    style: Theme.of(context).textTheme.bodySmall),
              ),

              _section('Driving'),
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
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: app.engine.recenter,
                  icon: const Icon(Icons.screen_rotation_alt),
                  label: const Text('Re-centre steering'),
                ),
              ),

              _section('Analog'),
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

              _section('Haptics'),
              SwitchListTile(
                title: const Text('Proportional haptics'),
                value: s.hapticsEnabled,
                onChanged: (bool v) => s.change(() => s.hapticsEnabled = v),
              ),
              _slider('Strength', s.hapticsStrength, 0.0, 1.0,
                  (double v) => s.change(() => s.hapticsStrength = v),
                  percent: true),

              _section('PC audio on the phone'),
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
              _slider('Jitter buffer (ms)', s.audioBufferMs.toDouble(), 10, 60,
                  (double v) => s.change(() => s.audioBufferMs = (v / 5).round() * 5),
                  divisions: 10, decimals: 0),

              _section('Theme'),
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

              _section('Layout'),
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
              const SizedBox(height: 32),
            ],
          ),
        );
      },
    );
  }

  Widget _section(String title) => Padding(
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
    final String shown = percent
        ? '${(value * 100).round()}%'
        : value.toStringAsFixed(decimals);
    return Row(
      children: <Widget>[
        SizedBox(width: 140, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
        SizedBox(width: 48, child: Text(shown, textAlign: TextAlign.end)),
      ],
    );
  }
}
