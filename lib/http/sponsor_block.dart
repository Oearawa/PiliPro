import 'dart:async' show unawaited;
import 'dart:convert';

import 'package:PiliPlus/build_config.dart';
import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/sponsor_block_api.dart';
import 'package:PiliPlus/models/common/sponsor_block/post_segment_model.dart';
import 'package:PiliPlus/models/common/sponsor_block/segment_type.dart';
import 'package:PiliPlus/models_new/sponsor_block/segment_item.dart';
import 'package:PiliPlus/models_new/sponsor_block/user_info.dart';
import 'package:PiliPlus/utils/accounts/account.dart' show NoAccount;
import 'package:PiliPlus/utils/sponsor_block_server.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kDebugMode;

/// 空降助手服务器连通性探测结果。
class SponsorBlockServerStatus {
  const SponsorBlockServerStatus({
    required this.officialOnline,
    required this.officialServer,
    this.activeMirror,
  });

  final bool officialOnline;
  final String officialServer;
  final String? activeMirror;

  bool get isAvailable => officialOnline || activeMirror != null;
}

/// https://github.com/BilibiliSponsorBlock/server
abstract final class SponsorBlock {
  static String get blockServer => normalizeSponsorBlockServer(Pref.blockServer);

  static final SponsorBlockServerRouter router = SponsorBlockServerRouter();

  static DateTime? _catalogFetchedAt;
  static Future<void>? _catalogFetchFuture;
  static const Duration _catalogTtl = Duration(hours: 6);

  /// 禁止为任何空降助手官方或社区镜像节点附带 B 站 Cookie/账号凭据。
  static Map<String, Object?> get _noAccountExtra => const {
    'account': NoAccount(),
  };

  static Map<String, String>? get _baseHeaders => kDebugMode
      ? null
      : {
          'origin': Constants.appName,
          'x-ext-version': BuildConfig.versionName,
        };

  static final Options options = Options(
    followRedirects: true,
    // https://github.com/BilibiliSponsorBlock/server
    headers: _baseHeaders,
    extra: _noAccountExtra,
    validateStatus: (status) => true,
  );

  static Options _readOptions({bool fastFailover = false}) => Options(
    followRedirects: true,
    headers: _baseHeaders,
    extra: _noAccountExtra,
    sendTimeout: fastFailover ? const Duration(seconds: 4) : null,
    receiveTimeout: fastFailover ? const Duration(seconds: 5) : null,
    validateStatus: (status) => true,
  );

  static Error getErrMsg(Response res) {
    String statusMessage = switch (res.statusCode) {
      200 => '意料之外的响应',
      400 => '参数错误',
      403 => '被自动审核机制拒绝',
      404 => '未找到数据',
      409 => '重复提交',
      429 => '提交太快（触发速率控制）',
      500 => '服务器无法获取信息',
      -1 => res.data['message'].toString(), // DioException
      _ => res.statusMessage ?? res.statusCode.toString(),
    };
    if (res.statusCode != null && res.statusCode != -1) {
      final data = res.data;
      if (res.statusCode == 200 ||
          (data is String && data.isNotEmpty && data.length < 200)) {
        statusMessage = '$statusMessage：$data';
      }
    }
    return Error(statusMessage, code: res.statusCode);
  }

  static String _apiFor(String server, String endpoint) =>
      '${normalizeSponsorBlockServer(server)}/api/$endpoint';

  /// 仅指向官方/当前主服务器的 API 地址（提交、投票、跳过统计与用户信息专用）。
  static String _officialApi(String endpoint) => _apiFor(blockServer, endpoint);

  static void resetServerRoute() {
    router.reset();
  }

  /// 后台刷新 `servers.v4.json` 社区镜像列表（带 6 小时 TTL，失败静默沿用内置清单）。
  static Future<void> _refreshCatalogIfNeeded({bool force = false}) {
    final DateTime? fetchedAt = _catalogFetchedAt;
    if (!force &&
        fetchedAt != null &&
        DateTime.now().difference(fetchedAt) < _catalogTtl) {
      return Future<void>.value();
    }
    return _catalogFetchFuture ??= () async {
      try {
        final res = await Request().get(
          HttpString.sponsorBlockServerListUrl,
          options: Options(
            followRedirects: true,
            extra: _noAccountExtra,
            sendTimeout: const Duration(seconds: 4),
            receiveTimeout: const Duration(seconds: 4),
            validateStatus: (status) => true,
          ),
        );
        if (res.statusCode == 200) {
          final dynamic payload = res.data is String
              ? jsonDecode(res.data as String)
              : res.data;
          final parsed = parseSponsorBlockServerCatalog(
            payload,
            primaryServer: blockServer,
          );
          if (parsed.isNotEmpty) {
            router.updateMirrors(parsed);
            _catalogFetchedAt = DateTime.now();
          }
        }
      } catch (_) {
        // 拉取失败时保持内置镜像列表，不影响正常请求。
      }
    }().whenComplete(() => _catalogFetchFuture = null);
  }

  /// 只读接口自动故障转移：优先官方服务器，官方不可达时自动切换社区镜像源。
  static Future<Response> _getWithReadFailover(
    String endpoint, {
    Map<String, dynamic>? queryParameters,
    required bool Function(Response res) isAcceptableResponse,
  }) async {
    final String primary = blockServer;
    final List<String> candidates = router.candidatesForRead(primary);
    final bool allowFailover = candidates.length > 1;
    if (allowFailover) {
      unawaited(_refreshCatalogIfNeeded());
    }
    final Options reqOptions = _readOptions(fastFailover: allowFailover);

    Response? lastResponse;
    for (int i = 0; i < candidates.length; i += 1) {
      final String server = candidates[i];
      final res = await Request().get(
        _apiFor(server, endpoint),
        queryParameters: queryParameters,
        options: reqOptions,
      );
      lastResponse = res;

      if (isAcceptableResponse(res)) {
        router.markSuccess(server, primaryServer: primary);
        return res;
      }

      final bool isLast = i == candidates.length - 1;
      final bool isMirror = server.toLowerCase() != primary.toLowerCase();
      // 网络错误、5xx/408/429、或镜像返回非预期 HTML WAF 页均视为该节点不可用并继续切换。
      final bool shouldFailover =
          shouldFailoverSponsorBlockStatus(res.statusCode) ||
          (isMirror && res.statusCode == 403) ||
          (res.statusCode == 200);
      if (allowFailover && shouldFailover) {
        router.markFailure(server, primaryServer: primary);
        if (!isLast) continue;
      }
      return res;
    }

    return lastResponse!;
  }

  static Future<LoadingState<List<SegmentItemModel>>> getSkipSegments({
    required String bvid,
    required int cid,
  }) async {
    final res = await _getWithReadFailover(
      SponsorBlockApi.skipSegments,
      queryParameters: {
        'videoID': bvid,
        'cid': cid,
      },
      isAcceptableResponse: (r) =>
          (r.statusCode == 200 && r.data is List) || r.statusCode == 404,
    );

    if (res.statusCode == 200) {
      if (res.data case final List list) {
        return Success(list.map((i) => SegmentItemModel.fromJson(i)).toList());
      }
    }
    return getErrMsg(res);
  }

  /// 投票：始终只发往官方/主服务器，严禁发往社区镜像。
  static Future<LoadingState<void>> voteOnSponsorTime({
    required String uuid,
    int? type,
    SegmentType? category,
  }) async {
    assert((type == null) != (category == null));
    final res = await Request().post(
      _officialApi(SponsorBlockApi.voteOnSponsorTime),
      queryParameters: {
        'UUID': uuid,
        'type': ?type,
        'category': ?category?.name,
        'userID': Pref.blockUserID,
      },
      options: options,
    );
    return res.statusCode == 200 ? const Success(null) : getErrMsg(res);
  }

  /// 跳过次数统计：始终只发往官方/主服务器，严禁发往社区镜像。
  static Future<LoadingState<void>> viewedVideoSponsorTime(String uuid) async {
    final res = await Request().post(
      _officialApi(SponsorBlockApi.viewedVideoSponsorTime),
      data: {'UUID': uuid},
      options: options,
    );
    return res.statusCode == 200 ? const Success(null) : getErrMsg(res);
  }

  static Future<bool> _probeSingleServer(String server) async {
    final reqOptions = _readOptions(fastFailover: true);
    final uptimeRes = await Request().get(
      _apiFor(server, SponsorBlockApi.uptimeStatus),
      options: reqOptions,
    );
    if (uptimeRes.statusCode == 200 &&
        isValidSponsorBlockUptimeData(uptimeRes.data)) {
      return true;
    }
    if (shouldFailoverSponsorBlockStatus(uptimeRes.statusCode)) {
      return false;
    }
    final readyRes = await Request().get(
      _apiFor(server, SponsorBlockApi.ready),
      options: reqOptions,
    );
    return isValidSponsorBlockReadyResponse(readyRes.statusCode, readyRes.data);
  }

  /// 探测官方服务器与（官方不可达时的）社区镜像状态。
  static Future<SponsorBlockServerStatus> checkServerStatus({
    bool forceRefresh = false,
  }) async {
    final String primary = blockServer;
    if (forceRefresh) {
      router.reset();
    }

    if (await _probeSingleServer(primary)) {
      router.markSuccess(primary, primaryServer: primary);
      return SponsorBlockServerStatus(
        officialOnline: true,
        officialServer: primary,
      );
    }

    if (!isOfficialSponsorBlockServer(primary)) {
      return SponsorBlockServerStatus(
        officialOnline: false,
        officialServer: primary,
      );
    }

    router.markFailure(primary, primaryServer: primary);
    await _refreshCatalogIfNeeded(force: forceRefresh);

    final List<String> candidates = router
        .candidatesForRead(primary)
        .where((s) => s.toLowerCase() != primary.toLowerCase())
        .toList();
    for (final String mirror in candidates) {
      if (await _probeSingleServer(mirror)) {
        router.markSuccess(mirror, primaryServer: primary);
        return SponsorBlockServerStatus(
          officialOnline: false,
          officialServer: primary,
          activeMirror: mirror,
        );
      }
      router.markFailure(mirror, primaryServer: primary);
    }

    return SponsorBlockServerStatus(
      officialOnline: false,
      officialServer: primary,
    );
  }

  static Future<LoadingState<void>> uptimeStatus() async {
    final status = await checkServerStatus();
    if (status.isAvailable) {
      return const Success(null);
    }
    return const Error('服务器无法连接');
  }

  /// 用户信息：始终只发往官方/主服务器，严禁发往社区镜像。
  static Future<LoadingState<UserInfo>> userInfo(
    List<String> query, {
    String? userId,
  }) async {
    final res = await Request().get(
      _officialApi(SponsorBlockApi.userInfo),
      queryParameters: {
        'userID': userId ?? Pref.blockUserID,
        'values': jsonEncode(query),
      },
      options: options,
    );
    if (res.statusCode == 200) {
      return Success(UserInfo.fromJson(res.data));
    }
    return getErrMsg(res);
  }

  /// 提交空降片段：始终只发往官方/主服务器，严禁发往社区镜像。
  static Future<LoadingState<List<SegmentItemModel>>> postSkipSegments({
    required String bvid,
    required int cid,
    required double videoDuration,
    required List<PostSegmentModel> segments,
  }) async {
    final res = await Request().post(
      _officialApi(SponsorBlockApi.skipSegments),
      data: {
        'videoID': bvid,
        'cid': cid.toString(),
        'userID': Pref.blockUserID,
        'userAgent': kDebugMode
            ? Constants.userAgent
            : '${Constants.appName}/${BuildConfig.versionName}',
        'videoDuration': videoDuration,
        'segments': segments
            .map(
              (item) => {
                'segment': [item.segment.first, item.segment.second],
                'category': item.category.name,
                'actionType': item.actionType.name,
              },
            )
            .toList(),
      },
      options: options,
    );

    if (res.statusCode == 200) {
      if (res.data case final List list) {
        return Success(list.map((i) => SegmentItemModel.fromJson(i)).toList());
      }
    }
    return getErrMsg(res);
  }

  /// {
  ///   "bvID": string,     // B站视频BVID
  ///   "cid": string,      // 视频CID
  ///   "ytbID": string,    // YouTube视频ID
  ///   "UUID": string,     // 绑定记录的UUID（不是视频中片段的UUID，是绑定记录本身的UUID）
  ///   "votes": int,       // 绑定记录的投票数
  ///   "locked": int,      // 绑定记录是否锁定
  /// }
  /// TODO: show port video info dialog
  static Future<LoadingState<String>> getPortVideo({
    required String bvid,
    required int cid,
  }) async {
    final res = await _getWithReadFailover(
      SponsorBlockApi.portVideo,
      queryParameters: {
        'videoID': bvid,
        'cid': cid.toString(),
      },
      isAcceptableResponse: (r) =>
          (r.statusCode == 200 && r.data is Map<String, dynamic>) ||
          r.statusCode == 404,
    );

    if (res.statusCode == 200) {
      if (res.data case final Map<String, dynamic> data) {
        if (data['ytbID'] case String ytbId) {
          return Success(ytbId);
        }
      }
    }
    return getErrMsg(res);
  }

  /// 提交绑定视频：始终只发往官方/主服务器，严禁发往社区镜像。
  static Future<LoadingState<String>> postPortVideo({
    required String bvid,
    required int cid,
    required String ytbId,
    required int videoDuration,
  }) async {
    final res = await Request().post(
      _officialApi(SponsorBlockApi.portVideo),
      data: {
        'bvID': bvid,
        'cid': cid.toString(),
        'ytbID': ytbId,
        'userID': Pref.blockUserID,
        'biliDuration': videoDuration,
      },
      options: options,
    );

    if (res.statusCode == 200) {
      if (res.data case final Map<String, dynamic> data) {
        if (data['UUID'] case String uuid) {
          return Success(uuid);
        }
      }
    }
    return getErrMsg(res);
  }
}
