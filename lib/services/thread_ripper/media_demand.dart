// Media properties used to choose an initial download concurrency.
//
// Bilibili DASH reports `bandwidth` in bits per second. The values are hints,
// not measurements: the feedback controller may move above or below the
// initial rung. This file is pure Dart so the policy is deterministic in tests.

/// The selected DASH video/audio and its playback labels.
class RipperMediaDemand {
  const RipperMediaDemand({
    this.videoBandwidth,
    this.audioBandwidth,
    this.width,
    this.height,
    this.frameRate,
    this.codec,
    this.isHdr = false,
    this.isDolbyVision = false,
  });

  /// DASH video `bandwidth`, bits/s.
  final int? videoBandwidth;

  /// DASH audio `bandwidth`, bits/s. Audio is added to the video demand.
  final int? audioBandwidth;

  final int? width;
  final int? height;
  final double? frameRate;
  final String? codec;
  final bool isHdr;
  final bool isDolbyVision;

  static bool _plausibleBandwidth(int? value) {
    // A few bits/s is a sentinel/placeholder, not a real DASH bitrate. The
    // upper bound also rejects values that were already converted to bytes or
    // accidentally supplied in kbit/s.
    return value != null && value >= 8000 && value <= 2000000000;
  }

  /// Total DASH bitrate in Mbit/s, or null when the video bitrate is unusable.
  ///
  /// A missing audio bitrate does not invalidate the video estimate.
  double? get estimatedDemandMbps {
    if (!_plausibleBandwidth(videoBandwidth)) return null;
    final int audio = _plausibleBandwidth(audioBandwidth) ? audioBandwidth! : 0;
    return (videoBandwidth! + audio) / 1000000.0;
  }

  /// Initial rung on [AutoConcurrency.ladder].
  ///
  /// 4K/8K high-bitrate streams start in the 24-32 band, 1080P streams in
  /// 12-16, and lower tiers at 8. Unknown bandwidth falls back conservatively
  /// to resolution without letting HDR/DV labels alone jump to 4K/8K tiers.
  int suggestedInitialThreads() {
    final int shortEdge =
        (width != null && width! > 0 && height != null && height! > 0)
        ? (width! < height! ? width! : height!)
        : (height ?? 0);
    final double? mbps = estimatedDemandMbps;
    if (mbps != null) {
      if (mbps >= 35 || shortEdge >= 4320) return 32;
      if (mbps >= 12 || shortEdge >= 2160) return 24;
      if (mbps >= 6 || shortEdge >= 1440) return 16;
      if (mbps >= 2.5 || shortEdge >= 1080) return 12;
      return 8;
    }

    if (shortEdge >= 4320) return 32;
    if (shortEdge >= 2160) return 24;
    if (shortEdge >= 1440) return 16;
    if (shortEdge >= 1080) return 12;
    return 8;
  }

  /// Short diagnostic description; never contains signed URLs.
  String describe() {
    final double? mbps = estimatedDemandMbps;
    final String rate = mbps == null
        ? '码率未知'
        : '${mbps.toStringAsFixed(1)} Mbps';
    final String dimensions = width != null && height != null
        ? '${width}x$height'
        : '分辨率未知';
    final String hdr = isDolbyVision
        ? 'Dolby Vision'
        : isHdr
        ? 'HDR'
        : 'SDR';
    return '$rate, $dimensions, $hdr, ${codec ?? 'codec 未知'}';
  }
}
