import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/services/crash_reporting.dart';
import 'core/services/notification_service.dart';
import 'core/services/providers.dart';
import 'core/theme/app_theme.dart';
import 'features/auth/auth_screen.dart';
import 'features/auth/onboarding_screen.dart';
import 'features/home/app_shell.dart';
import 'shared_widgets/app_widgets.dart';
import 'update_ui.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // أي خطأ بناء في release يظهر رسالة عربية وزر رجوع، مش شاشة بيضاء.
  ErrorWidget.builder = (details) => Material(
        color: const Color(0xFFF7F8FA),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.error_outline, size: 52),
                const SizedBox(height: 14),
                const Text('حصل خطأ في الشاشة دي',
                    textAlign: TextAlign.center,
                    style:
                        TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                const Text('ارجع وحاول تاني. شغلك المحفوظ على الجهاز ما ضاعش.',
                    textAlign: TextAlign.center),
                const SizedBox(height: 18),
                Builder(
                  builder: (context) => FilledButton.icon(
                    onPressed: () => Navigator.maybePop(context),
                    icon: const Icon(Icons.arrow_back),
                    label: const Text('رجوع'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
  // Firebase Ohda (ohda-6957d) مهيأ بـgoogle-services.json؛
  // FCM وCrashlytics يشتغلوا، وأي فشل تهيئة لا يعطّل فتح التطبيق.
  final firebaseReady = await Crash.tryInitFirebase();
  await NotificationService.instance.init(firebaseReady: firebaseReady);
  runApp(const OhdaApp());
}

class OhdaApp extends StatefulWidget {
  final AppController? controller;
  const OhdaApp({super.key, this.controller});

  @override
  State<OhdaApp> createState() => _OhdaAppState();
}

class _OhdaAppState extends State<OhdaApp> {
  late final AppController controller = widget.controller ?? AppController();

  @override
  void initState() {
    super.initState();
    unawaited(controller.init());
  }

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      overrides: [
        appControllerProvider.overrideWith((ref) => controller),
      ],
      child: AnimatedBuilder(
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
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: controller.themeMode,
            builder: (context, child) {
              final media = MediaQuery.of(context);
              // حد أقصى لعرض المحتوى وتكبير خط معقول على التابلت/الصغير.
              return MediaQuery(
                data: media.copyWith(
                  textScaler: media.textScaler.clamp(
                    minScaleFactor: 0.9,
                    maxScaleFactor: 1.3,
                  ),
                ),
                child: Stack(
                  children: [
                    child ?? const SizedBox.shrink(),
                    OptimisticStatusBar(
                      pending: controller.pendingConfirmations,
                      rejection: controller.optimisticRejection,
                      onDismissRejection:
                          controller.dismissOptimisticRejection,
                    ),
                  ],
                ),
              );
            },
            home: UpdateGate(
              c: controller,
              child: controller.loading
                  ? const Scaffold(
                      body: Center(child: CircularProgressIndicator()))
                  : !controller.signedIn && !controller.demoMode
                      ? const AuthScreen2()
                      : (controller.business == null || controller.me == null) &&
                          !controller.isSuperAdmin
                          ? const OnboardingScreen2()
                          : const AppShell(),
            ),
          );
        },
      ),
    );
  }
}
