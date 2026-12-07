import 'package:PiliPlus/http/constants.dart';

/// 空降助手服务器地址标准化与旧官方域名迁移结果。
typedef SponsorBlockServerMigration = ({String server, bool migrated});

/// 规范化空降助手服务器地址（去除首尾空白及末尾多余斜杠，避免拼接出 `//api/...`）。
String normalizeSponsorBlockServer(String? server) {
  if (server == null) return HttpString.sponsorBlockBaseUrl;
  final trimmed = server.trim().replaceFirst(RegExp(r'/+$'), '');
  return trimmed.isEmpty ? HttpString.sponsorBlockBaseUrl : trimmed;
}

/// 判断 [server] 是否为已停服的旧官方域名（`bsbsb.top` / `www.bsbsb.top`，含 `http`/`https` 与尾部斜杠变体）。
bool isLegacySponsorBlockServer(String? server) {
  if (server == null) return false;
  final trimmed = server.trim().replaceFirst(RegExp(r'/+$'), '');
  if (trimmed.isEmpty) return false;

  final lower = trimmed.toLowerCase();
  if (lower == 'bsbsb.top' || lower == 'www.bsbsb.top') {
    return true;
  }

  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty) return false;
  final host = uri.host.toLowerCase();
  return host == 'bsbsb.top' || host == 'www.bsbsb.top';
}

/// 将旧官方域名配置平滑迁移至社区版默认地址 [HttpString.sponsorBlockBaseUrl]；
/// 用户手动填写的自定义/自建服务器地址保持原样不被覆盖。
SponsorBlockServerMigration migrateSponsorBlockServer(String? stored) {
  if (stored == null || stored.trim().isEmpty) {
    return (server: HttpString.sponsorBlockBaseUrl, migrated: false);
  }
  if (isLegacySponsorBlockServer(stored)) {
    return (server: HttpString.sponsorBlockBaseUrl, migrated: true);
  }
  return (server: stored, migrated: false);
}
