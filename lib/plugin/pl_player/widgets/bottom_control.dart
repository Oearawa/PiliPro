import 'package:PiliPlus/common/widgets/progress_bar/audio_video_progress_bar.dart';
import 'package:PiliPlus/common/widgets/progress_bar/segment_progress_bar.dart';
import 'package:PiliPlus/pages/video/controller.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/view/view.dart';
import 'package:PiliPlus/utils/extension/theme_ext.dart';
import 'package:PiliPlus/utils/feed_back.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:material_ui/material_ui.dart';
import 'package:get/get.dart';

class BottomControl extends StatelessWidget {
  const BottomControl({
    super.key,
    required this.maxWidth,
    required this.isFullScreen,
    required this.animCtr,
    required this.controller,
    required this.buildBottomControl,
    required this.videoDetailController,
  });

  final double maxWidth;
  final bool isFullScreen;
  final AnimationController animCtr;
  final PlPlayerController controller;
  final ValueGetter<Widget> buildBottomControl;
  final VideoDetailController videoDetailController;

  void onDragStart(ThumbDragDetails duration) {
    feedBack();
    controller.onSeekStart(duration.seconds);
  }

  void onDragUpdate(ThumbDragDetails duration) {
    if (!controller.isFileSource && controller.showSeekPreview) {
      controller.updatePreviewIndex(duration.seconds);
      if (controller.hoverDx != null) {
        controller.hoverDx = duration.localPosition.dx;
      }
    }
    controller.seekPosition.value = duration.seconds;
  }

  void onSeek(int milliseconds) {
    controller
      ..hoverDx = null
      ..position.value = milliseconds ~/ 1000
      ..onSeekEnd()
      ..seekTo(Duration(milliseconds: milliseconds));
  }

  void _onHover(double dx, int seconds) {
    if (animCtr.isAnimating) return;
    if (controller.isSeeking.rawValue) return;
    controller
      ..hoverDx = dx
      ..seekPosition.value = seconds
      ..updatePreviewIndex(seconds);
  }

  void _onExit() {
    if (controller.isSeeking.rawValue || controller.hoverDx == null) {
      return;
    }
    controller
      ..hidePreview()
      ..hideTaskControls();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    final primary = colorScheme.isLight
        ? colorScheme.inversePrimary
        : colorScheme.primary;
    final thumbGlowColor = primary.withAlpha(80);
    final bufferedBarColor = primary.withValues(alpha: 0.4);

    final enableHover =
        PlatformUtils.isDesktop &&
        controller.showSeekPreview &&
        !controller.isFileSource;

    return Padding(
      padding: const .symmetric(horizontal: 10, vertical: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 7),
            // 保持进度条子树常驻并由独立 RepaintBoundary 隔离：
            // 隐藏控制条时不再瞬间卸载重建导致高度塌缩与首帧掉帧，
            // 同时通过 _CachedProgressBar 在隐藏期间冻结 Rx 订阅避免离屏每秒无效重绘。
            child: RepaintBoundary(
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.bottomCenter,
                children: [
                  _CachedProgressBar(
                    controller: controller,
                    primary: primary,
                    bufferedBarColor: bufferedBarColor,
                    thumbGlowColor: thumbGlowColor,
                    onDragStart: onDragStart,
                    onDragUpdate: onDragUpdate,
                    onSeek: onSeek,
                    onHover: enableHover ? _onHover : null,
                    onExit: enableHover ? _onExit : null,
                  ),
                  if (controller.enableBlock)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 5.25,
                      child: Obx(() {
                        if (videoDetailController.segmentProgressList.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return SegmentProgressBar(
                          segments: videoDetailController.segmentProgressList,
                        );
                      }),
                    ),
                  if (controller.showViewPoints)
                    Obx(() {
                      if (videoDetailController.showVP.value &&
                          videoDetailController.viewPointList.isNotEmpty) {
                        return Padding(
                          padding: const .only(bottom: 8.75),
                          child: ViewPointSegmentProgressBar(
                            segments: videoDetailController.viewPointList,
                            fontFamily: Theme.of(
                              context,
                            ).textTheme.bodyMedium?.fontFamily,
                            fontWeight: Theme.of(
                              context,
                            ).textTheme.bodyMedium?.fontWeight,
                            onSeek: PlatformUtils.isDesktop
                                ? controller.seekTo
                                : null,
                          ),
                        );
                      }
                      return const SizedBox.shrink();
                    }),
                  Obx(() {
                    if (videoDetailController.showDmTrendChart.value) {
                      if (videoDetailController.dmTrend.value?.dataOrNull
                          case final list?) {
                        return buildDmChart(
                          primary,
                          list,
                          videoDetailController,
                          4.5,
                        );
                      }
                    }
                    return const SizedBox.shrink();
                  }),
                ],
              ),
            ),
          ),
          buildBottomControl(),
        ],
      ),
    );
  }
}

class _CachedProgressBar extends StatefulWidget {
  const _CachedProgressBar({
    required this.controller,
    required this.primary,
    required this.bufferedBarColor,
    required this.thumbGlowColor,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onSeek,
    required this.onHover,
    required this.onExit,
  });

  final PlPlayerController controller;
  final Color primary;
  final Color bufferedBarColor;
  final Color thumbGlowColor;
  final ValueChanged<ThumbDragDetails> onDragStart;
  final ValueChanged<ThumbDragDetails> onDragUpdate;
  final ValueChanged<int> onSeek;
  final void Function(double dx, int seconds)? onHover;
  final VoidCallback? onExit;

  @override
  State<_CachedProgressBar> createState() => _CachedProgressBarState();
}

class _CachedProgressBarState extends State<_CachedProgressBar> {
  int _lastProgress = 0;
  int _lastBuffered = 0;
  int _lastTotal = 0;

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      if (widget.controller.showControls.value) {
        _lastProgress = widget.controller.progress;
        _lastBuffered = widget.controller.buffered.value;
        _lastTotal = widget.controller.duration.value;
      }
      return ProgressBar(
        progress: _lastProgress,
        buffered: _lastBuffered,
        total: _lastTotal,
        progressBarColor: widget.primary,
        baseBarColor: const Color(0x33FFFFFF),
        bufferedBarColor: widget.bufferedBarColor,
        thumbColor: widget.primary,
        thumbGlowColor: widget.thumbGlowColor,
        barHeight: 3.5,
        thumbRadius: 7,
        thumbGlowRadius: 25,
        onDragStart: widget.onDragStart,
        onDragUpdate: widget.onDragUpdate,
        onSeek: widget.onSeek,
        onHover: widget.onHover,
        onExit: widget.onExit,
      );
    });
  }
}
