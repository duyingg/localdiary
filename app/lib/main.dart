import 'package:flutter/material.dart';

import 'ui/app_theme.dart';
import 'ui/independent_home.dart';
import 'ui/privacy_shield.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DiaryApp());
}

class DiaryApp extends StatelessWidget {
  const DiaryApp({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ThemeMode>(
    valueListenable: diaryThemeMode,
    builder: (context, mode, _) => MaterialApp(
      title: '僧帽档案',
      debugShowCheckedModeBanner: false,
      theme: diaryTheme(Brightness.light),
      darkTheme: diaryTheme(Brightness.dark),
      themeMode: mode,
      builder: (context, child) => PrivacyShield(child: child!),
      home: const IndependentHome(),
    ),
  );
}
