import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Dart controller for a single native HarmonyOS `AVPlayer` instance hosted
/// inside [OhosAvPlayerPlugin] on ArkTS.
class OhosAvPlayerController {
  OhosAvPlayerController({
    this.onReady,
    this.onVideoSize,
    this.onPosition,
    this.onBuffered,
    this.onBuffering,
    this.onPlaying,
    this.onCompleted,
    this.onError,
    this.onResumeFrameRendered,
  }) : playerId = _nextPlayerId++ {
    _ensureHandler();
    _instances[playerId] = this;
  }

  static const MethodChannel _channel = MethodChannel(
    'com.oearawa.pilipro/avplayer',
  );
  static int _nextPlayerId = 1;
  static final Map<int, OhosAvPlayerController> _instances =
      <int, OhosAvPlayerController>{};
  static bool _handlerRegistered = false;
  static bool _globalBackgroundVideoMuted = false;

  static void resetGlobalBackgroundVideoMuteForTest() {
    _globalBackgroundVideoMuted = false;
  }

  static void _ensureHandler() {
    if (_handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler(_dispatchMethodCall);
  }

  static Future<Object?> _dispatchMethodCall(MethodCall call) async {
    final Object? args = call.arguments;
    if (args is! Map) return null;
    final Object? rawId = args['playerId'];
    final int? playerId = rawId is int ? rawId : (rawId is num ? rawId.toInt() : null);
    if (playerId == null) return null;
    final OhosAvPlayerController? instance = _instances[playerId];
    if (instance == null || instance._released) return null;
    instance._handleNativeEvent(call.method, args);
    return null;
  }

  final int playerId;
  final void Function(Duration duration, int width, int height)? onReady;
  final void Function(int width, int height)? onVideoSize;
  final void Function(Duration position)? onPosition;
  final void Function(Duration buffered)? onBuffered;
  final void Function(bool buffering)? onBuffering;
  final void Function(bool playing)? onPlaying;
  final VoidCallback? onCompleted;
  final void Function(int code, String message)? onError;
  final VoidCallback? onResumeFrameRendered;

  final ValueNotifier<Size> videoSizeNotifier = ValueNotifier<Size>(Size.zero);
  final ValueNotifier<int?> textureIdNotifier = ValueNotifier<int?>(null);

  int? get textureId => textureIdNotifier.value;

  Duration duration = Duration.zero;
  Duration position = Duration.zero;
  Duration buffered = Duration.zero;
  double rate = 1.0;
  double volume = 1.0;
  bool playing = false;
  bool buffering = false;
  bool completed = false;
  int width = 0;
  int height = 0;
  bool _released = false;
  bool _backgroundVideoMuted = false;

  bool get isReleased => _released;
  bool get isBackgroundVideoMuted =>
      _backgroundVideoMuted || _globalBackgroundVideoMuted;

  void _handleNativeEvent(String method, Map<Object?, Object?> args) {
    switch (method) {
      case 'ready':
        final int durationMs = _asInt(args['durationMs']);
        final int w = _asInt(args['width']);
        final int h = _asInt(args['height']);
        if (durationMs > 0) {
          duration = Duration(milliseconds: durationMs);
        }
        _updateVideoSize(w, h);
        onReady?.call(duration, width, height);
      case 'videoSize':
        final int w = _asInt(args['width']);
        final int h = _asInt(args['height']);
        _updateVideoSize(w, h);
        onVideoSize?.call(width, height);
      case 'position':
        final int posMs = _asInt(args['positionMs']);
        position = Duration(milliseconds: posMs < 0 ? 0 : posMs);
        onPosition?.call(position);
      case 'buffered':
        final int bufMs = _asInt(args['bufferedMs']);
        buffered = Duration(milliseconds: bufMs < 0 ? 0 : bufMs);
        onBuffered?.call(buffered);
      case 'buffering':
        buffering = args['buffering'] == true;
        onBuffering?.call(buffering);
      case 'playing':
        playing = args['playing'] == true;
        if (playing) completed = false;
        onPlaying?.call(playing);
      case 'completed':
        playing = false;
        completed = true;
        onCompleted?.call();
      case 'resumeFrameRendered':
      case 'startRenderFrame':
        onResumeFrameRendered?.call();
      case 'error':
        final int code = _asInt(args['code'], fallback: -1);
        final String msg = args['message']?.toString() ?? 'AVPlayer error';
        onError?.call(code, msg);
    }
  }

  void _updateVideoSize(int w, int h) {
    if (w <= 0 || h <= 0) return;
    if (width == w && height == h) return;
    width = w;
    height = h;
    videoSizeNotifier.value = Size(w.toDouble(), h.toDouble());
  }

  static int _asInt(Object? value, {int fallback = 0}) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return fallback;
  }

  Future<bool> open({
    required String url,
    bool autoPlay = true,
    Duration? seekTo,
    double speed = 1.0,
    double volume = 1.0,
    int? width,
    int? height,
    bool expectAudio = false,
  }) async {
    if (_released) return false;
    _backgroundVideoMuted = _globalBackgroundVideoMuted;
    rate = speed;
    this.volume = volume.clamp(0.0, 1.0);
    if (seekTo != null && seekTo > Duration.zero) {
      position = seekTo;
    }
    if (width != null && height != null && width > 0 && height > 0) {
      _updateVideoSize(width, height);
    }
    try {
      final int? texId = await _channel.invokeMethod<int>(
        'open',
        <String, Object>{
          'playerId': playerId,
          'url': url,
          'autoPlay': autoPlay,
          'seekMs': seekTo?.inMilliseconds ?? 0,
          'speed': speed,
          'volume': this.volume,
          'width': width ?? 0,
          'height': height ?? 0,
          'expectAudio': expectAudio,
        },
      );
      if (_released || texId == null || texId < 0) {
        return false;
      }
      textureIdNotifier.value = texId;
      return true;
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('[OhosAvPlayer] open failed: $e');
      }
      return false;
    }
  }

  Future<void> play() async {
    if (_released) return;
    playing = true;
    completed = false;
    try {
      await _channel.invokeMethod<bool>('play', <String, Object>{
        'playerId': playerId,
      });
    } on Object catch (_) {}
  }

  Future<void> pause() async {
    if (_released) return;
    playing = false;
    try {
      await _channel.invokeMethod<bool>('pause', <String, Object>{
        'playerId': playerId,
      });
    } on Object catch (_) {}
  }

  Future<void> seek(Duration target) async {
    if (_released) return;
    final Duration clamped = target < Duration.zero ? Duration.zero : target;
    position = clamped;
    try {
      await _channel.invokeMethod<bool>('seek', <String, Object>{
        'playerId': playerId,
        'positionMs': clamped.inMilliseconds,
      });
    } on Object catch (_) {}
  }

  Future<void> setSpeed(double speed) async {
    if (_released) return;
    rate = speed;
    try {
      await _channel.invokeMethod<bool>('setSpeed', <String, Object>{
        'playerId': playerId,
        'speed': speed,
      });
    } on Object catch (_) {}
  }

  Future<void> setVolume(double volume) async {
    if (_released) return;
    this.volume = volume.clamp(0.0, 1.0);
    try {
      await _channel.invokeMethod<bool>('setVolume', <String, Object>{
        'playerId': playerId,
        'volume': this.volume,
      });
    } on Object catch (_) {}
  }

  Future<void> setVideoMuted(bool muted) async {
    _globalBackgroundVideoMuted = muted;
    _backgroundVideoMuted = muted;
    if (_released) return;
    try {
      await _channel.invokeMethod<bool>('setVideoMuted', <String, Object>{
        'playerId': playerId,
        'muted': muted,
      });
    } on Object catch (_) {}
  }

  Future<void> setTransform({
    bool flipX = false,
    bool flipY = false,
    int rotateAngle = 0,
  }) async {
    if (_released) return;
    try {
      await _channel.invokeMethod<bool>('setTransform', <String, Object>{
        'playerId': playerId,
        'flipX': flipX,
        'flipY': flipY,
        'rotateAngle': rotateAngle,
      });
    } on Object catch (_) {}
  }

  Future<Uint8List?> screenshot() async {
    if (_released) return null;
    try {
      return await _channel.invokeMethod<Uint8List>(
        'screenshot',
        <String, Object>{'playerId': playerId},
      );
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('[OhosAvPlayer] screenshot failed: $e');
      }
      return null;
    }
  }

  Future<void> release({bool waitForNative = false}) async {
    if (_released) return;
    _released = true;
    _instances.remove(playerId);
    textureIdNotifier.value = null;
    textureIdNotifier.dispose();
    videoSizeNotifier.dispose();
    try {
      await _channel.invokeMethod<bool>('release', <String, Object>{
        'playerId': playerId,
        'awaitRelease': waitForNative,
      });
    } on Object catch (_) {}
  }
}

enum OhosResumeVideoAction {
  none,
  unmuteMedia,
  fallbackSyncSeek,
}

/// Pure-Dart state machine mirroring the native ArkTS `AvPlayerSession`
/// background video-mute & resume recovery policy.
class OhosBackgroundVideoMuteState {
  OhosBackgroundVideoMuteState({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  static const Duration fallbackSeekThreshold = Duration(milliseconds: 1500);

  final DateTime Function() _clock;
  bool isBackgroundVideoMuted = false;
  bool videoMuteApplied = false;
  bool wasPlayingBeforeBackground = false;
  DateTime? backgroundMuteAt;

  static bool shouldMuteOnLifecycle(
    AppLifecycleState state, {
    required bool isPipMode,
    required bool continuePlayInBackground,
    required bool isPlaying,
  }) {
    if (isPipMode || !continuePlayInBackground || !isPlaying) {
      return false;
    }
    return state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
  }

  static bool shouldUnmuteOnLifecycle(
    AppLifecycleState state, {
    required bool isPipMode,
  }) {
    if (isPipMode) return true;
    return state == AppLifecycleState.resumed;
  }

  bool enterBackground({required bool isPlaying}) {
    if (isBackgroundVideoMuted || !isPlaying) return false;
    isBackgroundVideoMuted = true;
    backgroundMuteAt = _clock();
    wasPlayingBeforeBackground = isPlaying;
    return true;
  }

  void recordNativeMuteResult({required bool applied}) {
    videoMuteApplied = applied;
  }

  bool inheritForNewSession({required bool autoPlay}) {
    if (!isBackgroundVideoMuted) return false;
    backgroundMuteAt ??= _clock();
    if (autoPlay) {
      wasPlayingBeforeBackground = true;
    }
    videoMuteApplied = false;
    return true;
  }

  OhosResumeVideoAction resumeForeground({required bool isCurrentlyPlaying}) {
    if (!isBackgroundVideoMuted) {
      return OhosResumeVideoAction.none;
    }
    isBackgroundVideoMuted = false;
    final DateTime? startedAt = backgroundMuteAt;
    backgroundMuteAt = null;
    final bool wasMuted = videoMuteApplied;
    videoMuteApplied = false;
    final bool wasPlaying = wasPlayingBeforeBackground;
    wasPlayingBeforeBackground = false;

    if (wasMuted) {
      return OhosResumeVideoAction.unmuteMedia;
    }
    if (startedAt != null &&
        wasPlaying &&
        isCurrentlyPlaying &&
        _clock().difference(startedAt) > fallbackSeekThreshold) {
      return OhosResumeVideoAction.fallbackSyncSeek;
    }
    return OhosResumeVideoAction.none;
  }
}

/// Debounces background video mute so transient background/foreground switches
/// within [defaultDelay] never mute video or trigger foreground resume loading.
class OhosBackgroundVideoMuteDebouncer {
  static const Duration defaultDelay = Duration(milliseconds: 1200);

  Timer? _timer;
  bool _mutedApplied = false;

  bool get isPending => _timer?.isActive ?? false;
  bool get isMutedApplied => _mutedApplied;

  void scheduleMute({
    Duration delay = defaultDelay,
    required bool Function() canMuteNow,
    required FutureOr<void> Function() onApplyMute,
  }) {
    if (_mutedApplied || isPending || !canMuteNow()) return;
    _timer = Timer(delay, () {
      _timer = null;
      if (!canMuteNow()) return;
      _mutedApplied = true;
      onApplyMute();
    });
  }

  void cancelPending() {
    _timer?.cancel();
    _timer = null;
  }

  /// Cancels any pending delay timer. Returns `true` only when mute was
  /// previously applied and therefore requires foreground restore.
  bool cancelOrConsumeMuteForForeground() {
    cancelPending();
    if (!_mutedApplied) {
      return false;
    }
    _mutedApplied = false;
    return true;
  }

  void syncApplied(bool value) {
    if (!value) {
      cancelPending();
    }
    _mutedApplied = value;
  }

  void dispose() {
    cancelPending();
    _mutedApplied = false;
  }
}
