import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_log.dart';

/// TV 模式偏好：auto（按设备自动识别）、on（强制极简 TV 壳）、off（强制原版手机壳）。
enum TvModeOverride { auto, on, off }

/// Android TV 设备识别与全局 TV 极简壳开关。
class TvModeService {
  TvModeService._();
  static final TvModeService instance = TvModeService._();

  static const _channel = MethodChannel('fqapp/tv_platform');
  static const _prefKey = 'appearance_tv_mode_override';
  static const _compileTimeTv = bool.fromEnvironment(
    'FQAPP_TV_MODE',
    defaultValue: false,
  );

  /// 当前是否处于 TV 极简模式。
  final ValueNotifier<bool> isTvMode = ValueNotifier<bool>(_compileTimeTv);

  /// 当前设备硬件是否被识别为 Android TV。
  bool _deviceIsTv = _compileTimeTv;
  bool get deviceIsTv => _deviceIsTv;

  TvModeOverride _override = TvModeOverride.auto;
  TvModeOverride get override => _override;

  bool _initialized = false;

  Future<void> initialize([SharedPreferences? prefs]) async {
    if (_initialized && prefs == null) return;
    _initialized = true;

    if (!_compileTimeTv && !kIsWeb && Platform.isAndroid) {
      try {
        final detected = await _channel.invokeMethod<bool>('isTv');
        _deviceIsTv = detected == true;
      } catch (error, stack) {
        AppLog.w(
          'tv',
          '检测 Android TV 设备失败，按非电视设备处理',
          error: error,
          stack: stack,
        );
        _deviceIsTv = false;
      }
    }

    try {
      final sp = prefs ?? await SharedPreferences.getInstance();
      final saved = sp.getString(_prefKey);
      _override = switch (saved) {
        'on' => TvModeOverride.on,
        'off' => TvModeOverride.off,
        _ => TvModeOverride.auto,
      };
    } catch (_) {}

    _recompute();
  }

  Future<void> setOverride(TvModeOverride mode) async {
    _override = mode;
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = switch (mode) {
        TvModeOverride.on => 'on',
        TvModeOverride.off => 'off',
        TvModeOverride.auto => 'auto',
      };
      await sp.setString(_prefKey, raw);
    } catch (_) {}
    _recompute();
  }

  void _recompute() {
    final next = switch (_override) {
      TvModeOverride.on => true,
      TvModeOverride.off => false,
      TvModeOverride.auto => _compileTimeTv || _deviceIsTv,
    };
    if (isTvMode.value != next) {
      isTvMode.value = next;
    }
    if (!kIsWeb && Platform.isAndroid) {
      unawaited(
        _channel
            .invokeMethod<bool>('setLandscape', next)
            .catchError((Object _) => false),
      );
    }
  }
}
