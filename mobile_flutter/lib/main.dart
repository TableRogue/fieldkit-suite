import 'package:flutter/material.dart';
import 'state/app_state.dart';
import 'theme/sketch_theme.dart';
import 'widgets/sketch_widgets.dart';
import 'screens/home_screen.dart';
import 'screens/settings_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const FieldKitApp());
}

class FieldKitApp extends StatefulWidget {
  const FieldKitApp({super.key});

  @override
  State<FieldKitApp> createState() => _FieldKitAppState();
}

class _FieldKitAppState extends State<FieldKitApp> with WidgetsBindingObserver {
  final AppState appState = AppState();
  late final ThemeData _theme = buildSketchThemeData();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    appState.load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    appState.flushPendingSave();
    appState.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      appState.flushPendingSave();
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '小华实施',
      debugShowCheckedModeBanner: false,
      theme: _theme,
      home: _FieldKitShell(appState: appState),
    );
  }
}

class _FieldKitShell extends StatefulWidget {
  final AppState appState;

  const _FieldKitShell({required this.appState});

  @override
  State<_FieldKitShell> createState() => _FieldKitShellState();
}

class _FieldKitShellState extends State<_FieldKitShell> {
  int _tabIndex = 0;

  @override
  Widget build(BuildContext context) {
    final appState = widget.appState;
    return AnimatedBuilder(
      animation: appState,
      builder: (context, _) {
        if (!appState.isLoaded) {
          return const Scaffold(
            body: SketchPaperBackground(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CompanyLogoBadge(size: 56),
                    SizedBox(height: 18),
                    NestedSquareLoader(size: 36, strokeWidth: 2.6),
                    SizedBox(height: 14),
                    Text(
                      '小华实施 · 正在加载现场数据...',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: SketchColors.ink),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return Scaffold(
          body: SketchPaperBackground(
            child: Column(
              children: [
                if (appState.lastPersistenceError != null)
                  Material(
                    color: SketchColors.dangerSoft,
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        child: Row(
                          children: [
                            const Icon(Icons.warning_amber_rounded, size: 16, color: SketchColors.danger),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                appState.lastPersistenceError!,
                                style: const TextStyle(fontSize: 12, color: SketchColors.danger),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: _tabIndex == 0
                      ? HomeScreen(appState: appState)
                      : SettingsScreen(appState: appState),
                ),
              ],
            ),
          ),
          bottomNavigationBar: Container(
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: SketchColors.stroke, width: 1.4)),
            ),
            child: NavigationBar(
              selectedIndex: _tabIndex,
              height: 64,
              onDestinationSelected: (i) => setState(() => _tabIndex = i),
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.grid_view_outlined),
                  selectedIcon: Icon(Icons.grid_view_rounded),
                  label: '工具箱',
                ),
                NavigationDestination(
                  icon: Icon(Icons.tune_outlined),
                  selectedIcon: Icon(Icons.tune_rounded),
                  label: '设置',
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
