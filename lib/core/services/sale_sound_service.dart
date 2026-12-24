/// صوت بيع مميز عند نجاح حفظ فاتورة العميل محليًا.
/// - يحترم كتم داخل التطبيق (SharedPreferences).
/// - يحترم وضع الصامت: أندرويد على قناة إشعارات (usage notification)
///   وiOS جلسة ambient (تخضع لمفتاح الصامت).
library;

import 'dart:io' show Platform;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SaleSoundService {
  SaleSoundService._();
  static final instance = SaleSoundService._();

  static const muteKey = 'ohda_sale_sound_muted';
  AudioPlayer? _player; // كسول: إنشاء المشغل يحتاج منصة حقيقية
  bool _muted = false;
  bool _loaded = false;

  /// للاختبارات: عدّ مرات طلب التشغيل دون صوت فعلي.
  @visibleForTesting
  int playRequests = 0;
  @visibleForTesting
  bool testMode = false;

  bool get muted => _muted;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _muted = prefs.getBool(muteKey) ?? false;
    } catch (_) {}
  }

  Future<void> setMuted(bool value) async {
    _muted = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(muteKey, value);
    } catch (_) {}
  }

  /// تشغيل صوت البيع لو مش مكتوم. فشل الصوت ما يعطّلش البيع أبدًا.
  Future<void> playSale() async {
    await load();
    if (_muted) return;
    playRequests++;
    if (testMode) return;
    // بيئة اختبار/منصة بلا مشغل: الصوت ما يعطّلش البيع
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      final player = _player ??= AudioPlayer();
      await player.setAudioContext(AudioContext(
        android: const AudioContextAndroid(
          isSpeakerphoneOn: false,
          stayAwake: false,
          contentType: AndroidContentType.sonification,
          usageType: AndroidUsageType.notification,
          audioFocus: AndroidAudioFocus.gainTransientMayDuck,
        ),
        iOS: AudioContextIOS(
          category: AVAudioSessionCategory.ambient,
          options: const {AVAudioSessionOptions.mixWithOthers},
        ),
      ));
      await player.stop();
      await player.play(AssetSource('sounds/sale_success.wav'), volume: 0.9);
    } catch (_) {
      // الصوت تحسين، مش شرط نجاح فاتورة
    }
  }
}
