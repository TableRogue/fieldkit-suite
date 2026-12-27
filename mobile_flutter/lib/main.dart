import 'package:flutter/material.dart';
import 'state/app_state.dart';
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
          title: '工勘 · 实施工具箱',
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            useMaterial3: true,
            scaffoldBackgroundColor: const Color(0xFFF7F8FA),
            colorScheme: const ColorScheme.light(
              primary: Color(0xFF18181B),
              onPrimary: Colors.white,
              surface: Colors.white,
              onSurface: Color(0xFF18181B),
              outline: Color(0xFFD4D4D8),
            ),
            appBarTheme: const AppBarTheme(
              backgroundColor: Color(0xFFF7F8FA),
              foregroundColor: Color(0xFF18181B),
              elevation: 0,
              scrolledUnderElevation: 0,
            ),
          ),
          home: !appState.isLoaded
              ? const Scaffold(
                  body: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(strokeWidth: 2.5),
                        SizedBox(height: 12),
                        Text('正在加载现场数据...', style: TextStyle(fontSize: 13, color: Color(0xFF52525B))),
                      ],
                    ),
                  ),
                )
              : Scaffold(
                  body: Column(
                    children: [
                      if (appState.lastPersistenceError != null)
                        Material(
                          color: const Color(0xFFFEF2F2),
                          child: SafeArea(
                            bottom: false,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                              child: Row(
                                children: [
                                  const Icon(Icons.warning_amber_rounded, size: 16, color: Color(0xFFB91C1C)),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      appState.lastPersistenceError!,
                                      style: const TextStyle(fontSize: 12, color: Color(0xFF991B1B)),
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
                  bottomNavigationBar: NavigationBar(
                    selectedIndex: _tabIndex,
                    backgroundColor: Colors.white,
                    indicatorColor: const Color(0xFFF4F4F5),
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
