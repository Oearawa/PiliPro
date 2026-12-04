import 'dart:async' show Timer;

import 'package:flutter/widgets.dart';

/// 页面被顶层不透明路由覆盖超过滞留阈值时，才把 [child]（封面图等大图）
/// 从树上摘掉并释放 ImageCache；短时间连续进出视频页期间保留首页热缓存，
/// 避免反复触发整页图片重解码与光栅卡顿。
class RouteCoverGate extends StatefulWidget {
  const RouteCoverGate({
    super.key,
    required this.child,
    required this.placeholder,
  });

  final Widget child;
  final Widget placeholder;

  @override
  State<RouteCoverGate> createState() => _RouteCoverGateState();
}

class _RouteCoverGateState extends State<RouteCoverGate> {
  static const Duration _purgeDelay = Duration(seconds: 6);
  static Timer? _sharedClearTimer;
  static int _clearGeneration = 0;

  bool _covered = false;
  bool _purged = false;
  Timer? _coverTimer;

  static void _scheduleSharedCacheClear(int generation) {
    _sharedClearTimer?.cancel();
    _sharedClearTimer = Timer(const Duration(milliseconds: 80), () {
      _sharedClearTimer = null;
      if (generation != _clearGeneration) return;
      final imageCache = PaintingBinding.instance.imageCache;
      debugPrint(
        'RouteCoverGate: 页面长时间被覆盖，清图片缓存 '
        '${imageCache.currentSizeBytes >> 10} KB, '
        'live=${imageCache.liveImageCount}',
      );
      imageCache.clear();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // TickerMode.of 建立依赖后，覆盖状态变化会再次触发本方法
    final covered = !TickerMode.valuesOf(context).enabled;
    if (covered) {
      _coverTimer ??= Timer(_purgeDelay, () {
        _coverTimer = null;
        if (!mounted || _covered) return;
        setState(() => _covered = true);
        if (!_purged) {
          _purged = true;
          final int gen = _clearGeneration;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !_covered || gen != _clearGeneration) return;
            _scheduleSharedCacheClear(gen);
          });
        }
      });
    } else {
      final bool wasCoveredOrPending = _covered || _coverTimer != null;
      _coverTimer?.cancel();
      _coverTimer = null;
      _purged = false;
      if (_covered) {
        _covered = false;
      }
      // 仅当曾经被覆盖或挂起倒计时的页面恢复前台时，才取消全局共享清理，
      // 避免前台路由中新挂载的封面图反复冲掉后台首页的缓存回收。
      if (wasCoveredOrPending) {
        _clearGeneration++;
        _sharedClearTimer?.cancel();
        _sharedClearTimer = null;
      }
    }
  }

  @override
  void dispose() {
    _coverTimer?.cancel();
    _coverTimer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _covered ? widget.placeholder : widget.child;
  }
}
