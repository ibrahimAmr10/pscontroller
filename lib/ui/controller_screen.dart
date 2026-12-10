import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import 'controller_painter.dart';
import 'edit_layout_screen.dart';
import 'settings_screen.dart';
import 'themes.dart';

/// Main screen: the controller surface plus a small toolbar.
class ControllerScreen extends StatefulWidget {
  const ControllerScreen({super.key, required this.app});

  final AppController app;

  @override
  State<ControllerScreen> createState() => _ControllerScreenState();
}

class _ControllerScreenState extends State<ControllerScreen>
    with WidgetsBindingObserver {
  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      app.resume();
    } else {
      app.pause();
    }
  }

  Future<void> _openSettings() async {
    app.setMenu(true);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => SettingsScreen(app: app)),
    );
    app.setMenu(false);
  }

  Future<void> _openEditor() async {
    app.setMenu(true);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => EditLayoutScreen(app: app)),
    );
    app.setMenu(false);
  }

  @override
  Widget build(BuildContext context) {
    final settings = app.settings;
    return AnimatedBuilder(
      animation: settings,
      builder: (BuildContext context, Widget? _) {
        final PadTheme theme = themeById(settings.themeId);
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
                  final Size size = Size(c.maxWidth, c.maxHeight);
                  app.engine.setArea(size);
                  return Stack(
                    children: <Widget>[
                      Positioned.fill(
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          onPointerDown: app.engine.onDown,
                          onPointerMove: app.engine.onMove,
                          onPointerUp: app.engine.onUp,
                          onPointerCancel: app.engine.onUp,
                          child: CustomPaint(
                            size: size,
                            painter: ControllerPainter(
                              theme: theme,
                              layout: settings.activeLayout,
                              visible: settings.visibleIds,
                              engine: app.engine,
                              repaint: app.engine,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 2,
                        child: Center(child: _toolbar(theme)),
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

  Widget _toolbar(PadTheme theme) {
    final settings = app.settings;
    Widget button(IconData icon, String tip, VoidCallback onTap,
        {bool active = false}) {
      return IconButton(
        tooltip: tip,
        iconSize: 18,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 36, minHeight: 32),
        color: active ? theme.accent : theme.label,
        onPressed: onTap,
        icon: Icon(icon),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0x55000000),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          button(Icons.settings, 'Settings', _openSettings),
          button(Icons.open_with, 'Edit layout', _openEditor),
          button(
            Icons.directions_car,
            'Racing mode',
            () => settings.change(() => settings.racingMode = !settings.racingMode),
            active: settings.racingMode,
          ),
          button(
            Icons.screen_rotation_alt,
            'Re-centre steering',
            app.engine.recenter,
          ),
          if (settings.racingMode && settings.gyroEnabled)
            button(
              Icons.speed,
              'Tilt pedals',
              () => settings.change(
                  () => settings.gyroDrivingMode = 1 - settings.gyroDrivingMode),
              active: settings.gyroDrivingMode == 1,
            ),
          button(
            settings.audioMuted ? Icons.volume_off : Icons.volume_up,
            'Mute PC audio',
            () => settings.change(() => settings.audioMuted = !settings.audioMuted),
            active: !settings.audioMuted,
          ),
        ],
      ),
    );
  }
}
