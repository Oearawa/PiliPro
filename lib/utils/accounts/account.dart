import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/refresh.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/services/logger.dart' show logger;
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/grpc_headers.dart';
import 'package:PiliPlus/utils/id_utils.dart';
import 'package:PiliPlus/utils/login_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart' show Options;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:hive_ce/hive.dart';

sealed class Account {
  Map<String, dynamic>? toJson() => null;

  Future<void>? onChange() => null;

  Set<AccountType> get type => const {};

  bool get activated => false;

  set activated(bool value) => throw UnimplementedError();

  String? get accessKey => throw UnimplementedError();

  DefaultCookieJar get cookieJar => throw UnimplementedError();

  String get csrf => throw UnimplementedError();

  Future<void> delete() => throw UnimplementedError();

  Map<String, String> get headers => throw UnimplementedError();

  Map<String, String> get grpcHeaders => throw UnimplementedError();

  bool get isLogin => throw UnimplementedError();

  int get mid => throw UnimplementedError();

  String? get refresh => throw UnimplementedError();

  set buvid(String value) => throw UnimplementedError();
  String get buvid => throw UnimplementedError();

  int? get _expiresIn => null;
  int? get expiresIn => _expiresIn;

  const Account();
}

@HiveType(typeId: 9)
class LoginAccount extends Account {
  @override
  final bool isLogin = true;
  @override
  @HiveField(0)
  final DefaultCookieJar cookieJar;
  String? _accessKey;
  @override
  @HiveField(1)
  String? get accessKey => _accessKey;
  String? _refresh;
  @override
  @HiveField(2)
  String? get refresh => _refresh;
  @override
  @HiveField(3)
  final Set<AccountType> type;

  late String _buvid = AnonymousAccount()._buvid;
  @override
  @HiveField(4)
  String get buvid => _buvid;
  @override
  set buvid(String value) {
    if (_buvid == value) return;
    _buvid = value;
    grpcHeaders.addAll(GrpcHeaders.newHeaders(this));
    onChange();
  }

  @override
  @HiveField(5)
  int? _expiresIn;

  @override
  bool activated = false;

  @override
  late final int mid = int.parse(_midStr);

  @override
  late final Map<String, String> headers = {
    ...Constants.baseHeaders,
    'x-bili-mid': _midStr,
    'x-bili-aurora-eid': IdUtils.genAuroraEid(mid),
  };

  @override
  late final Map<String, String> grpcHeaders = GrpcHeaders.newHeaders(this);

  @override
  String get csrf => _csrf;
  late String _csrf =
      cookieJar.domainCookies['bilibili.com']!['/']!['bili_jct']!.cookie.value;

  bool _hasDelete = false;

  @override
  Future<void> delete() {
    _hasDelete = true;
    return Future.wait([cookieJar.deleteAll(), _box.delete(_midStr)]);
  }

  @override
  Future<void>? onChange() {
    if (_hasDelete) return null;
    return _box.put(_midStr, this);
  }

  @override
  Map<String, dynamic> toJson() => {
    'cookies': cookieJar.toJson(),
    'accessKey': accessKey,
    'refresh': refresh,
    'buvid': buvid,
    'type': type.map((i) => i.index).toList(),
    'expires_in': ?expiresIn,
  };

  late final String _midStr = cookieJar
      .domainCookies['bilibili.com']!['/']!['DedeUserID']!
      .cookie
      .value;

  late final Box<LoginAccount> _box = Accounts.account;

  LoginAccount({
    required this.cookieJar,
    this._accessKey,
    this._refresh,
    Set<AccountType>? type,
    String? buvid,
    this._expiresIn,
  }) : type = type ?? {} {
    if (buvid != null) _buvid = buvid;
  }

  factory LoginAccount.fromJson(Map json) => LoginAccount(
    cookieJar: BiliCookieJar.fromJson(json['cookies']),
    accessKey: json['accessKey'],
    refresh: json['refresh'],
    type: (json['type'] as Iterable?)
        ?.map((i) => AccountType.values[i])
        .toSet(),
    buvid: json['buvid'],
    expiresIn: json['expires_in'],
  );

  static int get _nowInSeconds => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  Future<void>? _refreshFuture;

  Future<void> refreshTokenIfNeeded([_]) {
    if (_hasDelete) return Future.value();
    return _refreshFuture ??= _doRefreshTokenIfNeeded().whenComplete(
      () => _refreshFuture = null,
    );
  }

  Future<void> _doRefreshTokenIfNeeded() async {
    try {
      if (_hasDelete) return;
      if (_accessKey == null || _accessKey!.isEmpty) return;

      var expiresIn = _expiresIn;
      if (kDebugMode) {
        logger.i('$mid expiresIn: $expiresIn');
      }
      if (expiresIn == null) {
        final oauthInfo = await RefreshHttp.oauthInfo(this);
        if (_hasDelete) return;
        if (oauthInfo case Success(:final response)) {
          final rawExpiresIn = response['expires_in'];
          if (rawExpiresIn is int) {
            _expiresIn = expiresIn = _nowInSeconds + rawExpiresIn;
            await onChange();
          }
        }
      }
      if (_hasDelete || expiresIn == null) return;

      final expiresInDays =
          (expiresIn - _nowInSeconds) / Duration.secondsPerDay;
      if (kDebugMode) {
        logger.i('$mid expiresInDays: $expiresInDays');
      }
      if (expiresInDays < 5) {
        if (_refresh == null || _refresh!.isEmpty) return;

        final refreshToken = await RefreshHttp.refreshToken(this);
        if (_hasDelete) return;

        if (refreshToken case Success(:final response)) {
          if (response['status'] != 0) return;

          final cookieInfo = response['cookie_info'] as Map;
          final cookies = cookieInfo['cookies'] as List;
          final sessdata =
              cookies.firstWhere((e) => e['name'] == 'SESSDATA')['value']
                  as String;

          final confirm = await RefreshHttp.confirmRefresh(
            this,
            session: sessdata,
          );
          if (_hasDelete) return;
          if (confirm.isSuccess) {
            final nowInSeconds = _nowInSeconds;

            final tokenInfo = response['token_info'] as Map;
            final accessKey = tokenInfo['access_token'] as String;
            final refresh = tokenInfo['refresh_token'] as String;
            final expiresInSec = tokenInfo['expires_in'] as int;

            _accessKey = accessKey;
            _refresh = refresh;
            _expiresIn = nowInSeconds + expiresInSec;

            final domainCookies = (cookieJar.domainCookies['bilibili.com'] ??= {
              '/': {},
            })['/']!;

            void onSaveCookie({required String key, required String value}) {
              domainCookies[key] = SerializableCookie(
                Cookie(key, value)..setBiliDomain(),
              );
            }

            onSaveCookie(key: 'SESSDATA', value: sessdata);
            for (final cookie in cookies) {
              final value = cookie['value'];
              if (value is! String) continue;
              switch (cookie['name']) {
                case 'bili_jct':
                  _csrf = value;
                  onSaveCookie(key: 'bili_jct', value: value);
                case 'DedeUserID':
                  onSaveCookie(key: 'DedeUserID', value: value);
                case 'DedeUserID__ckMd5':
                  onSaveCookie(key: 'DedeUserID__ckMd5', value: value);
                case 'sid':
                  onSaveCookie(key: 'sid', value: value);
              }
            }
            onSaveCookie(key: 'b_nut', value: nowInSeconds.toString());

            grpcHeaders.addAll(GrpcHeaders.newHeaders(this));

            await onChange();

            if (!_hasDelete && type.contains(AccountType.main)) {
              await LoginUtils.setWebCookie(this);
            }
          }
        }
      }
    } catch (e, s) {
      if (kDebugMode) {
        logger.e('$mid refreshTokenIfNeeded error', error: e, stackTrace: s);
      }
    }
  }

  @override
  int get hashCode => mid.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is LoginAccount && mid == other.mid);
}

class AnonymousAccount extends Account {
  @override
  final bool isLogin = false;
  @override
  final DefaultCookieJar cookieJar = DefaultCookieJar();
  @override
  final String? accessKey = null;
  @override
  final String? refresh = null;
  @override
  final Set<AccountType> type = {};
  @override
  final int mid = 0;
  @override
  final String csrf = '';
  @override
  final Map<String, String> headers = Constants.baseHeaders;

  @override
  late final Map<String, String> grpcHeaders = GrpcHeaders.newHeaders(this);

  @override
  bool activated = true;

  late String _buvid = Pref.buvid;
  @override
  String get buvid => _buvid;
  @override
  set buvid(String value) {
    if (_buvid == value) return;
    _buvid = value;
    grpcHeaders.addAll(GrpcHeaders.newHeaders(this));
    GStorage.setting.put(SettingBoxKey.buvid, value);
  }

  @override
  Future<void> delete() {
    grpcHeaders['x-bili-fawkes-req-bin'] = GrpcHeaders.fawkes;
    return cookieJar.deleteAll().whenComplete(_getBuvid);
  }

  static final _instance = AnonymousAccount._();

  AnonymousAccount._() {
    _getBuvid();
  }

  Future<void> _getBuvid() async {
    try {
      final res = await Request().get(
        '/x/frontend/finger/spi',
        options: Options(extra: {'account': const NoAccount()}),
      );
      final resData = res.data;
      if (resData['code'] == 0) {
        final data = resData['data'];
        final String b3 = data['b_3'];
        final String b4 = data['b_4'];
        final bnut = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
        (cookieJar.domainCookies['bilibili.com'] ??= {
            '/': {},
          })['/']!
          ..['buvid3'] = SerializableCookie(
            Cookie('buvid3', b3)..setBiliDomain(),
          )
          ..['b_nut'] = SerializableCookie(
            Cookie('b_nut', bnut)..setBiliDomain(),
          )
          ..['buvid4'] = SerializableCookie(
            Cookie('buvid4', b4)..setBiliDomain(),
          );
      } else {
        throw resData;
      }
    } catch (_) {
      cookieJar.setBuvid3();
    }
  }

  factory AnonymousAccount() => _instance;

  @override
  int get hashCode => cookieJar.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AnonymousAccount && cookieJar == other.cookieJar);
}

extension BiliCookie on Cookie {
  void setBiliDomain([String domain = '.bilibili.com']) {
    this.domain = domain;
    httpOnly = false;
    path = '/';
  }
}

extension BiliCookieJar on DefaultCookieJar {
  Map<String, String> toJson() {
    final cookies = domainCookies['bilibili.com']?['/'] ?? const {};
    return {for (final i in cookies.values) i.cookie.name: i.cookie.value};
  }

  List<Cookie> toList() =>
      domainCookies['bilibili.com']?['/']?.entries
          .map((i) => i.value.cookie)
          .toList() ??
      [];

  void setBuvid3() {
    (domainCookies['bilibili.com'] ??= {
      '/': {},
    })['/']!['buvid3'] ??= SerializableCookie(
      Cookie('buvid3', IdUtils.genBuvid3())..setBiliDomain(),
    );
  }

  static DefaultCookieJar fromJson(Map json) =>
      DefaultCookieJar(ignoreExpires: true)
        ..domainCookies['bilibili.com'] = {
          '/': {
            for (final i in json.entries)
              i.key: SerializableCookie(
                Cookie(i.key, i.value)..setBiliDomain(),
              ),
          },
        };

  static DefaultCookieJar fromList(List cookies) =>
      DefaultCookieJar(ignoreExpires: true)
        ..domainCookies['bilibili.com'] = {
          '/': {
            for (final i in cookies)
              i['name']!: SerializableCookie(
                Cookie(i['name']!, i['value']!)..setBiliDomain(),
              ),
          },
        };
}

final class NoAccount extends Account {
  const NoAccount();
}
