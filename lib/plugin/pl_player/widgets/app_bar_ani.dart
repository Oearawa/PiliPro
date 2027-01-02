import 'package:PiliPlus/common/widgets/view_safe_area.dart';
import 'package:PiliPlus/plugin/pl_player/utils/fullscreen.dart';
import 'package:PiliPlus/plugin/pl_player/widgets/top_inset_padding.dart';
import 'package:material_ui/material_ui.dart';

class AppBarAni extends StatelessWidget {
  const AppBarAni({
    super.key,
    required this.child,
    required this.controller,
    required this.isTop,
    required this.isFullScreen,
    required this.removeSafeArea,
    this.useGradient = true,
  });

  final Widget child;
  final AnimationController controller;
  final bool isTop;
  final bool isFullScreen;
  final bool removeSafeArea;
  final bool useGradient;

  static const controlShadows = <Shadow>[
    Shadow(blurRadius: 2.5, color: Color(0x99000000), offset: Offset(0, 1)),
  ];

  static final _topPos = Tween<Offset>(
    begin: const Offset(0.0, -1.0),
    end: Offset.zero,
  ).chain(CurveTween(curve: Curves.easeOutCubic));

  static const _topDecoration = LinearGradient(
    begin: Alignment.bottomCenter,
    end: Alignment.topCenter,
    stops: <double>[0.0, 0.28, 0.58, 0.84, 1.0],
    colors: <Color>[
      Color(0x00000000),
      Color(0x14000000),
      Color(0x38000000),
      Color(0x6E000000),
      Color(0xA6000000),
    ],
  );

  static final _bottomPos = Tween<Offset>(
    begin: const Offset(0, 1.2),
    end: Offset.zero,
  ).chain(CurveTween(curve: Curves.easeOutCubic));

  static const _bottomDecoration = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    stops: <double>[0.0, 0.28, 0.58, 0.84, 1.0],
    colors: <Color>[
      Color(0x00000000),
      Color(0x14000000),
      Color(0x38000000),
      Color(0x6E000000),
      Color(0xA6000000),
    ],
  );

  @override
  Widget build(BuildContext context) {
    // 鸿蒙：全屏画面铺满窗口后，只让顶部控件下移避让原生装饰安全区；
    // 其余平台/场景返回 null，行为与上游一致。
    final top = harmonyDecorTopInset(
      context,
      isFullScreen: isFullScreen,
      removeSafeArea: removeSafeArea,
    );
    Widget result = child;
    if (!removeSafeArea) {
      result = ViewSafeArea(
        left: isFullScreen,
        right: isFullScreen,
        child: result,
      );
      // 与弹幕共用同一套顶部避让（TopInsetPadding），
      // 仅顶部栏需要，底部栏不避让
      result = TopInsetPadding(inset: isTop ? top : null, child: result);
    }
    final Widget content = useGradient
        ? DecoratedBox(
            decoration: BoxDecoration(
              gradient: isTop ? _topDecoration : _bottomDecoration,
            ),
            child: result,
          )
        : IconTheme.merge(
            data: const IconThemeData(shadows: controlShadows),
            child: DefaultTextStyle.merge(
              style: const TextStyle(shadows: controlShadows),
              child: result,
            ),
          );
    // RepaintBoundary 必须位于 SlideTransition 内部，使控制条滑入/滑出时直接平移缓存的 GPU 纹理层，
    // 避免逐帧重绘内部文字/图标/阴影。
    return SlideTransition(
      position: controller.drive(isTop ? _topPos : _bottomPos),
      child: RepaintBoundary(child: content),
    );
  }
}
