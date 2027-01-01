import 'package:PiliPlus/http/constants.dart';

/// 空降助手服务器地址标准化与旧官方域名迁移结果。
typedef SponsorBlockServerMigration = ({String server, bool migrated});

/// 官方主站 / 官方备用主站集合（用于判定是否启用社区镜像自动故障转移）。
const Set<String> kOfficialSponsorBlockServers = <String>{
  'https://bsb.prts.cc',
  'https://bsb.mugendaimewtype.com',
};

/// 内置社区镜像回退列表（源自 `nkbe.top/bilisponsorblock/servers.v4.json` 与
/// `BilibiliSponsorBlock/server_list`，按国内/亚太实测可达性优先排序）。
///
/// 仅用于只读接口（拉取片段、查询绑定视频、健康检查）在官方服务器不可达时的自动回退；
/// 提交、投票、跳过统计与用户信息始终只发往官方服务器。
const List<String> kDefaultSponsorBlockMirrors = <String>[
  'https://eo.bsb.9612306.xyz',
  'https://bsb.0doo.dev',
  'https://bsb.nekoha149.dpdns.org',
  'https://mirror.yqu.moe',
  'https://bsb.rhinelab.top',
  'https://bsb.mugendaimewtype.com',
  'https://bsb.9612306.xyz',
  'https://bsb.958008.xyz',
  'https://bsb.wufeng.site',
  'https://bsb.tongle.dev',
  'https://bsb.yqu.moe',
];

final RegExp _numericUptimePattern = RegExp(r'^\d+(?:\.\d+)?$');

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

/// 判断 [server] 是否属于官方服务器（官方服务器不可达时自动启用社区镜像故障转移；
/// 用户手动填写的私有自建服务器则保持直连不被外部镜像覆盖）。
bool isOfficialSponsorBlockServer(String? server) {
  final normalized = normalizeSponsorBlockServer(server).toLowerCase();
  return kOfficialSponsorBlockServers.contains(normalized);
}

/// 校验 `/api/status/uptime` 返回值是否有效。
///
/// 社区版服务端（`bsb.prts.cc`）当前返回 `Content-Type: application/json`，
/// Dio 会把纯数字响应体直接解析为 `num`（`double`/`int`），而部分旧节点或镜像
/// 返回 `text/plain`/`text/html` 字符串，这里同时兼容两者。
bool isValidSponsorBlockUptimeData(dynamic data) {
  if (data is num) {
    return data.isFinite && data >= 0;
  }
  if (data is String) {
    final trimmed = data.trim();
    return trimmed.isNotEmpty && _numericUptimePattern.hasMatch(trimmed);
  }
  return false;
}

/// 校验 `/api/ready` 健康检查响应是否有效。
bool isValidSponsorBlockReadyResponse(int? statusCode, dynamic data) {
  if (statusCode != 200) return false;
  if (data == null || data is Map || isValidSponsorBlockUptimeData(data)) {
    return true;
  }
  if (data is String) {
    final trimmed = data.trim().toUpperCase();
    return trimmed.isEmpty || trimmed == 'OK';
  }
  return false;
}

/// 判断该 HTTP 状态码是否表示节点连接失败 / 服务不可用，应触发镜像回退。
///
/// 注意：`200` 与 `404`（未找到片段）均代表节点正常响应，绝不触发镜像轮询。
bool shouldFailoverSponsorBlockStatus(int? statusCode) {
  if (statusCode == null || statusCode <= 0) return true;
  return statusCode >= 500 || statusCode == 408 || statusCode == 429;
}

/// 解析 `servers.v4.json` 社区节点清单，合并内置高可用镜像并去重。
///
/// 过滤非法 scheme，将 `IPv4`/`All` 节点排在仅 `IPv6` 节点之前，并剔除 [primaryServer] 自身。
List<String> parseSponsorBlockServerCatalog(
  dynamic json, {
  String primaryServer = HttpString.sponsorBlockBaseUrl,
}) {
  final String normalizedPrimary = normalizeSponsorBlockServer(
    primaryServer,
  ).toLowerCase();
  final List<String> preferred = <String>[];
  final List<String> ipv6Only = <String>[];
  final Set<String> seen = <String>{normalizedPrimary};

  void addCandidate(String rawUrl, {bool isIpv6Only = false}) {
    final String normalized = normalizeSponsorBlockServer(rawUrl);
    final Uri? uri = Uri.tryParse(normalized);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      return;
    }
    final String key = normalized.toLowerCase();
    if (!seen.add(key)) return;
    if (isIpv6Only) {
      ipv6Only.add(normalized);
    } else {
      preferred.add(normalized);
    }
  }

  // 内置已验证快速节点保持在最前，防止远端清单把超时节点排到首位拖慢回退。
  for (final String url in kDefaultSponsorBlockMirrors) {
    addCandidate(url);
  }

  if (json is Map && json['servers'] is List) {
    for (final dynamic item in json['servers'] as List) {
      if (item is! Map) continue;
      final dynamic rawUrl = item['url'];
      if (rawUrl is! String || rawUrl.trim().isEmpty) continue;
      final String ipStack = (item['ipStack'] ?? '').toString().toLowerCase();
      addCandidate(rawUrl, isIpv6Only: ipStack == 'ipv6');
    }
  }

  return <String>[...preferred, ...ipv6Only];
}

/// 空降助手只读请求的「官方优先 + 社区镜像自动故障转移」路由器。
///
/// - 默认优先使用官方服务器；
/// - 官方不可达时进入冷却期并自动切换到首个可用社区镜像，后续只读请求直连活跃镜像；
/// - 冷却期结束后自动重新探测官方服务器，恢复即切回官方；
/// - 写操作（提交、投票）、跳过统计与用户信息**不经过本路由器**，始终只发往官方服务器。
class SponsorBlockServerRouter {
  SponsorBlockServerRouter({
    List<String> mirrors = kDefaultSponsorBlockMirrors,
    DateTime Function()? now,
    this.primaryCooldown = const Duration(minutes: 5),
    this.mirrorCooldown = const Duration(minutes: 3),
  }) : _mirrors = List<String>.of(mirrors),
       _now = now ?? DateTime.now;

  final DateTime Function() _now;
  final Duration primaryCooldown;
  final Duration mirrorCooldown;

  List<String> _mirrors;
  final Map<String, DateTime> _cooldownUntil = <String, DateTime>{};
  String? _activeMirror;

  List<String> get mirrors => List<String>.unmodifiable(_mirrors);

  bool _isInCooldown(String server) {
    final DateTime? until = _cooldownUntil[server.toLowerCase()];
    if (until == null) return false;
    if (!_now().isBefore(until)) {
      _cooldownUntil.remove(server.toLowerCase());
      return false;
    }
    return true;
  }

  /// 当前是否正处于自动切换至社区镜像的只读回退状态。
  String? activeReadMirrorFor(String primaryServer) {
    final String primary = normalizeSponsorBlockServer(primaryServer);
    if (!isOfficialSponsorBlockServer(primary)) return null;
    if (!_isInCooldown(primary)) return null;
    final String? mirror = _activeMirror;
    if (mirror == null || _isInCooldown(mirror)) return null;
    return mirror;
  }

  /// 返回本次只读请求应依次尝试的服务器列表。
  List<String> candidatesForRead(String primaryServer) {
    final String primary = normalizeSponsorBlockServer(primaryServer);
    if (!isOfficialSponsorBlockServer(primary)) {
      return <String>[primary];
    }

    final List<String> result = <String>[];
    final Set<String> seen = <String>{};
    void addUnique(String url) {
      final String normalized = normalizeSponsorBlockServer(url);
      if (seen.add(normalized.toLowerCase())) {
        result.add(normalized);
      }
    }

    final bool primaryCooled = _isInCooldown(primary);
    if (!primaryCooled) {
      addUnique(primary);
    }

    final String? active = _activeMirror;
    if (active != null && !_isInCooldown(active)) {
      addUnique(active);
    }

    for (final String mirror in _mirrors) {
      if (!_isInCooldown(mirror)) {
        addUnique(mirror);
      }
    }

    // 所有节点都在冷却期时仍兜底返回主站与全部镜像，避免网络恢复后完全无法重试。
    if (primaryCooled) {
      addUnique(primary);
    }
    for (final String mirror in _mirrors) {
      addUnique(mirror);
    }

    return result;
  }

  /// 记录某节点请求成功：官方成功即清除回退态，镜像成功则记住为当前活跃镜像。
  void markSuccess(String server, {required String primaryServer}) {
    final String normalizedServer = normalizeSponsorBlockServer(server);
    final String normalizedPrimary = normalizeSponsorBlockServer(primaryServer);
    _cooldownUntil.remove(normalizedServer.toLowerCase());
    if (normalizedServer.toLowerCase() == normalizedPrimary.toLowerCase()) {
      _activeMirror = null;
    } else {
      _activeMirror = normalizedServer;
    }
  }

  /// 记录某节点连接失败或不可用，将其置入短暂冷却期。
  void markFailure(String server, {required String primaryServer}) {
    final String normalizedServer = normalizeSponsorBlockServer(server);
    final String normalizedPrimary = normalizeSponsorBlockServer(primaryServer);
    final bool isPrimary =
        normalizedServer.toLowerCase() == normalizedPrimary.toLowerCase();
    _cooldownUntil[normalizedServer.toLowerCase()] = _now().add(
      isPrimary ? primaryCooldown : mirrorCooldown,
    );
    if (!isPrimary &&
        _activeMirror?.toLowerCase() == normalizedServer.toLowerCase()) {
      _activeMirror = null;
    }
  }

  /// 更新动态拉取到的社区镜像列表。
  void updateMirrors(List<String> mirrors) {
    if (mirrors.isEmpty) return;
    _mirrors = List<String>.of(mirrors);
  }

  /// 清空冷却记录与当前镜像状态（手动刷新状态或修改/重置服务器地址时调用）。
  void reset() {
    _cooldownUntil.clear();
    _activeMirror = null;
  }
}
