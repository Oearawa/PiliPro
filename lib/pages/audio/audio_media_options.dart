import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/utils/video_utils.dart';

/// 鸿蒙 media_kit 默认的重连参数，设置 `stream-lavf-o` 时一并保留以免覆盖。
const String kOhosStreamLavfReconnectOptions =
    'reconnect_streamed=1,reconnect_delay_max=7,'
    'reconnect_max_retries=5,reconnect_delay_total_max=30';

/// Akamai 拒绝开放式 Range 请求（`bytes=0-` 返回 403），需限制单次请求为 4 MiB 有界 Range。
const String kAkamaiRequestSizeOption = 'request_size=4194304';

/// 判断传入的音频直链是否非空有效。
bool hasValidAudioUrl(String? url) => url != null && url.trim().isNotEmpty;

/// 规范化听视频 HTTP 请求头：确保 `referer` 末尾带 `/` 与 B 站 / Akamai CDN 校验一致。
Map<String, String> buildAudioMediaHeaders({
  required String ua,
  String? referer,
}) {
  final String effectiveReferer = (referer == null || referer.isEmpty)
      ? '${HttpString.baseUrl}/'
      : (referer.endsWith('/') ? referer : '$referer/');
  return <String, String>{
    'user-agent': ua,
    'referer': effectiveReferer,
  };
}

/// 构造听视频 `Media.extras`：
/// - Akamai 音频节点启用 4 MiB 有界分段拉流（`request_size=4194304`），解决 403 无法加载；
/// - 切回非 Akamai 节点时显式重置 `stream-lavf-o`，避免上一首残留。
Map<String, String> buildAudioMediaExtras(
  String url, {
  Map<String, String>? baseExtras,
  required bool isHarmony,
}) {
  final Map<String, String> extras = <String, String>{
    ...?baseExtras,
  };
  final String baseReconnect = isHarmony
      ? kOhosStreamLavfReconnectOptions
      : 'reconnect=1';
  if (VideoUtils.isAkamaiUrl(url)) {
    extras['stream-lavf-o'] = '$baseReconnect,$kAkamaiRequestSizeOption';
  } else {
    extras['stream-lavf-o'] = baseReconnect;
  }
  return extras;
}

/// 按首选 CDN + 原始备用地址构建去重候选音频 URL 列表，供起播失败时自动切换备用节点。
List<String> buildAudioCandidateUrls(
  Iterable<String> playUrls, {
  bool isAudio = true,
  CDNService? defaultCDNService,
}) {
  final List<String> raw = playUrls
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  if (raw.isEmpty) return const <String>[];

  final List<String> result = <String>[];
  void addIfAbsent(String url) {
    if (url.isNotEmpty && !result.contains(url)) {
      result.add(url);
    }
  }

  addIfAbsent(
    VideoUtils.getCdnUrl(
      raw,
      defaultCDNService: defaultCDNService,
      isAudio: isAudio,
    ),
  );
  for (final String url in raw) {
    addIfAbsent(
      VideoUtils.getCdnUrl(
        [url],
        defaultCDNService: CDNService.backupUrl,
        isAudio: isAudio,
      ),
    );
  }
  return result;
}

/// 判断 mpv 在尚未起播（`duration == 0`）阶段上报的错误是否属于致命加载失败。
bool isAudioLoadFatalError(String message) {
  final lower = message.toLowerCase();
  return lower.contains('failed to open') ||
      lower.contains('http error') ||
      lower.contains('403') ||
      lower.contains('404') ||
      lower.contains('tcp:') ||
      lower.contains('tls') ||
      lower.contains('timed out') ||
      lower.contains('loading failed') ||
      lower.contains('error opening');
}
