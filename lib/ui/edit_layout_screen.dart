import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../models/layout_model.dart';
import 'controller_painter.dart';
import 'themes.dart';

/// Edit Layout Mode: drag any element, change its visual size and its touch
/// hitbox padding independently. Changes are stored per mode (normal/racing).
class EditLayoutScreen extends StatefulWidget {
  const EditLayoutScreen({super.key, required this.app});

  final AppController app;

  @override
  State<EditLayoutScreen> createState() => _EditLayoutScreenState();
}

class _EditLayoutScreenState extends State<EditLayoutScreen> {
  String? _selected;
  int? _dragPointer;
  Size _area = Size.zero;
  bool _panelOpen = true;

  AppController get app => widget.app;

  String? _pick(Offset p) {
    final Map<String, ElementLayout> layout = app.settings.activeLayout;
    String? best;
    double bestArea = double.infinity;
    for (final MapEntry<String, ElementLayout> e in layout.entries) {
      final ElementSpec? spec = kSpecs[e.key];
      if (spec == null) continue;
      final Rect r = e.value.visualRect(_area, spec.aspect).inflate(10);
      if (!r.contains(p)) continue;
      final double a = r.width * r.height;
      if (a < bestArea) {
        best = e.key;
        bestArea = a;
      }
    }
    return best;
  }

  void _down(PointerDownEvent e) {
    if (_dragPointer != null) return;
    final String? id = _pick(e.localPosition);
    if (id == null) return;
    setState(() {
      _selected = id;
      _dragPointer = e.pointer;
    });
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer != _dragPointer || _selected == null) return;
    final ElementLayout? lay = app.settings.activeLayout[_selected];
    if (lay == null || _area.isEmpty) return;
    final double cx = (lay.cx + e.delta.dx / _area.width).clamp(0.02, 0.98).toDouble();
    final double cy = (lay.cy + e.delta.dy / _area.height).clamp(0.02, 0.98).toDouble();
    app.settings.setElementLayout(_selected!, lay.copyWith(cx: cx, cy: cy));
  }

  void _up(PointerEvent e) {
    if (e.pointer != _dragPointer) return;
    _dragPointer = null;
    app.settings.commitLayouts();
  }

  @override
  Widget build(BuildContext context) {
    final settings = app.settings;
    return AnimatedBuilder(
      animation: settings,
      builder: (BuildContext context, Widget? _) {
        final PadTheme theme = themeById(settings.themeId);
        final Map<String, ElementLayout> layout = settings.activeLayout;
        return Scaffold(
          backgroundColor: theme.bgBottom,
          body: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[theme.bgTop, theme.bgBottom],
              ),
            ),
            child: SafeArea(
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints c) {
                  _area = Size(c.maxWidth, c.maxHeight);
                  return Stack(
                    children: <Widget>[
                      Positioned.fill(
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          onPointerDown: _down,
                          onPointerMove: _move,
                          onPointerUp: _up,
                          onPointerCancel: _up,
                          child: CustomPaint(
                            size: _area,
                            painter: ControllerPainter(
                              theme: theme,
                              layout: layout,
                              visible: layout.keys.toSet(),
                              showHitboxes: true,
                              selectedId: _selected,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 4,
                        child: Center(child: _panel(theme)),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _panel(PadTheme theme) {
    final settings = app.settings;
    final String? id = _selected;
    final ElementLayout? lay = id == null ? null : settings.activeLayout[id];
    final ElementSpec? spec = id == null ? null : kSpecs[id];

    if (!_panelOpen) {
      return FloatingActionButton.small(
        onPressed: () => setState(() => _panelOpen = true),
        child: const Icon(Icons.tune),
      );
    }

    return Container(
      width: 340,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: const Color(0xDD101218),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: theme.outline.withAlpha(120)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '${settings.racingMode ? 'Racing' : 'Normal'} layout'
                  '${spec == null ? ' - tap an element, then drag it' : ' - ${spec.label}'}',
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => _panelOpen = false),
                icon: const Icon(Icons.expand_more, color: Colors.white70),
              ),
            ],
          ),
          if (lay != null && id != null) ...<Widget>[
            _sliderRow(
              'Visual size',
              lay.size,
              0.06,
              0.65,
              (double v) =>
                  settings.setElementLayout(id, lay.copyWith(size: v)),
            ),
            _sliderRow(
              'Touch hitbox',
              lay.hitPad,
              0.0,
              0.15,
              (double v) =>
                  settings.setElementLayout(id, lay.copyWith(hitPad: v)),
            ),
          ],
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              TextButton.icon(
                onPressed: () async {
                  setState(() => _selected = null);
                  await settings.resetActiveLayout();
                },
                icon: const Icon(Icons.restore, size: 16),
                label: const Text('Reset layout'),
              ),
              FilledButton(
                onPressed: () async {
                  await settings.commitLayouts();
                  if (mounted) Navigator.of(context).pop();
                },
                child: const Text('Done'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sliderRow(String label, double value, double min, double max,
      ValueChanged<double> onChanged) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 84,
          child: Text(label,
              style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max,
            onChanged: onChanged,
            onChangeEnd: (_) => app.settings.commitLayouts(),
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(value.toStringAsFixed(2),
              style: const TextStyle(color: Colors.white70, fontSize: 11)),
        ),
      ],
    );
  }
}
