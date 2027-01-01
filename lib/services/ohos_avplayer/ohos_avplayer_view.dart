import 'dart:math' as math;

import 'package:PiliPlus/plugin/pl_player/models/video_fit_type.dart';
import 'package:PiliPlus/services/ohos_avplayer/ohos_avplayer_controller.dart';
import 'package:flutter/material.dart';

/// Renders the native HarmonyOS `AVPlayer` output via Flutter's official
/// `TextureRegistry` (`Texture(textureId: id)`), completely avoiding HCPP
/// `PlatformView` and overlay surface composition.
class OhosAvPlayerSurface extends StatelessWidget {
  const OhosAvPlayerSurface({
    super.key,
    required this.controller,
    required this.maxWidth,
    required this.maxHeight,
    required this.videoFit,
    this.flipX = false,
    this.flipY = false,
    this.rotateAngle = 0,
    this.alignment = Alignment.center,
    this.fill = Colors.black,
  });

  final OhosAvPlayerController controller;
  final double maxWidth;
  final double maxHeight;
  final VideoFitType videoFit;
  final bool flipX;
  final bool flipY;
  final int rotateAngle;
  final Alignment alignment;
  final Color fill;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: maxWidth,
      height: maxHeight,
      color: fill,
      child: ValueListenableBuilder<int?>(
        valueListenable: controller.textureIdNotifier,
        builder: (BuildContext context, int? textureId, Widget? _) {
          if (textureId == null || textureId < 0) {
            return const SizedBox.shrink();
          }
          return ValueListenableBuilder<Size>(
            valueListenable: controller.videoSizeNotifier,
            builder: (BuildContext context, Size videoSize, Widget? _) {
              final Size textureSize = computeOhosAvPlayerTextureSize(
                videoSize: videoSize,
                maxWidth: maxWidth,
                maxHeight: maxHeight,
                videoFit: videoFit,
              );
              Widget video = SizedBox(
                width: textureSize.width,
                height: textureSize.height,
                child: Texture(
                  textureId: textureId,
                  filterQuality: FilterQuality.low,
                ),
              );
              if (rotateAngle != 0) {
                video = Transform.rotate(
                  angle: rotateAngle * math.pi / 180.0,
                  child: video,
                );
              }
              if (flipX || flipY) {
                video = Transform.flip(
                  flipX: flipX,
                  flipY: flipY,
                  child: video,
                );
              }
              return ClipRect(
                child: FittedBox(
                  fit: videoFit.boxFit,
                  alignment: alignment,
                  child: video,
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// Computes the intrinsic logical box size passed to `FittedBox` + `Texture`
/// so aspect-ratio overrides (`ratio_16x9`, `ratio_4x3`) and native video
/// dimensions scale/crop cleanly under all [VideoFitType] modes.
Size computeOhosAvPlayerTextureSize({
  required Size videoSize,
  required double maxWidth,
  required double maxHeight,
  required VideoFitType videoFit,
}) {
  if (maxWidth <= 0 || maxHeight <= 0) {
    return const Size(16, 9);
  }
  final double? forcedAr = videoFit.aspectRatio;
  if (forcedAr != null && forcedAr > 0) {
    return Size(forcedAr * 1000.0, 1000.0);
  }
  if (videoFit == VideoFitType.fill || videoFit.boxFit == BoxFit.fill) {
    return Size(maxWidth, maxHeight);
  }
  if (videoSize.width > 0 && videoSize.height > 0) {
    return videoSize;
  }
  return Size(maxWidth, maxHeight);
}
