import 'package:PiliPlus/models/common/video/base_quality.dart';
import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/models/common/video/video_decode_type.dart';
import 'package:PiliPlus/models/video/play/url.dart'
    show AudioItem, VideoItem, FormatItem;
import 'package:PiliPlus/models_new/live/live_room_play_info/codec.dart';
import 'package:PiliPlus/utils/extension/iterable_ext.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter/foundation.dart' show kDebugMode, debugPrint;

abstract final class VideoUtils {
  static CDNService cdnService = Pref.defaultCDNService;
  static String? liveCdnUrl = Pref.liveCdnUrl;
  static bool disableAudioCDN = Pref.disableAudioCDN;

  static const _proxyTf = 'proxy-tf-all-ws.bilivideo.com';

  static final _mirrorRegex = RegExp(
    r'^https?://(?:upos-\w+-(?!302)\w+|(?:upos|proxy)-tf-[^/]+)\.(?:bilivideo|akamaized)\.(?:com|net)(?::\d{1,5})?/upgcxcode',
  );

  static final _mCdnTfRegex = RegExp(
    r'^https?://(?:(?:(?:\d{1,3}\.){3}\d{1,3}|[^/]+\.mcdn\.bilivideo\.(?:com|cn|net))(?:\:\d{1,5})?/v\d/resource)',
  );

  static bool isAkamaiUrl(String url) =>
      Uri.tryParse(url)?.host == CDNService.akamai.host;

  /// Akamai 节点拒绝开放式 Range 请求（如 bytes=0- 或不带 Range 返回 403），
  /// 需要让 FFmpeg 使用有界分段请求；该选项对同一条目所有轨道生效，
  /// 因此仅在实际使用的轨道全部为 Akamai 地址时启用。
  static bool needsAkamaiBoundedRange(
    String videoSource,
    String? audioSource, {
    bool onlyAudio = false,
  }) {
    final useAudioOnly =
        onlyAudio && audioSource != null && audioSource.isNotEmpty;
    final video = useAudioOnly ? audioSource : videoSource;
    final audio = useAudioOnly ? null : audioSource;
    if (!isAkamaiUrl(video)) return false;
    return audio == null || audio.isEmpty || isAkamaiUrl(audio);
  }

  static String getCdnUrl(
    Iterable<String> urls, {
    CDNService? defaultCDNService,
    bool isAudio = false,
  }) {
    defaultCDNService ??= cdnService;

    if (defaultCDNService == CDNService.baseUrl) {
      return urls.first;
    }

    if (defaultCDNService == CDNService.akamai &&
        !(isAudio && disableAudioCDN)) {
      // Akamai URLs have their own signature (e.g. hdnts). Replacing another
      // CDN's host preserves the wrong signature and results in HTTP 403.
      // Keep the API-provided URL intact, including its encoded query string.
      return urls.firstWhere(
        (url) => Uri.tryParse(url)?.host == CDNService.akamai.host,
        orElse: () => urls.first,
      );
    }

    String? mcdnTf;
    String? mcdnUpgcxcode;

    String last = '';
    for (final url in urls) {
      last = url;
      if (_mirrorRegex.hasMatch(url)) {
        final uri = Uri.parse(url);
        if (uri.queryParameters['os'] == 'mcdn') {
          // upos-sz-mirrorcoso1.bilivideo.com os=mcdn
          mcdnUpgcxcode = url;
        } else {
          if (defaultCDNService == CDNService.backupUrl ||
              (isAudio && disableAudioCDN)) {
            // Keep the signed host, but normalize an explicit port
            // (e.g. :4483) to 443.
            return uri.hasPort ? uri.replace(port: 443).toString() : url;
          }
          return uri
              .replace(host: defaultCDNService.host, port: 443)
              .toString();
        }
      }

      if (_mCdnTfRegex.hasMatch(url)) {
        mcdnTf = url;
        continue;
      }

      // upos-\w*-302.* & bcache & mcdn host but upgcxcode path
      if (url.contains('/upgcxcode/')) {
        mcdnUpgcxcode = url;
        continue;
      }

      // may be deprecated
      if (url.contains('szbdyd.com')) {
        final uri = Uri.parse(url);
        final hostname =
            uri.queryParameters['xy_usource'] ?? defaultCDNService.host;
        return uri
            .replace(scheme: 'https', host: hostname, port: 443)
            .toString();
      }

      if (kDebugMode) {
        debugPrint('unknown cdn type: $url');
      }
    }

    return mcdnUpgcxcode == null
        ? mcdnTf == null
              ? last
              : Uri(
                  scheme: 'https',
                  host: _proxyTf,
                  queryParameters: {'url': mcdnTf},
                ).toString()
        : Uri.parse(mcdnUpgcxcode)
              .replace(
                host: defaultCDNService.host ?? CDNService.ali.host,
                port: 443,
              )
              .toString();
  }

  static String getLiveCdnUrl(CodecItem e, {int index = 0}) {
    final urlInfo = e.urlInfo.getOrFirst(index);
    return (liveCdnUrl ?? urlInfo.host) + e.baseUrl + urlInfo.extra;
  }

  static VideoDecodeFormatType selectCodec(
    Iterable<String> codecs,
    List<VideoDecodeFormatType> preferCodecs,
  ) {
    if (preferCodecs.isNotEmpty) {
      int bestIndex = preferCodecs.length;
      for (final e in codecs) {
        for (int i = 0; i < bestIndex; i++) {
          if (preferCodecs[i].codes.any(e.startsWith)) {
            bestIndex = i;
            if (bestIndex == 0) {
              return preferCodecs[0];
            }
            break;
          }
        }
      }
      if (bestIndex < preferCodecs.length) {
        return preferCodecs[bestIndex];
      }
    }
    return VideoDecodeFormatType.fromString(codecs.first);
  }

  static bool isDolbyVisionStream(int? quality, [String? codecs]) {
    if (quality == VideoQuality.dolbyVision.code) {
      return true;
    }
    if (codecs == null || codecs.isEmpty) {
      return false;
    }
    final lower = codecs.toLowerCase();
    return lower.startsWith('dvh1') || lower.startsWith('dvhe');
  }

  static bool isDolbyVisionFormat(
    FormatItem format,
    Iterable<VideoItem> videoList,
  ) {
    if (format.quality == VideoQuality.dolbyVision.code) {
      return true;
    }
    final matching = videoList.where((v) => v.id == format.quality);
    if (matching.isEmpty) {
      return false;
    }
    return matching.every((v) => isDolbyVisionStream(v.id, v.codecs));
  }

  static List<VideoItem> filterNonDolbyVisionVideos(
    List<VideoItem> videoList,
  ) {
    final filtered = videoList
        .where((e) => !isDolbyVisionStream(e.id, e.codecs))
        .toList();
    return filtered.isNotEmpty ? filtered : videoList;
  }

  static List<int>? filterNonDolbyVisionAcceptQuality(
    List<int>? acceptQuality,
    List<VideoItem> remainingVideos,
  ) {
    if (acceptQuality == null || acceptQuality.isEmpty) {
      return acceptQuality;
    }
    final remainingIds = remainingVideos.map((e) => e.id).toSet();
    final filtered = acceptQuality
        .where(
          (q) =>
              q != VideoQuality.dolbyVision.code && remainingIds.contains(q),
        )
        .toList();
    return filtered.isNotEmpty ? filtered : acceptQuality;
  }

  static int _findAvailableVideoQuality(
    List<VideoItem> videoList,
    List<int>? acceptQuality,
    int preferQuality,
  ) {
    final highestVideoQa = videoList.first.id;
    if (preferQuality >= highestVideoQa) {
      return highestVideoQa;
    }

    if (acceptQuality != null && acceptQuality.isNotEmpty) {
      return acceptQuality.findTargetMedia((e) => e, preferQuality);
    }

    return videoList.findTargetMedia((e) => e.id, preferQuality).quality.code;
  }

  static (
    int targetQuality,
    FormatItem targetFormat,
    VideoDecodeFormatType targetDecode,
    VideoItem targetVideo,
  )
  findTargetVideo(
    List<VideoItem> videoList,
    int preferQuality,
    List<int>? acceptQuality,
    List<FormatItem> supportFormats,
    List<VideoDecodeFormatType> preferCodecs, {
    bool skipDolbyVision = false,
  }) {
    assert(videoList.isNotEmpty);

    final effectiveVideoList = skipDolbyVision
        ? filterNonDolbyVisionVideos(videoList)
        : videoList;
    final effectiveAcceptQuality = skipDolbyVision
        ? filterNonDolbyVisionAcceptQuality(acceptQuality, effectiveVideoList)
        : acceptQuality;

    final targetQuality = _findAvailableVideoQuality(
      effectiveVideoList,
      effectiveAcceptQuality,
      preferQuality,
    );

    final targetFormat = supportFormats.firstWhere(
      (e) => e.quality == targetQuality,
      orElse: () => supportFormats.first,
    );

    final targetDecode = VideoUtils.selectCodec(
      targetFormat.codecs!,
      preferCodecs,
    );

    final targetQaVideoList = effectiveVideoList
        .where((e) => e.id == targetQuality)
        .toList();

    final targetVideo = targetQaVideoList.firstWhere(
      (e) => targetDecode.codes.any(e.codecs!.startsWith),
      orElse: () => targetQaVideoList.first,
    );

    return (targetVideo.id, targetFormat, targetDecode, targetVideo);
  }

  static AudioItem findTargetAudio(
    List<AudioItem> audioList,
    int preferQuality,
  ) {
    assert(audioList.isNotEmpty);

    final preferredRank = AudioQuality.fromCode(preferQuality).rank;
    return audioList.findTargetMedia(
      (audio) => AudioQuality.fromCode(audio.id).rank,
      preferredRank,
    );
  }
}
