import 'package:flutter/material.dart';
import '../state/app_state.dart';

class SettingsScreen extends StatelessWidget {
  final AppState appState;

  const SettingsScreen({super.key, required this.appState});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Padding(
            padding: EdgeInsets.only(left: 4, bottom: 12),
            child: Text('设置', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          ),
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE4E4E7)),
            ),
            child: Column(
              children: [
                ListTile(
                  title: const Text('当前默认项目', style: TextStyle(fontSize: 14)),
                  trailing: Text(appState.activeProject, style: const TextStyle(fontSize: 13, color: Color(0xFF71717A))),
                ),
                const Divider(height: 1),
                ListTile(
                  title: const Text('局域网默认端口', style: TextStyle(fontSize: 14)),
                  trailing: const Text('8765 (UDP 8766 / 8767)', style: TextStyle(fontSize: 12, color: Color(0xFF71717A))),
                ),
                const Divider(height: 1),
                const ListTile(
                  title: Text('版本', style: TextStyle(fontSize: 14)),
                  trailing: Text('v0.1.2', style: TextStyle(fontSize: 13, color: Color(0xFF71717A))),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
