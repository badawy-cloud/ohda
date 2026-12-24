import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'screens.dart';
import 'store.dart';
import 'update_ui.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const OhdaApp());
}

class OhdaApp extends StatefulWidget {
  const OhdaApp({super.key});
  @override
  State<OhdaApp> createState() => _OhdaAppState();
}

class _OhdaAppState extends State<OhdaApp> {
  final controller = AppController();

  @override
  void initState() {
    super.initState();
    controller.init();
  }

  ThemeData _theme(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF0E6B5C),
      brightness: brightness,
    ).copyWith(secondary: const Color(0xFFE07B39));
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: brightness == Brightness.light
          ? const Color(0xFFF7F4EE)
          : const Color(0xFF141816),
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 54),
          textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      navigationBarTheme: const NavigationBarThemeData(height: 72),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        return MaterialApp(
          title: 'عهدة',
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: _theme(Brightness.light),
          darkTheme: _theme(Brightness.dark),
          themeMode: controller.themeMode,
          home: UpdateGate(
            c: controller,
            child: controller.loading
                ? const Scaffold(
                    body: Center(child: CircularProgressIndicator()))
                : !controller.signedIn
                    ? AuthScreen(c: controller)
                    : controller.business == null
                        ? OnboardingScreen(c: controller)
                        : Shell(c: controller),
          ),
        );
      },
    );
  }
}
