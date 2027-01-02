import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:flutter/foundation.dart' show clampDouble;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:media_kit_video/media_kit_video.dart'
    show SubtitleViewConfiguration;

@immutable
class WebVttCue {
  const WebVttCue({
    required this.startMs,
    required this.endMs,
    required this.text,
  });

  final int startMs;
  final int endMs;
  final String text;
}

final RegExp _vttTimingLineRegExp = RegExp(
  r'^\s*((?:\d{1,2}:)?\d{2}:\d{2}[.,]\d{1,3})\s*-->\s*((?:\d{1,2}:)?\d{2}:\d{2}[.,]\d{1,3})(?:\s+.*)?$',
);
final RegExp _vttTagRegExp = RegExp(r'<[^>]+>');

int? parseWebVttTimestampMs(String raw) {
  final String trimmed = raw.trim().replaceAll(',', '.');
  final List<String> parts = trimmed.split(':');
  if (parts.length != 2 && parts.length != 3) return null;

  int hours = 0;
  int minutes;
  String secPart;
  if (parts.length == 3) {
    final int? h = int.tryParse(parts[0]);
    final int? m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || m < 0) return null;
    hours = h;
    minutes = m;
    secPart = parts[2];
  } else {
    final int? m = int.tryParse(parts[0]);
    if (m == null || m < 0) return null;
    minutes = m;
    secPart = parts[1];
  }

  final List<String> secSplit = secPart.split('.');
  if (secSplit.length != 2) return null;
  final int? seconds = int.tryParse(secSplit[0]);
  final String msRaw = secSplit[1];
  final int? msParsed = int.tryParse(msRaw);
  if (seconds == null || msParsed == null || seconds < 0 || msParsed < 0) {
    return null;
  }
  final int ms = switch (msRaw.length) {
    1 => msParsed * 100,
    2 => msParsed * 10,
    _ => int.parse(msRaw.substring(0, 3)),
  };
  return ((hours * 3600 + minutes * 60 + seconds) * 1000) + ms;
}

String sanitizeWebVttCueText(String raw) {
  String cleaned = raw.replaceAll(_vttTagRegExp, '');
  if (cleaned.contains('&')) {
    cleaned = cleaned
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&nbsp;', ' ');
  }
  return cleaned.trim();
}

/// Parses a WebVTT subtitle string into a start-time-sorted list of [WebVttCue]s.
List<WebVttCue> parseWebVtt(String content) {
  if (content.isEmpty) return const <WebVttCue>[];
  final String normalized = content
      .replaceFirst('\uFEFF', '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');
  final List<String> lines = normalized.split('\n');
  final List<WebVttCue> cues = <WebVttCue>[];

  int i = 0;
  bool sorted = true;
  int prevStart = -1;

  while (i < lines.length) {
    final String line = lines[i];
    final RegExpMatch? match = _vttTimingLineRegExp.firstMatch(line);
    if (match == null) {
      i++;
      continue;
    }

    final int? startMs = parseWebVttTimestampMs(match.group(1)!);
    final int? endMs = parseWebVttTimestampMs(match.group(2)!);
    i++;

    final List<String> textLines = <String>[];
    while (i < lines.length && lines[i].trim().isNotEmpty) {
      final String cleaned = sanitizeWebVttCueText(lines[i]);
      if (cleaned.isNotEmpty) {
        textLines.add(cleaned);
      }
      i++;
    }

    if (startMs != null &&
        endMs != null &&
        endMs > startMs &&
        textLines.isNotEmpty) {
      if (startMs < prevStart) {
        sorted = false;
      }
      prevStart = startMs;
      cues.add(
        WebVttCue(
          startMs: startMs,
          endMs: endMs,
          text: textLines.join('\n'),
        ),
      );
    }
  }

  if (!sorted && cues.length > 1) {
    cues.sort((WebVttCue a, WebVttCue b) => a.startMs.compareTo(b.startMs));
  }
  return cues;
}

/// Binary-searches [cues] (sorted by [WebVttCue.startMs]) for all cues active at
/// [positionMs], joining overlapping cues with a newline.
String findActiveWebVttText(List<WebVttCue> cues, int positionMs) {
  if (cues.isEmpty || positionMs < 0) return '';

  // Upper bound: first index where startMs > positionMs.
  int lo = 0;
  int hi = cues.length;
  while (lo < hi) {
    final int mid = (lo + hi) >> 1;
    if (cues[mid].startMs <= positionMs) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  if (lo == 0) return '';

  // Scan backwards from the last cue with startMs <= positionMs to collect any
  // overlapping active cues while bounding the lookback window.
  String? single;
  List<String>? multi;
  for (int idx = lo - 1; idx >= 0; idx--) {
    final WebVttCue cue = cues[idx];
    if (cue.endMs > positionMs) {
      if (single == null) {
        single = cue.text;
      } else {
        multi ??= <String>[single];
        multi.add(cue.text);
      }
    } else if (positionMs - cue.startMs > 30000) {
      break;
    }
  }
  if (multi != null) {
    return multi.reversed.join('\n');
  }
  return single ?? '';
}

/// Pure Dart WebVTT subtitle overlay rendered inside `PLVideoPlayer` for both
/// HarmonyOS native `AVPlayer` and `media_kit`, avoiding engine switches when
/// toggling Bilibili CC subtitles.
class OhosWebVttSubtitleOverlay extends StatefulWidget {
  const OhosWebVttSubtitleOverlay({
    super.key,
    required this.controller,
  });

  final PlPlayerController controller;

  @override
  State<OhosWebVttSubtitleOverlay> createState() =>
      _OhosWebVttSubtitleOverlayState();
}

class _OhosWebVttSubtitleOverlayState extends State<OhosWebVttSubtitleOverlay> {
  String _activeText = '';
  double? _dragPaddingBottom;
  Worker? _cuesWorker;

  @override
  void initState() {
    super.initState();
    widget.controller.addPositionListener(_onPosition);
    _cuesWorker = ever<List<WebVttCue>>(
      widget.controller.webVttCues,
      (_) => _syncCurrentCue(),
    );
    _syncCurrentCue();
  }

  @override
  void didUpdateWidget(covariant OhosWebVttSubtitleOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removePositionListener(_onPosition);
      _cuesWorker?.dispose();
      widget.controller.addPositionListener(_onPosition);
      _cuesWorker = ever<List<WebVttCue>>(
        widget.controller.webVttCues,
        (_) => _syncCurrentCue(),
      );
      _syncCurrentCue();
    }
  }

  @override
  void dispose() {
    widget.controller.removePositionListener(_onPosition);
    _cuesWorker?.dispose();
    super.dispose();
  }

  void _onPosition(Duration position) {
    _updateForMs(position.inMilliseconds);
  }

  void _syncCurrentCue() {
    _updateForMs(widget.controller.positionInMilliseconds);
  }

  void _updateForMs(int positionMs) {
    final List<WebVttCue> cues = widget.controller.webVttCues;
    final String next = findActiveWebVttText(cues, positionMs);
    if (next != _activeText && mounted) {
      setState(() {
        _activeText = next;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_activeText.isEmpty) {
      return const SizedBox.shrink();
    }
    return Obx(() {
      final SubtitleViewConfiguration config =
          widget.controller.subtitleConfig.value;
      final EdgeInsets basePadding = config.padding;
      final EdgeInsets effectivePadding = _dragPaddingBottom != null
          ? basePadding.copyWith(bottom: _dragPaddingBottom)
          : basePadding;
      final TextScaler textScaler =
          config.textScaler ?? TextScaler.noScaling;

      Widget line(TextStyle style) => Text(
        _activeText,
        style: style,
        textAlign: config.textAlign,
        textScaler: textScaler,
      );

      final TextStyle? strokeStyle = config.strokeStyle;
      final Widget subtitleBody = strokeStyle != null
          ? Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                line(strokeStyle),
                line(config.style),
              ],
            )
          : line(config.style);

      return AnimatedContainer(
        margin: effectivePadding,
        duration: const Duration(milliseconds: 100),
        alignment: Alignment.bottomCenter,
        child: widget.controller.enableDragSubtitle
            ? GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragUpdate: (DragUpdateDetails details) {
                  final double currentBottom =
                      _dragPaddingBottom ?? basePadding.bottom;
                  final double nextBottom = clampDouble(
                    currentBottom - details.delta.dy,
                    0,
                    200,
                  );
                  setState(() {
                    _dragPaddingBottom = nextBottom;
                  });
                },
                onVerticalDragEnd: (DragEndDetails details) {
                  final double? finalBottom = _dragPaddingBottom;
                  _dragPaddingBottom = null;
                  if (finalBottom != null) {
                    widget.controller.onUpdatePadding(
                      basePadding.copyWith(bottom: finalBottom),
                    );
                  }
                },
                child: subtitleBody,
              )
            : subtitleBody,
      );
    });
  }
}
