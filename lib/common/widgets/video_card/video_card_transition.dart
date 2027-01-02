import 'dart:async' show Completer, scheduleMicrotask;
import 'dart:math' as math;
import 'dart:ui' as ui show Image;
import 'dart:ui' show clampDouble;

import 'package:PiliPlus/common/style.dart';
import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/plugin/pl_player/models/fullscreen_mode.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:cached_network_image_ce/cached_network_image.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/physics.dart' show SpringDescription, SpringSimulation;
import 'package:flutter/rendering.dart' show PipelineOwner, RenderProxyBox;
import 'package:get/get.dart' hide navigator;
import 'package:material_ui/material_ui.dart';

const double _cardRadius = 12;

const double _darkScrimOpacity = 0.35;
const double _lightPushScrimOpacity = 0.06;

const double _horizontalAspect = 1.35;

bool _isHorizontalFlight(Size card, Size viewport) =>
    card.width >= card.height * _horizontalAspect ||
    viewport.width > viewport.height;

const double _veilFadeEnd = 0.37;

const Curve _veilFadeCurve = Interval(
  0,
  _veilFadeEnd,
  curve: Curves.easeInOut,
);

/// HarmonyOS-aligned critically/high-damped spring curve with zero overshoot,
/// modeling ArkUI `interpolatingSpring(0, 1, stiffness, damping)`.
class HarmonySpringCurve extends Curve {
  HarmonySpringCurve({
    required double stiffness,
    required double damping,
    required this.settleSeconds,
  }) : _sim = SpringSimulation(
         SpringDescription(mass: 1.0, stiffness: stiffness, damping: damping),
         0.0,
         1.0,
         0.0,
       ),
       _endValue = SpringSimulation(
         SpringDescription(mass: 1.0, stiffness: stiffness, damping: damping),
         0.0,
         1.0,
         0.0,
       ).x(settleSeconds);

  final SpringSimulation _sim;
  final double settleSeconds;
  final double _endValue;

  @override
  double transformInternal(double t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    final double denom = _endValue > 0 ? _endValue : 1.0;
    return (_sim.x(t * settleSeconds) / denom).clamp(0.0, 1.0);
  }
}

final Curve harmonyOpenSpringCurve = HarmonySpringCurve(
  stiffness: 320,
  damping: 35,
  settleSeconds: 0.38,
);

final Curve harmonyCloseSpringCurve = HarmonySpringCurve(
  stiffness: 340,
  damping: 36,
  settleSeconds: 0.32,
);

const Duration videoPageTransitionDuration = Duration(milliseconds: 380);

const Duration videoPageReverseTransitionDuration = Duration(milliseconds: 320);

const double _paintEpsilon = 0.02;

const bool _freezePageWhileFlying = true;

/// 新页面压上来时下层页面（首页）下沉的缩放幅度（仅窄屏启用）
const double _belowPageSinkScale = 0.06;

/// 宽屏/大屏断点（平板与折叠屏展开态）：禁用底层整页 Transform.scale 以消除 2K/3K 全屏重采样开销
const double _wideScreenBreakpoint = 600.0;

typedef _PendingVideoTransition = ({Object tag, WeakReference<RenderBox> box});

_PendingVideoTransition? _pendingVideoTransition;

/// 卡片封面缩略图的 provider（按 tag 暂存）：播放页首帧及退场占位复用同一条
/// ImageCache 记录，飞行期间不必重新下载或解码。
final _cardCoverHandoffs = <Object, ImageProvider>{};
final _cardSurfaceColors = <Object, Color>{};
final _sourceCardBoxes = <Object, WeakReference<RenderBox>>{};
final _videoPlayerBoxes = <Object, WeakReference<RenderBox>>{};

final _enteringVideoPages = <Object, Completer<bool>>{};
final _activeVideoRoutes = <Object, VideoPageTransitionRoute<dynamic>>{};

/// 卡片已被移出树（滚走/列表重建）时丢弃待用的矩形
void clearPendingVideoCardTransition(Object tag) {
  if (_pendingVideoTransition?.tag == tag) {
    _pendingVideoTransition = null;
  }
}

Future<bool> waitForVideoPageEntry(Object? tag) async {
  final entry = _enteringVideoPages[tag];
  if (entry == null) return true;
  return entry.future.timeout(
    const Duration(milliseconds: 1800),
    onTimeout: () => true,
  );
}

Color transitionBackgroundOf(BuildContext context) {
  Color? result;
  context.visitAncestorElements((element) {
    final widget = element.widget;
    final Color? color = switch (widget) {
      Material(:final type, :final color)
          when type != MaterialType.transparency =>
        color ?? Theme.of(element).canvasColor,
      ColoredBox(:final color) => color,
      DecoratedBox(decoration: BoxDecoration(:final color)) => color,
      _ => null,
    };
    if (color != null && color.a == 1) {
      result = color;
      return false;
    }
    return true;
  });
  return result ?? Theme.of(context).scaffoldBackgroundColor;
}

bool hasPendingVideoCardTransition(Object tag) =>
    _pendingVideoTransition?.tag == tag;

/// 本次批量退出（「关闭全部」/「返回主页」这类一次弹多层的动作）跳过一镜到底。
bool _skipHeroOnBulkExit = false;

void skipVideoPageTransitionOnBulkExit() {
  _skipHeroOnBulkExit = true;
  scheduleMicrotask(() => _skipHeroOnBulkExit = false);
}

bool isVideoPageTransitionActive(Object tag) =>
    _enteringVideoPages.containsKey(tag);

/// 卡片子树里封面正在使用的 provider（占位图是 AssetImage，会被过滤掉）
ImageProvider? _cardCoverProviderOf(BuildContext context) {
  ImageProvider? result;
  void visit(Element element) {
    if (result != null) return;
    if (element.widget case Image(:final image)) {
      if ((image is ResizeImage ? image.imageProvider : image)
          is CachedNetworkImageProvider) {
        result = image;
        return;
      }
    }
    element.visitChildElements(visit);
  }

  visit(context as Element);
  return result;
}

/// 由卡片在 `onTap` 里调用，记录本次点击的卡片矩形
void prepareVideoCardTransition(Object tag, BuildContext context) {
  final box = context.findRenderObject();
  if (box is RenderBox && box.hasSize) {
    _pendingVideoTransition = (tag: tag, box: WeakReference(box));
    _cardSurfaceColors[tag] = transitionBackgroundOf(context);
    if (_cardSurfaceColors.length > 8) {
      _cardSurfaceColors.remove(_cardSurfaceColors.keys.first);
    }
    if (_cardCoverProviderOf(context) case final cover?) {
      _cardCoverHandoffs[tag] = cover;
      if (_cardCoverHandoffs.length > 8) {
        _cardCoverHandoffs.remove(_cardCoverHandoffs.keys.first);
      }
    }
  }
}

/// 挂载在详情页 `videoPlayer` 区域外侧，用于 Pop 启动瞬间零开销精准测量视频区域屏幕 Rect，
/// 自动适配竖屏、平板双栏、竖屏视频扩展、近方形折叠屏及状态栏安全区。
class VideoPlayerTransitionAnchor extends SingleChildRenderObjectWidget {
  const VideoPlayerTransitionAnchor({
    super.key,
    required this.tag,
    required super.child,
  });

  final Object tag;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderVideoPlayerAnchor(tag);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    (renderObject as _RenderVideoPlayerAnchor).tag = tag;
  }
}

class _RenderVideoPlayerAnchor extends RenderProxyBox {
  _RenderVideoPlayerAnchor(this._tag);

  Object _tag;
  Object get tag => _tag;
  set tag(Object value) {
    if (_tag == value) return;
    if (attached && identical(_videoPlayerBoxes[_tag]?.target, this)) {
      _videoPlayerBoxes.remove(_tag);
    }
    _tag = value;
    if (attached) {
      _videoPlayerBoxes[_tag] = WeakReference(this);
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _videoPlayerBoxes[_tag] = WeakReference(this);
  }

  @override
  void detach() {
    if (identical(_videoPlayerBoxes[_tag]?.target, this)) {
      _videoPlayerBoxes.remove(_tag);
    }
    super.detach();
  }
}

/// 用自定义转场推入 `/videoV`；页面构造器取路由表，避免 utils 反向依赖 pages
Future<void>? pushVideoPageTransition({
  required Map arguments,
  bool off = false,
}) {
  final navigator = Get.key.currentState;
  final builder = Get.routeTree.matchRoute('/videoV').route?.page;
  if (navigator == null || builder == null) return null;
  final route = VideoPageTransitionRoute<void>(
    settings: RouteSettings(name: '/videoV', arguments: arguments),
    builder: (_) => builder(),
  );
  return off
      ? navigator.pushReplacement<void, void>(route)
      : navigator.push<void>(route);
}

/// 播放页封面的首帧与退场占位：命中本 tag 的卡片缩略图时先画它，
/// 大图就绪后由 NetworkImgLayer 的占位机制替换。
class VideoCardCoverPlaceholder extends StatelessWidget {
  const VideoCardCoverPlaceholder({
    super.key,
    required this.tag,
    required this.child,
  });

  final Object? tag;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final provider = _cardCoverHandoffs[tag];
    if (provider == null) return child;
    return SizedBox.expand(
      child: Image(
        image: provider,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        filterQuality: FilterQuality.low,
        colorBlendMode: NetworkImgLayer.reduce ? BlendMode.modulate : null,
        color: NetworkImgLayer.reduce ? NetworkImgLayer.reduceLuxColor : null,
        frameBuilder: (context, image, frame, _) =>
            frame == null ? child : image,
        errorBuilder: (_, _, _) => child,
      ),
    );
  }
}

enum EntryCoverFadePhase {
  inactive,
  holding,
  fading,
  dismissed,
}

/// 首次一镜到底进入详情页时承接源卡片封面的平滑渐隐层：
/// - [phase] 为 [EntryCoverFadePhase.holding] 时全不透明对齐显示；
/// - 路由落地完成瞬间切换为 [EntryCoverFadePhase.fading]，以 200ms easeOut 渐隐；
/// - 渐隐结束触发 [onFadeCompleted] 卸载节点，期间全程 [IgnorePointer] 不拦截手势。
class EntryCoverFadeOverlay extends StatelessWidget {
  const EntryCoverFadeOverlay({
    super.key,
    required this.tag,
    required this.phase,
    required this.onFadeCompleted,
    this.child,
  });

  final Object? tag;
  final EntryCoverFadePhase phase;
  final VoidCallback onFadeCompleted;
  final Widget? child;

  static const Duration fadeDuration = Duration(milliseconds: 200);

  @override
  Widget build(BuildContext context) {
    if (phase == EntryCoverFadePhase.inactive ||
        phase == EntryCoverFadePhase.dismissed) {
      return const SizedBox.shrink();
    }
    return Positioned.fill(
      bottom: -1,
      child: IgnorePointer(
        child: AnimatedOpacity(
          key: const ValueKey<String>('entry_cover_fade_opacity'),
          opacity: phase == EntryCoverFadePhase.fading ? 0.0 : 1.0,
          duration: fadeDuration,
          curve: Curves.easeOut,
          onEnd: () {
            if (phase == EntryCoverFadePhase.fading) {
              onFadeCompleted();
            }
          },
          child:
              child ??
              VideoCardCoverPlaceholder(
                tag: tag,
                child: const ColoredBox(color: Colors.black),
              ),
        ),
      ),
    );
  }
}

class VideoPageTransitionRoute<T> extends GetPageRoute<T> {
  VideoPageTransitionRoute({required WidgetBuilder builder, super.settings})
    : super(page: () => Builder(builder: builder));

  bool _gestureCommitted = false;
  bool _popped = false;
  AnimationStatusListener? _gestureCompletion;
  final _entryReady = Completer<bool>();
  final ValueNotifier<bool> returningNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> entryCompletedNotifier = ValueNotifier<bool>(false);

  Object? get _entryTag => (settings.arguments as Map?)?['heroTag'];

  static ValueListenable<bool>? returningListenableOf(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route is VideoPageTransitionRoute) {
      return route.returningNotifier;
    }
    return null;
  }

  static ValueListenable<bool>? entryCompletedListenableOf(
    BuildContext context,
  ) {
    final route = ModalRoute.of(context);
    if (route is VideoPageTransitionRoute) {
      return route.entryCompletedNotifier;
    }
    return null;
  }

  @override
  void install() {
    super.install();
    if (_entryTag case final tag?) {
      final previous = _enteringVideoPages[tag];
      if (previous != null && !previous.isCompleted) {
        previous.complete(true);
      }
      _enteringVideoPages[tag] = _entryReady;
      _activeVideoRoutes[tag] = this;
    }
    final animController = controller;
    animController?.addStatusListener(_entryStatus);
    if (animController == null ||
        animController.status == AnimationStatus.completed) {
      _finishEntry(true);
      entryCompletedNotifier.value = true;
    }
  }

  void _entryStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _finishEntry(true);
      entryCompletedNotifier.value = true;
      abortedReturnStartValue = null;
      if (!_popped) {
        returningNotifier.value = false;
      }
    } else if (status == AnimationStatus.reverse) {
      returningNotifier.value = true;
    }
  }

  void _finishEntry(bool entered) {
    if (!_entryReady.isCompleted) _entryReady.complete(entered);
  }

  @override
  bool didPop(T? result) {
    if (willHandlePopInternally) {
      return super.didPop(result);
    }
    if (_skipHeroOnBulkExit) heroDisabled = true;
    _popped = true;
    returningNotifier.value = true;
    final popped = super.didPop(result);
    if (popped) {
      _finishEntry(false);
    } else {
      _popped = false;
      returningNotifier.value = false;
    }
    return popped;
  }

  @override
  void handleStartBackGesture({double progress = 0.0}) {
    _gestureCommitted = false;
    if (!willHandlePopInternally) {
      returningNotifier.value = true;
    }
    super.handleStartBackGesture(progress: progress);
  }

  @override
  void handleCancelBackGesture() {
    super.handleCancelBackGesture();
    if (!_popped && (controller?.isCompleted ?? true)) {
      returningNotifier.value = false;
    }
  }

  @override
  void handleCommitBackGesture() {
    if (_gestureCommitted || !popGestureInProgress) return;
    _gestureCommitted = true;
    final bool internalPop = willHandlePopInternally;
    if (!internalPop) {
      returningNotifier.value = true;
    }
    final owner = super.navigator;
    if (isCurrent) owner?.pop();
    if (internalPop) {
      if (!_popped) {
        returningNotifier.value = false;
      }
      if (owner?.userGestureInProgress == true) owner!.didStopUserGesture();
      return;
    }
    final animationController = controller;
    void finish() {
      if (_gestureCompletion case final listener?) {
        animationController?.removeStatusListener(listener);
        _gestureCompletion = null;
      }
      if (owner?.userGestureInProgress == true) owner!.didStopUserGesture();
    }

    if (animationController?.isAnimating ?? false) {
      _gestureCompletion = (status) {
        if (status == AnimationStatus.dismissed ||
            status == AnimationStatus.completed) {
          finish();
        }
      };
      animationController!.addStatusListener(_gestureCompletion!);
    } else {
      finish();
    }
  }

  @override
  void dispose() {
    _finishEntry(false);
    controller?.removeStatusListener(_entryStatus);
    if (identical(_enteringVideoPages[_entryTag], _entryReady)) {
      _enteringVideoPages.remove(_entryTag);
    }
    if (identical(_activeVideoRoutes[_entryTag], this)) {
      _activeVideoRoutes.remove(_entryTag);
    }
    if (_gestureCompletion case final listener?) {
      controller?.removeStatusListener(listener);
    }
    returningNotifier.dispose();
    entryCompletedNotifier.dispose();
    super.dispose();
  }

  @override
  Duration get transitionDuration => videoPageTransitionDuration;

  @override
  Duration get reverseTransitionDuration => videoPageReverseTransitionDuration;

  @override
  Color? get barrierColor => null;

  bool heroDisabled = false;

  /// Push 尚未完成就被打断返回时，记录打断瞬间的 animation.value（(0, 1]），
  /// 供源卡片、飞回层、下沉层统一按 `remaining = value / startValue` 归一化，
  /// 彻底避免反向跑开场弹簧造成的 ~150ms 停滞与透明度跳变。
  double? abortedReturnStartValue;

  @override
  DelegatedTransitionBuilder? get delegatedTransition => _sinkBelowPage;

  Widget? _sinkBelowPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    bool allowSnapshotting,
    Widget? child,
  ) {
    if (child == null) return null;
    if (ModalRoute.of(context)?.settings.name == '/videoV') return child;
    return _BelowPageSink(
      route: this,
      animation: secondaryAnimation,
      child: child,
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => heroDisabled
      ? super.buildTransitions(context, animation, secondaryAnimation, child)
      : child;
}

/// 下层页面（首页）的下沉 / 浮起：
/// - 窄屏保留轻微下沉缩放（0.94 <-> 1.0），用纯 RepaintBoundary 隔离底层子树；
/// - 大屏（width >= 600，如平板/折叠屏 4 列首页 + 侧边栏）使用静态监听并保持 1:1 无缩放，
///   彻底消除 2K/3K 全屏底层逐帧重采样开销，同时保持折叠/展开前后 Widget 树形一致。
class _BelowPageSink extends StatelessWidget {
  const _BelowPageSink({
    required this.route,
    required this.animation,
    required this.child,
  });

  final VideoPageTransitionRoute route;
  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bool isWideScreen =
        MediaQuery.sizeOf(context).width >= _wideScreenBreakpoint;
    return AnimatedBuilder(
      animation: isWideScreen ? kAlwaysDismissedAnimation : animation,
      child: RepaintBoundary(child: child),
      builder: (context, boundaryChild) {
        if (isWideScreen || route.heroDisabled) {
          return Transform.scale(scale: 1.0, child: boundaryChild);
        }
        final double value = animation.value;
        final double t;
        if (value <= 0.001) {
          t = 0.0;
        } else if (animation.status == AnimationStatus.reverse ||
            route.returningNotifier.value) {
          final double? abortStart = route.abortedReturnStartValue;
          if (abortStart != null && abortStart > 0.0) {
            final double abortT = ((abortStart - value) / abortStart).clamp(
              0.0,
              1.0,
            );
            final double startSink = harmonyOpenSpringCurve.transform(
              abortStart,
            );
            t = startSink * (1.0 - harmonyCloseSpringCurve.transform(abortT));
          } else {
            t = 1.0 - harmonyCloseSpringCurve.transform(1.0 - value);
          }
        } else {
          t = harmonyOpenSpringCurve.transform(value);
        }
        return Transform.scale(
          scale: 1.0 - _belowPageSinkScale * t,
          child: boundaryChild,
        );
      },
    );
  }
}

class VideoCardHero extends StatefulWidget {
  const VideoCardHero({
    super.key,
    required this.tag,
    required this.surfaceColor,
    required this.child,
    this.cornerRadius = _cardRadius,
  });

  final Object tag;
  final Color surfaceColor;
  final Widget child;
  final double cornerRadius;

  @override
  State<VideoCardHero> createState() => _VideoCardHeroState();
}

const double _returnTargetFadeStart = 0.16;
const double _returnTargetFadeEnd = 0.0;
const double _returnSourceFadeStart = 0.55;
const double _returnSourceFadeEnd = 0.18;

class _VideoCardHeroState extends State<VideoCardHero> {
  final GlobalKey _cardKey = GlobalKey();
  final GlobalKey _heroHostKey = GlobalKey();
  WeakReference<RenderBox>? _registeredBox;

  void _registerCardBox() {
    final RenderObject? obj =
        _heroHostKey.currentContext?.findRenderObject() ??
        _cardKey.currentContext?.findRenderObject();
    if (obj is RenderBox && obj.attached) {
      final ref = WeakReference(obj);
      _registeredBox = ref;
      _sourceCardBoxes[widget.tag] = ref;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _registerCardBox();
    });
  }

  @override
  void didUpdateWidget(covariant VideoCardHero oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tag != widget.tag) {
      if (identical(_sourceCardBoxes[oldWidget.tag], _registeredBox)) {
        _sourceCardBoxes.remove(oldWidget.tag);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _registerCardBox();
      });
    }
  }

  Widget _buildSourcePlaceholder(
    BuildContext context,
    Size heroSize,
    Widget child,
  ) {
    final VideoPageTransitionRoute<dynamic>? route =
        _activeVideoRoutes[widget.tag];
    final Animation<double>? routeAnim = route?.animation;
    if (route == null || routeAnim == null || route.heroDisabled) {
      return SizedBox.fromSize(size: heroSize, child: child);
    }
    return SizedBox.fromSize(
      size: heroSize,
      child: IgnorePointer(
        child: FadeTransition(
          opacity: _SourceCardFadeAnimation(routeAnim, route),
          child: child,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget cardTree = KeyedSubtree(
      key: _cardKey,
      child: _CardSurface(
        radius: widget.cornerRadius,
        cardColor: widget.surfaceColor,
        child: widget.child,
      ),
    );
    return KeyedSubtree(
      key: _heroHostKey,
      child: Hero(
        tag: widget.tag,
        curve: Curves.linear,
        reverseCurve: Curves.linear,
        transitionOnUserGestures: true,
        flightShuttleBuilder: _buildFlightShuttle,
        placeholderBuilder: _buildSourcePlaceholder,
        child: cardTree,
      ),
    );
  }

  @override
  void dispose() {
    if (identical(_sourceCardBoxes[widget.tag], _registeredBox)) {
      _sourceCardBoxes.remove(widget.tag);
    }
    _registeredBox = null;
    clearPendingVideoCardTransition(widget.tag);
    super.dispose();
  }
}

class VideoPageHeroTarget extends StatefulWidget {
  const VideoPageHeroTarget({
    super.key,
    required this.tag,
    required this.child,
  });

  final Object tag;
  final Widget child;

  @override
  State<VideoPageHeroTarget> createState() => _VideoPageHeroTargetState();
}

/// 返回后半段将源卡片从 0 平滑淡入到 1（animation.value: 0.55 -> 0.18），
/// 上方封面框由 1.0 不透明飞回层覆盖至 0.16，底部标题/UP 主区域柔和浮现，消除末帧闪跳。
class _SourceCardFadeAnimation extends Animation<double>
    with AnimationWithParentMixin<double> {
  _SourceCardFadeAnimation(this.parent, this.route);

  @override
  final Animation<double> parent;
  final VideoPageTransitionRoute<dynamic> route;

  @override
  double get value {
    if (route.heroDisabled) return 1.0;
    final bool returning =
        route.returningNotifier.value ||
        parent.status == AnimationStatus.reverse;
    if (!returning) return 0.0;
    final double? abortStart = route.abortedReturnStartValue;
    final double remaining = (abortStart != null && abortStart > 0.0)
        ? (parent.value / abortStart).clamp(0.0, 1.0)
        : parent.value;
    final double t =
        ((_returnSourceFadeStart - remaining) /
                (_returnSourceFadeStart - _returnSourceFadeEnd))
            .clamp(0.0, 1.0);
    return Curves.easeOutCubic.transform(t);
  }
}

/// 正常 Pop 时详情页主体原地快速淡出区间（1.0 -> 0.78，约 70ms），
/// 随后即通过 Offstage 剥离整棵双栏详情页子树，避免大屏逐帧光栅化与缩放重绘。
const double _detailDissolveEnd = 0.78;

/// 轻量圆角飞回层的圆角收敛区间（在 closeProgress 0 -> 0.65 内平滑从 0 过渡到卡片圆角）。
const double _returnRadiusFinish = 0.65;

/// 控制详情页主体（`pageContent`）的透明度：
/// - 正常 Pop 或 Push 中途打断返回：在归一化进度 1.0 -> 0.78 原地快速淡出，
///   把返回运动完全交给顶层轻量圆角飞回卡片；
/// - 降级 Pop（源卡片已滚出视口）：随 1.0 -> 0.0 柔和淡出。
class _DetailPageFadeAnimation extends Animation<double>
    with AnimationWithParentMixin<double> {
  _DetailPageFadeAnimation(
    this.parent, {
    required this.isFallback,
    required this.isNormalReturning,
    required this.isDegradedReturning,
    required this.isEarlyInterruptedPush,
    required this.remainingProgress,
  });

  @override
  final Animation<double> parent;
  final bool Function() isFallback;
  final bool Function() isNormalReturning;
  final bool Function() isDegradedReturning;
  final bool Function() isEarlyInterruptedPush;
  final double Function() remainingProgress;

  @override
  double get value {
    if (isFallback()) return 1.0;
    if (isNormalReturning() || isEarlyInterruptedPush()) {
      final double remaining = remainingProgress();
      final double t =
          ((remaining - _detailDissolveEnd) / (1.0 - _detailDissolveEnd))
              .clamp(0.0, 1.0);
      return Curves.easeOut.transform(t);
    }
    if (isDegradedReturning()) {
      return Curves.easeOut.transform(parent.value.clamp(0.0, 1.0));
    }
    return 1.0;
  }
}

/// 轻量圆角飞回卡片的透明度：绝大部分返回路径保持 1.0 不透明，
/// 仅在几乎完全贴合源卡片封面框的极短尾段（0.16 -> 0.0）平滑淡出交接。
class _FlyingCardFadeAnimation extends Animation<double>
    with AnimationWithParentMixin<double> {
  _FlyingCardFadeAnimation(this.parent, {required this.remainingProgress});

  @override
  final Animation<double> parent;
  final double Function() remainingProgress;

  @override
  double get value {
    final double remaining = remainingProgress();
    final double t =
        ((remaining - _returnTargetFadeEnd) /
                (_returnTargetFadeStart - _returnTargetFadeEnd))
            .clamp(0.0, 1.0);
    return Curves.easeInOut.transform(t);
  }
}

class _VideoPageHeroTargetState extends State<VideoPageHeroTarget> {
  final GlobalKey _stackKey = GlobalKey();
  ModalRoute<dynamic>? _route;
  Animation<double>? _routeAnimation;
  _DetailPageFadeAnimation? _detailFadeAnimation;
  _FlyingCardFadeAnimation? _flyingCardFadeAnimation;
  WeakReference<RenderBox>? _sourceBox;
  Rect? _sourceRect;
  Rect? _lastLiveReturnRect;
  Rect? _returnStartRect;
  Rect? _lastPushRect;
  double _lastPushRadius = _cardRadius;
  Matrix4? _lastPushTransform;
  Rect? _abortedPushStartRect;
  double _abortedPushStartRadius = 0.0;
  double? _abortedPushStartValue;
  Rect? _abortedPushPageClipRect;
  double _abortedPushPageClipRadius = 0.0;
  Matrix4? _abortedPushPageTransform;
  bool _returnEvaluated = false;
  bool _degradedReturn = false;
  bool _entryCompleted = false;
  Size? _sourceViewport;
  Offset _cachedOrigin = Offset.zero;
  Size? _cachedOriginSize;

  ImageStream? _coverStream;
  ImageStreamListener? _coverStreamListener;
  ImageInfo? _pinnedCoverInfo;

  @override
  void initState() {
    super.initState();
    if (hasPendingVideoCardTransition(widget.tag)) {
      final box = _pendingVideoTransition!.box.target;
      if (box != null && box.attached && box.hasSize) {
        _sourceBox = WeakReference(box);
        _sourceRect = MatrixUtils.transformRect(
          box.getTransformTo(null),
          Offset.zero & box.size,
        );
      }
      _pendingVideoTransition = null;
    }
  }

  void _pinCoverThumbnail(BuildContext context) {
    if (_coverStream != null) return;
    final ImageProvider? provider = _cardCoverHandoffs[widget.tag];
    if (provider == null) return;
    final ImageStream stream = provider.resolve(
      createLocalImageConfiguration(context),
    );
    final ImageStreamListener listener = ImageStreamListener(
      (ImageInfo info, bool synchronousCall) {
        if (!mounted) return;
        final ImageInfo cloned = info.clone();
        _pinnedCoverInfo?.dispose();
        _pinnedCoverInfo = cloned;
        if (!synchronousCall && _returning) {
          setState(() {});
        }
      },
      onError: (_, _) {},
    );
    _coverStream = stream;
    _coverStreamListener = listener;
    stream.addListener(listener);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_sourceRect == null) return;
    _pinCoverThumbnail(context);
    _route = ModalRoute.of(context);
    final animation = _route?.animation;
    if (identical(animation, _routeAnimation)) return;
    _routeAnimation?.removeStatusListener(_handleAnimationStatus);
    _routeAnimation = animation;
    _detailFadeAnimation = animation == null
        ? null
        : _DetailPageFadeAnimation(
            animation,
            isFallback: () => _isFallback,
            isNormalReturning: () => _returning && !_degradedReturn,
            isDegradedReturning: () => _returning && _degradedReturn,
            isEarlyInterruptedPush: () =>
                !_returning &&
                _route is VideoPageTransitionRoute &&
                (_route as VideoPageTransitionRoute).returningNotifier.value,
            remainingProgress: _normalizedRemainingProgress,
          );
    _flyingCardFadeAnimation = animation == null
        ? null
        : _FlyingCardFadeAnimation(
            animation,
            remainingProgress: _normalizedRemainingProgress,
          );
    animation?.addStatusListener(_handleAnimationStatus);
    if (animation != null) _handleAnimationStatus(animation.status);
  }

  double _normalizedRemainingProgress() {
    final Animation<double>? anim = _routeAnimation;
    if (anim == null) return 0.0;
    final double? abortStart = _abortedPushStartValue;
    if (abortStart != null && abortStart > 0.0) {
      return (anim.value / abortStart).clamp(0.0, 1.0);
    }
    return anim.value.clamp(0.0, 1.0);
  }

  bool get _isFallback {
    final route = _route;
    return route is VideoPageTransitionRoute && route.heroDisabled;
  }

  void _clearAbortedPushState() {
    _abortedPushStartRect = null;
    _abortedPushStartRadius = 0.0;
    _abortedPushStartValue = null;
    _abortedPushPageClipRect = null;
    _abortedPushPageClipRadius = 0.0;
    _abortedPushPageTransform = null;
    final route = _route;
    if (route is VideoPageTransitionRoute) {
      route.abortedReturnStartValue = null;
    }
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _route?.offstage == false) {
      _entryCompleted = true;
      _lastLiveReturnRect = null;
      _returnStartRect = null;
      _returnEvaluated = false;
      _degradedReturn = false;
      _clearAbortedPushState();
    }
    if (_entryCompleted && status == AnimationStatus.reverse && mounted) {
      _lastLiveReturnRect = null;
      _returnEvaluated = false;
      if (_cardCoverHandoffs[widget.tag] case final cover?) {
        precacheImage(cover, context, onError: (_, _) {});
      }
    }
  }

  /// 将任意全局坐标矩形统一变换到本页 Stack 的局部坐标系（`globalToLocal`），
  /// 彻底消除状态栏显隐、安全区偏移、分栏/缩放容器导致的跨路由坐标系错位。
  Rect _globalRectToStackSpace(Rect globalRect) {
    final RenderObject? stackObj = _stackKey.currentContext?.findRenderObject();
    if (stackObj is RenderBox && stackObj.attached && stackObj.hasSize) {
      final Offset topLeft = stackObj.globalToLocal(globalRect.topLeft);
      final Offset bottomRight = stackObj.globalToLocal(globalRect.bottomRight);
      final Rect local = Rect.fromPoints(topLeft, bottomRight);
      if (local.isFinite && !local.isEmpty) {
        return local;
      }
    }
    return globalRect.shift(-_cachedOrigin);
  }

  Rect? _rectInStackSpace(RenderBox? box) {
    if (box == null || !box.attached || !box.hasSize || box.size.isEmpty) {
      return null;
    }
    final Rect globalRect = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    if (!globalRect.isFinite || globalRect.isEmpty) {
      return null;
    }
    final Rect localRect = _globalRectToStackSpace(globalRect);
    if (!localRect.isFinite || localRect.isEmpty) {
      return null;
    }
    return localRect;
  }

  /// 实时测量源卡片在当前 Stack 局部坐标系下的 Rect。
  /// 优先读取挂在 `VideoCardHero` 外层的 `_sourceCardBoxes[tag]`，兜底 `_sourceBox`。
  Rect? _measureLiveReturnRect(Size viewportSize) {
    final RenderBox? registered = _sourceCardBoxes[widget.tag]?.target;
    final RenderBox? box =
        (registered != null && registered.attached && registered.hasSize)
        ? registered
        : _sourceBox?.target;
    final Rect? localRect = _rectInStackSpace(box);
    if (localRect == null) {
      return null;
    }
    if (!localRect.overlaps(Offset.zero & viewportSize)) {
      return null;
    }
    return localRect;
  }

  Rect _measureReturnStartRect({
    required Size size,
    required EdgeInsets viewPadding,
  }) {
    final RenderBox? videoBox = _videoPlayerBoxes[widget.tag]?.target;
    final Rect? measured = _rectInStackSpace(videoBox);
    if (measured != null && measured.overlaps(Offset.zero & size)) {
      return measured;
    }
    return _estimateVideoRect(
      size: size,
      viewPadding: viewPadding,
      removeSafeArea: Pref.removeSafeArea,
      horizontalScreen: Pref.horizontalScreen,
    );
  }

  Rect _resolveLiveFlyingCardRect({
    required Size size,
    required EdgeInsets viewPadding,
    required bool abortedPush,
    required double closeProgress,
    required double remaining,
  }) {
    final Rect? live = _measureLiveReturnRect(size);
    if (live != null) {
      _lastLiveReturnRect = live;
    }
    final Rect source =
        live ?? _lastLiveReturnRect ?? _globalRectToStackSpace(_sourceRect!);
    final double cardCoverHeight = math.min(
      source.height,
      source.width / Style.aspectRatio,
    );
    final Rect cardCoverRect = Rect.fromLTWH(
      source.left,
      source.top,
      source.width,
      cardCoverHeight,
    );
    final Rect startRect;
    final double returnProgress;
    if (abortedPush) {
      startRect = _abortedPushStartRect ?? cardCoverRect;
      final double abortT = (1.0 - remaining).clamp(0.0, 1.0);
      returnProgress = harmonyCloseSpringCurve.transform(abortT);
    } else {
      startRect =
          _returnStartRect ??
          _estimateVideoRect(
            size: size,
            viewPadding: viewPadding,
            removeSafeArea: Pref.removeSafeArea,
            horizontalScreen: Pref.horizontalScreen,
          );
      returnProgress = closeProgress;
    }
    return Rect.lerp(startRect, cardCoverRect, returnProgress)!;
  }

  bool get _returning =>
      _entryCompleted &&
      (_routeAnimation?.status == AnimationStatus.reverse ||
          (_route?.popGestureInProgress ?? false) ||
          (_route is VideoPageTransitionRoute &&
              (_route as VideoPageTransitionRoute).returningNotifier.value &&
              _routeAnimation?.status != AnimationStatus.completed));

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_handleAnimationStatus);
    if (_coverStream != null && _coverStreamListener != null) {
      _coverStream!.removeListener(_coverStreamListener!);
    }
    _coverStream = null;
    _coverStreamListener = null;
    _pinnedCoverInfo?.dispose();
    _pinnedCoverInfo = null;
    _sourceBox = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final animation = _routeAnimation;
    final detailFadeAnimation = _detailFadeAnimation;
    final flyingCardFadeAnimation = _flyingCardFadeAnimation;
    if (_sourceRect == null ||
        animation == null ||
        detailFadeAnimation == null ||
        flyingCardFadeAnimation == null) {
      return widget.child;
    }
    final EdgeInsets viewPadding = MediaQuery.viewPaddingOf(context);
    final ThemeData themeData = Theme.of(context);
    final bool isLightTheme = themeData.brightness == Brightness.light;
    final Color fallbackSurfaceColor =
        _cardSurfaceColors[widget.tag] ??
        themeData.colorScheme.surfaceContainer;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (size.isEmpty) return widget.child;
        final viewport = Offset.zero & size;
        if (_cachedOriginSize != size) {
          _cachedOriginSize = size;
          final box = context.findRenderObject();
          _cachedOrigin = box is RenderBox && box.hasSize
              ? box.localToGlobal(Offset.zero)
              : Offset.zero;
        }
        final sourceViewport = _sourceViewport ??= size;

        final Widget pageContent = SizedBox.fromSize(
          size: size,
          child: FadeTransition(
            opacity: detailFadeAnimation,
            child: RepaintBoundary(child: widget.child),
          ),
        );

        return AnimatedBuilder(
          animation: animation,
          child: pageContent,
          builder: (context, child) {
            final returning = _returning;
            Rect? liveReturnRect;
            if (returning) {
              liveReturnRect = _measureLiveReturnRect(size);
              if (!_returnEvaluated) {
                _returnEvaluated = true;
                _degradedReturn = liveReturnRect == null;
                _returnStartRect ??= _measureReturnStartRect(
                  size: size,
                  viewPadding: viewPadding,
                );
              }
              if (liveReturnRect != null) {
                _lastLiveReturnRect = liveReturnRect;
              }
            }

            final route = _route;
            final heroDisabled =
                route is VideoPageTransitionRoute && route.heroDisabled;
            final windowChanged = returning && sourceViewport != size;
            if (!heroDisabled && windowChanged) {
              if (route is VideoPageTransitionRoute) route.heroDisabled = true;
            }
            final fallback = heroDisabled || windowChanged;

            final double value = animation.value;
            final double openProgress = harmonyOpenSpringCurve.transform(value);
            final double closeProgress = harmonyCloseSpringCurve.transform(
              1.0 - value,
            );
            final bool fadingOut =
                returning ||
                animation.status == AnimationStatus.reverse ||
                (route is VideoPageTransitionRoute &&
                    route.returningNotifier.value);

            final bool normalReturn = !fallback && returning && !_degradedReturn;
            final bool degradedReturn =
                !fallback && returning && _degradedReturn;
            final bool abortedPush =
                !fallback &&
                !returning &&
                fadingOut &&
                animation.status != AnimationStatus.completed;
            final bool pushFlying =
                !fallback &&
                !returning &&
                !abortedPush &&
                animation.status != AnimationStatus.completed;

            final Rect source = (returning || abortedPush)
                ? (liveReturnRect ??
                      _lastLiveReturnRect ??
                      _globalRectToStackSpace(_sourceRect!))
                : _globalRectToStackSpace(_sourceRect!);

            if (abortedPush && _abortedPushStartValue == null) {
              final double startVal = value.clamp(0.01, 1.0);
              _abortedPushStartValue = startVal;
              if (route is VideoPageTransitionRoute) {
                route.abortedReturnStartValue = startVal;
              }
              final Rect clipRect =
                  _lastPushRect ?? Rect.lerp(source, viewport, openProgress)!;
              final double clipRadius = _lastPushRect != null
                  ? _lastPushRadius
                  : _cardRadius * (1.0 - openProgress);
              final Matrix4 frozenTransform =
                  _lastPushTransform ?? Matrix4.identity();
              _abortedPushPageClipRect = clipRect;
              _abortedPushPageClipRadius = clipRadius;
              _abortedPushPageTransform = frozenTransform;
              _abortedPushStartRadius = clipRadius;

              Rect? candidate;
              final RenderBox? videoBox = _videoPlayerBoxes[widget.tag]?.target;
              final Rect? measured = _rectInStackSpace(videoBox);
              if (measured != null) {
                final Rect clipped = measured.intersect(clipRect);
                if (clipped.isFinite &&
                    clipped.width > 1 &&
                    clipped.height > 1) {
                  candidate = clipped;
                }
              }
              if (candidate == null) {
                final Rect estimated = _estimateVideoRect(
                  size: size,
                  viewPadding: viewPadding,
                  removeSafeArea: Pref.removeSafeArea,
                  horizontalScreen: Pref.horizontalScreen,
                );
                final Rect transformed = MatrixUtils.transformRect(
                  frozenTransform,
                  estimated,
                );
                final Rect clipped = transformed.intersect(clipRect);
                if (clipped.isFinite &&
                    clipped.width > 1 &&
                    clipped.height > 1) {
                  candidate = clipped;
                }
              }
              if (candidate == null) {
                final double fallbackH = math.min(
                  clipRect.height,
                  clipRect.width / Style.aspectRatio,
                );
                candidate = Rect.fromLTWH(
                  clipRect.left,
                  clipRect.top,
                  clipRect.width,
                  fallbackH,
                );
              }
              _abortedPushStartRect = candidate;
            }

            final double remaining = _normalizedRemainingProgress();
            final double returnScrimDecay = Curves.easeOut.transform(
              ((remaining - 0.16) / 0.84).clamp(0.0, 1.0),
            );
            // 亮色模式下首页与详情页同为白底：Pop/打断返回阶段彻底取消黑色遮罩（0.0），
            // 避免详情页前 70ms 淡出时暴露深色 scrim 导致「纯白 -> 骤暗 -> 纯白」闪黑；
            // Push 阶段压至极轻（0.06），深色模式保持原有柔和层次（0.35）。
            final double scrimAlpha;
            if (isLightTheme) {
              scrimAlpha = (returning || abortedPush)
                  ? 0.0
                  : _lightPushScrimOpacity * openProgress;
            } else {
              scrimAlpha =
                  _darkScrimOpacity *
                  (returning
                      ? returnScrimDecay
                      : (abortedPush
                            ? harmonyOpenSpringCurve.transform(
                                    _abortedPushStartValue ?? value,
                                  ) *
                                  returnScrimDecay
                            : openProgress));
            }
            final bool scrimVisible =
                !fallback &&
                animation.status != AnimationStatus.completed &&
                scrimAlpha > 0.002;

            final bool ticking =
                fallback ||
                !_freezePageWhileFlying ||
                animation.status == AnimationStatus.completed;
            final Widget pageContentChild = TickerMode(
              enabled: ticking,
              child: child!,
            );

            // 保持 Positioned -> ClipRRect -> Transform -> Offstage 树形在进场、静止、
            // 退场全生命周期绝对一致，杜绝完成或 Pop 首帧触发 VideoDetailPageV 卸载重建！
            Clip pageClipBehavior = Clip.none;
            _RRectClipper? pageClipper;
            AlignmentGeometry pageTransformAlignment = Alignment.topLeft;
            Matrix4 pageTransform = Matrix4.identity();
            bool hideDetailPage = false;

            if (pushFlying) {
              final Rect openRect = Rect.lerp(source, viewport, openProgress)!;
              final double openRadius = _cardRadius * (1.0 - openProgress);
              final double scaleX = openRect.width / size.width;
              final double scaleY = openRect.height / size.height;
              final double pageScale = scaleX > scaleY ? scaleX : scaleY;
              final double scaledWidth = size.width * pageScale;
              final double dx = openRect.width >= scaledWidth
                  ? (openRect.width - scaledWidth) / 2
                  : 0.0;
              final double topInset = Pref.removeSafeArea
                  ? 0.0
                  : viewPadding.top;
              final double pageTop =
                  openRect.top - topInset * pageScale * (1.0 - openProgress);
              pageTransform = Matrix4.diagonal3Values(pageScale, pageScale, 1.0)
                ..setTranslationRaw(openRect.left + dx, pageTop, 0.0);
              pageClipBehavior = openRadius > 0.5
                  ? Clip.antiAlias
                  : Clip.hardEdge;
              pageClipper = _RRectClipper(
                RRect.fromRectAndRadius(openRect, Radius.circular(openRadius)),
              );
              _lastPushRect = openRect;
              _lastPushRadius = openRadius;
              _lastPushTransform = pageTransform;
            } else if (abortedPush) {
              // Push 中途打断返回：冻结此刻页面变换并原地快速淡出后 Offstage，
              // 彻底消除反向走开场弹簧导致的 ~150ms 停滞与白屏/分栏闪切。
              final Rect frozenClip = _abortedPushPageClipRect!;
              final double frozenRadius = _abortedPushPageClipRadius;
              pageTransform = _abortedPushPageTransform!;
              pageClipBehavior = frozenRadius > 0.5
                  ? Clip.antiAlias
                  : Clip.hardEdge;
              pageClipper = _RRectClipper(
                RRect.fromRectAndRadius(
                  frozenClip,
                  Radius.circular(frozenRadius),
                ),
              );
              hideDetailPage = detailFadeAnimation.value <= 0.002;
            } else if (degradedReturn) {
              final double v = (1.0 - closeProgress).clamp(0.0, 1.0);
              final double scale = 0.90 + 0.10 * v;
              pageTransformAlignment = Alignment.center;
              pageTransform = Matrix4.diagonal3Values(scale, scale, 1.0);
            } else if (normalReturn) {
              // Pop 期间绝不缩放或裁切双栏详情页主体；原地快速淡出（1.0 -> 0.78）后
              // 立即 Offstage 脱离渲染管线，大屏 GPU 负载与小屏完全持平。
              hideDetailPage = detailFadeAnimation.value <= 0.002;
            }

            final bool showFlyingCard = normalReturn || abortedPush;
            double flyingCardRadius = 0.0;
            if (showFlyingCard) {
              final double startRadius = abortedPush
                  ? _abortedPushStartRadius
                  : 0.0;
              final double returnProgress = abortedPush
                  ? harmonyCloseSpringCurve.transform(
                      (1.0 - remaining).clamp(0.0, 1.0),
                    )
                  : closeProgress;
              final double radiusT = Curves.easeOutCubic.transform(
                (returnProgress / _returnRadiusFinish).clamp(0.0, 1.0),
              );
              flyingCardRadius =
                  startRadius + (_cardRadius - startRadius) * radiusT;
            }

            return Stack(
              key: _stackKey,
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  key: const ValueKey('video-transition-scrim'),
                  child: IgnorePointer(
                    child: ColoredBox(
                      color: Colors.black.withValues(
                        alpha: scrimVisible ? scrimAlpha : 0,
                      ),
                    ),
                  ),
                ),
                Positioned.fill(
                  key: const ValueKey('video-transition-page-position'),
                  child: ClipRRect(
                    key: const ValueKey('video-transition-page-container'),
                    clipBehavior: pageClipBehavior,
                    clipper: pageClipper,
                    child: Transform(
                      key: const ValueKey('video-transition-page-transform'),
                      alignment: pageTransformAlignment,
                      transform: pageTransform,
                      child: Offstage(
                        offstage: hideDetailPage,
                        child: pageContentChild,
                      ),
                    ),
                  ),
                ),
                Positioned.fill(
                  key: const ValueKey('video-transition-hero-position'),
                  child: IgnorePointer(
                    child: Hero(
                      tag: widget.tag,
                      curve: Curves.linear,
                      reverseCurve: Curves.linear,
                      transitionOnUserGestures: true,
                      flightShuttleBuilder: _buildFlightShuttle,
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
                if (showFlyingCard)
                  Positioned.fill(
                    key: const ValueKey('video-transition-return-card'),
                    child: CustomSingleChildLayout(
                      delegate: _ReturnCardLayoutDelegate(
                        relayout: animation,
                        abortedPush: abortedPush,
                        closeProgress: closeProgress,
                        remaining: remaining,
                        resolveRect: () => _resolveLiveFlyingCardRect(
                          size: size,
                          viewPadding: viewPadding,
                          abortedPush: abortedPush,
                          closeProgress: closeProgress,
                          remaining: remaining,
                        ),
                      ),
                      child: IgnorePointer(
                        child: FadeTransition(
                          opacity: flyingCardFadeAnimation,
                          child: _LightweightReturnCard(
                            radius: flyingCardRadius,
                            surfaceColor: fallbackSurfaceColor,
                            pinnedImage: _pinnedCoverInfo?.image,
                            fallbackProvider: _cardCoverHandoffs[widget.tag],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

/// 在布局阶段（Overlay 中首页路由已先完成本帧 layout 之后）实时把飞回卡片
/// 对齐到源卡片在当前 Stack 局部坐标系下的精确位置，消除状态栏恢复/顶栏高度
/// 动画期间的 build-vs-layout 错位，保证落位 0px 偏差。
class _ReturnCardLayoutDelegate extends SingleChildLayoutDelegate {
  _ReturnCardLayoutDelegate({
    required super.relayout,
    required this.resolveRect,
    required this.abortedPush,
    required this.closeProgress,
    required this.remaining,
  });

  final Rect Function() resolveRect;
  final bool abortedPush;
  final double closeProgress;
  final double remaining;
  Rect _lastRect = Rect.zero;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final Rect rect = resolveRect();
    _lastRect = rect;
    return BoxConstraints.tightFor(
      width: math.max(0.0, rect.width),
      height: math.max(0.0, rect.height),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) => _lastRect.topLeft;

  @override
  bool shouldRelayout(covariant _ReturnCardLayoutDelegate oldDelegate) =>
      oldDelegate.abortedPush != abortedPush ||
      oldDelegate.closeProgress != closeProgress ||
      oldDelegate.remaining != remaining;
}

/// 轻量圆角飞回层：仅绘制单张预热好的视频静态封面与平滑圆角容器，
/// 无评论区/简介栏复杂子树，无动态离屏 saveLayer。
class _LightweightReturnCard extends StatelessWidget {
  const _LightweightReturnCard({
    required this.radius,
    required this.surfaceColor,
    required this.pinnedImage,
    required this.fallbackProvider,
  });

  final double radius;
  final Color surfaceColor;
  final ui.Image? pinnedImage;
  final ImageProvider? fallbackProvider;

  @override
  Widget build(BuildContext context) {
    final BorderRadius borderRadius = BorderRadius.all(Radius.circular(radius));
    final ui.Image? image = pinnedImage;
    if (image != null) {
      return ClipRRect(
        borderRadius: borderRadius,
        clipBehavior: radius > 0.5 ? Clip.antiAlias : Clip.hardEdge,
        child: SizedBox.expand(
          child: RawImage(
            image: image,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.low,
            colorBlendMode: NetworkImgLayer.reduce ? BlendMode.modulate : null,
            color: NetworkImgLayer.reduce ? NetworkImgLayer.reduceLuxColor : null,
          ),
        ),
      );
    }
    final Color? reduceColor = NetworkImgLayer.reduce
        ? NetworkImgLayer.reduceLuxColor
        : null;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: borderRadius,
        image: fallbackProvider == null
            ? null
            : DecorationImage(
                image: fallbackProvider!,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.low,
                colorFilter: reduceColor != null
                    ? ColorFilter.mode(
                        reduceColor,
                        BlendMode.modulate,
                      )
                    : null,
              ),
      ),
    );
  }
}

/// 兜底估算详情页视频区域 Rect（仅在 `VideoPlayerTransitionAnchor` 未挂载时使用）。
Rect _estimateVideoRect({
  required Size size,
  required EdgeInsets viewPadding,
  required bool removeSafeArea,
  required bool horizontalScreen,
}) {
  final double topInset = removeSafeArea ? 0.0 : viewPadding.top;
  final bool isLandscapeLayout =
      horizontalScreen && size.width / size.height >= kScreenRatio;
  double leftInset = 0.0;
  double videoWidth = size.width;
  double videoHeight = (size.width / Style.aspectRatio16x9).clamp(
    1.0,
    size.height,
  );
  if (isLandscapeLayout) {
    leftInset = removeSafeArea ? 0.0 : viewPadding.left;
    double w =
        clampDouble(size.height / size.width * 1.08, 0.5, 0.7) * size.width;
    if (size.width >= 560) {
      w = size.width - clampDouble(size.width - w, 280, 425);
    }
    final double h = w / Style.aspectRatio16x9;
    if (h > size.height) {
      videoHeight =
          (size.height - (removeSafeArea ? 0.0 : viewPadding.vertical)).clamp(
            1.0,
            size.height,
          );
      videoWidth = (videoHeight * Style.aspectRatio16x9).clamp(1.0, size.width);
    } else {
      videoWidth = w;
      videoHeight = h;
    }
  } else if (horizontalScreen &&
      size.width / Style.aspectRatio16x9 >= 0.4 * size.height &&
      size.width / size.height < kScreenRatio) {
    leftInset = removeSafeArea ? 0.0 : viewPadding.left;
    videoWidth = size.width;
    videoHeight = (size.height / 2.5).clamp(1.0, size.height);
  }
  return Rect.fromLTWH(leftInset, topInset, videoWidth, videoHeight);
}

/// 硬件加速解析圆角矩形裁剪（`Clip.antiAlias` 不触发离屏 `saveLayer`）。
class _RRectClipper extends CustomClipper<RRect> {
  const _RRectClipper(this.rrect);

  final RRect rrect;

  @override
  RRect getClip(Size size) => rrect;

  @override
  bool shouldReclip(_RRectClipper oldClipper) => oldClipper.rrect != rrect;
}

class _CardSurface extends StatelessWidget {
  const _CardSurface({
    required this.child,
    required this.cardColor,
    this.radius = _cardRadius,
  });

  final Widget child;
  final double radius;
  final Color cardColor;

  @override
  Widget build(BuildContext context) => child;
}

Offset _flightBoxOrigin(BuildContext context) {
  final box = context.findRenderObject();
  return box is RenderBox && box.hasSize
      ? box.localToGlobal(Offset.zero)
      : Offset.zero;
}

Widget _buildFlightShuttle(
  BuildContext flightContext,
  Animation<double> animation,
  HeroFlightDirection direction,
  BuildContext fromHeroContext,
  BuildContext toHeroContext,
) {
  final returning = direction == HeroFlightDirection.pop;
  final cardContext = returning ? toHeroContext : fromHeroContext;
  final pageContext = returning ? fromHeroContext : toHeroContext;
  final cardHero = cardContext.widget;
  if (cardHero is! Hero || cardHero.child is! _CardSurface) {
    return const SizedBox.shrink();
  }
  final cardSurface = cardHero.child as _CardSurface;
  final cardBox = cardContext.findRenderObject();
  final pageBox = pageContext.findRenderObject();
  if (cardBox is! RenderBox || !cardBox.hasSize || cardBox.size.isEmpty) {
    return const SizedBox.shrink();
  }
  if (pageBox is! RenderBox || !pageBox.hasSize || pageBox.size.isEmpty) {
    return const SizedBox.shrink();
  }
  final ModalRoute<dynamic>? pageRoute = ModalRoute.of(pageContext);
  return _FlightCardLayer(
    animation: pageRoute?.animation ?? animation,
    route: pageRoute is VideoPageTransitionRoute ? pageRoute : null,
    flightContext: flightContext,
    returning: returning,
    cardRect: cardBox.localToGlobal(Offset.zero) & cardBox.size,
    viewportRect: pageBox.localToGlobal(Offset.zero) & pageBox.size,
    cardColor: cardSurface.cardColor,
    radius: cardSurface.radius,
  );
}

class _FlightCardLayer extends StatefulWidget {
  const _FlightCardLayer({
    required this.animation,
    required this.route,
    required this.flightContext,
    required this.returning,
    required this.cardRect,
    required this.viewportRect,
    required this.cardColor,
    required this.radius,
  });

  final Animation<double> animation;
  final VideoPageTransitionRoute<dynamic>? route;
  final BuildContext flightContext;
  final bool returning;
  final Rect cardRect;
  final Rect viewportRect;
  final Color cardColor;
  final double radius;

  @override
  State<_FlightCardLayer> createState() => _FlightCardLayerState();
}

class _FlightCardLayerState extends State<_FlightCardLayer> {
  late final Widget _staticVeil = RepaintBoundary(
    child: SizedBox.fromSize(
      size: widget.cardRect.size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: widget.cardColor,
          borderRadius: BorderRadius.all(Radius.circular(widget.radius)),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.returning) {
      return const SizedBox.shrink();
    }
    return AnimatedBuilder(
      animation: widget.animation,
      child: _staticVeil,
      builder: (context, child) {
        if (widget.animation.status == AnimationStatus.reverse ||
            (widget.route?.returningNotifier.value ?? false)) {
          return const SizedBox.shrink();
        }
        final double progress = widget.animation.value;
        final double veilAlpha = (1.0 - _veilFadeCurve.transform(progress))
            .clamp(0.0, 1.0);
        if (veilAlpha <= _paintEpsilon) {
          return const SizedBox.shrink();
        }
        final bool horizontal = _isHorizontalFlight(
          widget.cardRect.size,
          widget.viewportRect.size,
        );
        final double openProgress = harmonyOpenSpringCurve.transform(progress);
        final Rect rect = Rect.lerp(
          widget.cardRect,
          widget.viewportRect,
          openProgress,
        )!;
        final Offset flightOrigin = horizontal
            ? rect.topLeft
            : _flightBoxOrigin(widget.flightContext);
        final Rect localRect = rect.shift(-flightOrigin);
        final double sx = localRect.width / widget.cardRect.width;
        final double sy = localRect.height / widget.cardRect.height;
        final Matrix4 matrix = Matrix4.diagonal3Values(sx, sy, 1.0)
          ..setTranslationRaw(localRect.left, localRect.top, 0.0);
        return Align(
          alignment: Alignment.topLeft,
          child: Transform(
            transform: matrix,
            alignment: Alignment.topLeft,
            child: Opacity(
              opacity: veilAlpha,
              child: child,
            ),
          ),
        );
      },
    );
  }
}
