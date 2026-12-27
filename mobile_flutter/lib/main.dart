import 'package:flutter/material.dart';
import 'state/app_state.dart';
import 'theme/sketch_theme.dart';
import 'widgets/sketch_widgets.dart';
import 'screens/home_screen.dart';
import 'screens/dashboard_screen.dart';
import 'screens/copilot_screen.dart';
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

class _FieldKitAppState extends State<FieldKitApp> {
  final AppState appState = AppState();
  int _tabIndex = 0;

  @override
  void initState() {
    super.initState();
    appState.load();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: appState,
      builder: (context, _) {
        return MaterialApp(
          title: '小华实施',
          debugShowCheckedModeBanner: false,
          theme: buildSketchThemeData(),
          home: !appState.isLoaded
              ? const Scaffold(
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
                )
              : Scaffold(
                  body: SketchPaperBackground(
                    style: appState.paperStyle,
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
                          child: switch (_tabIndex) {
                            0 => HomeScreen(appState: appState),
                            1 => DashboardScreen(appState: appState),
                            2 => CopilotScreen(appState: appState),
                            _ => SettingsScreen(appState: appState),
                          },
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
                          icon: Icon(Icons.insights_outlined),
                          selectedIcon: Icon(Icons.insights_rounded),
                          label: '作战台',
                        ),
                        NavigationDestination(
                          icon: Icon(Icons.auto_awesome_outlined),
                          selectedIcon: Icon(Icons.auto_awesome_rounded),
                          label: '小华助理',
                        ),
                        NavigationDestination(
                          icon: Icon(Icons.tune_outlined),
                          selectedIcon: Icon(Icons.tune_rounded),
                          label: '设置',
                        ),
                      ],
                    ),
                  ),
                ),
        );
      },
    );
  }
}
