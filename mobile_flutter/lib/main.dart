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
            ),
            appBarTheme: const AppBarTheme(
              backgroundColor: Color(0xFFF7F8FA),
              foregroundColor: Color(0xFF18181B),
              elevation: 0,
              scrolledUnderElevation: 0,
            ),
          ),
          home: Scaffold(
            body: _tabIndex == 0
                ? HomeScreen(appState: appState)
                : SettingsScreen(appState: appState),
            bottomNavigationBar: NavigationBar(
              selectedIndex: _tabIndex,
              backgroundColor: Colors.white,
              indicatorColor: const Color(0xFFF4F4F5),
              height: 62,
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
