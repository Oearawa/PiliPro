import 'dart:async';
import 'dart:io' show Directory;

import 'package:PiliPlus/http/api.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/refresh.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/accounts/account_adapter.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
// ignore: implementation_imports
import 'package:hive_ce/src/binary/binary_reader_impl.dart';
// ignore: implementation_imports
import 'package:hive_ce/src/binary/binary_writer_impl.dart';

LoginAccount _account({
  String? accessKey = 'access-key',
  String? refresh = 'refresh-token',
  int? expiresIn,
  Set<AccountType>? type,
  String? buvid,
}) => LoginAccount(
  cookieJar: BiliCookieJar.fromJson({
    'DedeUserID': '123',
    'bili_jct': 'csrf',
    'SESSDATA': 'old-sessdata',
  }),
  accessKey: accessKey,
  refresh: refresh,
  expiresIn: expiresIn,
  type: type,
  buvid: buvid,
);

Map<String, dynamic> _refreshResponseData({
  int status = 0,
  String newAccessKey = 'new-access-key',
  String newRefresh = 'new-refresh-token',
  int expiresInSec = 15552000,
  String newSessdata = 'new-sessdata',
  String newCsrf = 'new-csrf',
}) => {
  'status': status,
  'token_info': {
    'access_token': newAccessKey,
    'refresh_token': newRefresh,
    'expires_in': expiresInSec,
  },
  'cookie_info': {
    'cookies': [
      {'name': 'SESSDATA', 'value': newSessdata},
      {'name': 'bili_jct', 'value': newCsrf},
      {'name': 'DedeUserID', 'value': '123'},
      {'name': 'DedeUserID__ckMd5', 'value': 'md5-value'},
      {'name': 'sid', 'value': 'sid-value'},
    ],
  },
};

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('piliplus-account-test-');
    Hive.init(tempDir.path);
    GStorage.regAdapter();
    GStorage.setting = await Hive.openBox('setting');
    await GStorage.setting.put(SettingBoxKey.buvid, 'test-buvid');
    Accounts.account = await Hive.openBox<LoginAccount>('account');
    Request();
  });

  setUp(() async {
    await Accounts.account.clear();
    Request.dio.interceptors.clear();
  });

  tearDownAll(() async {
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  test('pass account', () async {
    final account = _account();
    Request.dio.interceptors.add(_EchoInterceptor());

    final res1 = await RefreshHttp.oauthInfo(account);
    final option1 = res1.data['options'] as RequestOptions;
    expect(option1.extra['account'], account);
    expect(option1.queryParameters['access_key'], account.accessKey);

    final res2 = await RefreshHttp.refreshToken(account);
    final option2 = res2.data['options'] as RequestOptions;
    expect(option2.extra['account'], account);
    expect(option2.queryParameters['access_key'], account.accessKey);
    expect(option2.queryParameters['refresh_token'], account.refresh);

    const session = 'session';
    final res3 = await RefreshHttp.confirmRefresh(account, session: session);
    final option3 = res3.data['data']['options'] as RequestOptions;
    expect(option3.extra['account'], account);
    expect(option3.queryParameters['access_key'], account.accessKey);
    expect(option3.queryParameters['refresh_token'], account.refresh);
    expect(option3.queryParameters['mid'], account.mid);
    expect(option3.queryParameters['session'], session);
  });

  test('legacy 5-field Hive record deserializes safely with null expiresIn', () {
    final cookieJar = BiliCookieJar.fromJson({
      'DedeUserID': '456',
      'bili_jct': 'legacy-csrf',
      'SESSDATA': 'legacy-sessdata',
    });

    final writer = BinaryWriterImpl(Hive)
      ..writeByte(5)
      ..writeByte(0)
      ..write(cookieJar)
      ..writeByte(1)
      ..write('legacy-access-key')
      ..writeByte(2)
      ..write('legacy-refresh-token')
      ..writeByte(3)
      ..write(<AccountType>[AccountType.main, AccountType.heartbeat])
      ..writeByte(4)
      ..write('legacy-buvid');

    final reader = BinaryReaderImpl(writer.toBytes(), Hive);
    final restored = LoginAccountAdapter().read(reader);

    expect(restored.expiresIn, isNull);
    expect(restored.mid, 456);
    expect(restored.csrf, 'legacy-csrf');
    expect(restored.cookieJar.toJson()['SESSDATA'], 'legacy-sessdata');
    expect(restored.accessKey, 'legacy-access-key');
    expect(restored.refresh, 'legacy-refresh-token');
    expect(restored.type, {AccountType.main, AccountType.heartbeat});
    expect(restored.buvid, 'legacy-buvid');
  });

  test(
    'refreshTokenIfNeeded updates tokens, cookies, csrf and grpcHeaders when expiring within 5 days',
    () async {
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final account = _account(
        expiresIn: nowSec + 2 * Duration.secondsPerDay,
      );
      await account.onChange();

      // Force lazy initialization of csrf and grpcHeaders before refresh
      expect(account.csrf, 'csrf');
      expect(
        account.grpcHeaders['authorization'],
        'identify_v1 access-key',
      );

      final calls = <String>[];
      Request.dio.interceptors.add(
        _RouterInterceptor((options) async {
          calls.add(options.path);
          if (options.path == Api.refreshToken) {
            return {
              'code': 0,
              'data': _refreshResponseData(),
            };
          }
          if (options.path == Api.confirmRefresh) {
            expect(options.queryParameters['session'], 'new-sessdata');
            return {'code': 0, 'data': {}};
          }
          throw StateError('Unexpected path: ${options.path}');
        }),
      );

      await account.refreshTokenIfNeeded();

      expect(calls, [Api.refreshToken, Api.confirmRefresh]);
      expect(account.accessKey, 'new-access-key');
      expect(account.refresh, 'new-refresh-token');
      expect(account.expiresIn, greaterThan(nowSec + 15000000));
      expect(account.csrf, 'new-csrf');
      expect(account.cookieJar.toJson()['SESSDATA'], 'new-sessdata');
      expect(account.cookieJar.toJson()['bili_jct'], 'new-csrf');
      expect(account.cookieJar.toJson()['DedeUserID__ckMd5'], 'md5-value');
      expect(account.cookieJar.toJson()['sid'], 'sid-value');
      expect(account.cookieJar.toJson()['b_nut'], isNotNull);
      expect(
        account.grpcHeaders['authorization'],
        'identify_v1 new-access-key',
      );
    },
  );

  test(
    'concurrent refreshTokenIfNeeded calls deduplicate in-flight requests',
    () async {
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final account = _account(
        expiresIn: nowSec + Duration.secondsPerDay,
      );
      await account.onChange();

      int refreshCount = 0;
      int confirmCount = 0;
      final gate = Completer<void>();

      Request.dio.interceptors.add(
        _RouterInterceptor((options) async {
          if (options.path == Api.refreshToken) {
            refreshCount++;
            await gate.future;
            return {
              'code': 0,
              'data': _refreshResponseData(),
            };
          }
          if (options.path == Api.confirmRefresh) {
            confirmCount++;
            return {'code': 0, 'data': {}};
          }
          throw StateError('Unexpected path: ${options.path}');
        }),
      );

      final futures = Future.wait([
        account.refreshTokenIfNeeded(),
        account.refreshTokenIfNeeded(),
      ]);

      // Allow microtasks to kick off the first request
      await Future<void>.delayed(Duration.zero);
      gate.complete();
      await futures;

      expect(refreshCount, 1);
      expect(confirmCount, 1);
      expect(account.accessKey, 'new-access-key');
    },
  );

  test('cookie-only account skips oauthInfo and refresh calls', () async {
    final account = _account(accessKey: null, refresh: null);
    int requestCount = 0;

    Request.dio.interceptors.add(
      _RouterInterceptor((options) async {
        requestCount++;
        return {'code': 0, 'data': {}};
      }),
    );

    await account.refreshTokenIfNeeded();

    expect(requestCount, 0);
    expect(account.expiresIn, isNull);
  });

  test(
    'refresh failure preserves existing credentials without throwing',
    () async {
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final account = _account(
        expiresIn: nowSec + Duration.secondsPerDay,
      );
      expect(account.csrf, 'csrf');

      // Case 1: confirmRefresh returns non-zero code
      Request.dio.interceptors.add(
        _RouterInterceptor((options) async {
          if (options.path == Api.refreshToken) {
            return {
              'code': 0,
              'data': _refreshResponseData(),
            };
          }
          if (options.path == Api.confirmRefresh) {
            return {'code': -101, 'message': 'confirm failed'};
          }
          throw StateError('Unexpected path: ${options.path}');
        }),
      );

      await account.refreshTokenIfNeeded();

      expect(account.accessKey, 'access-key');
      expect(account.refresh, 'refresh-token');
      expect(account.csrf, 'csrf');
      expect(account.cookieJar.toJson()['SESSDATA'], 'old-sessdata');

      // Case 2: refreshToken throws network error
      Request.dio.interceptors
        ..clear()
        ..add(
          _RouterInterceptor((options) {
            return Future.error(
              DioException(
                requestOptions: options,
                type: DioExceptionType.connectionError,
                error: 'network down',
              ),
            );
          }),
        );

      await account.refreshTokenIfNeeded();

      expect(account.accessKey, 'access-key');
      expect(account.refresh, 'refresh-token');
      expect(account.csrf, 'csrf');
      expect(account.cookieJar.toJson()['SESSDATA'], 'old-sessdata');
    },
  );

  test(
    'deleted account aborts refresh without persisting back to Hive',
    () async {
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final account = _account(
        expiresIn: nowSec + Duration.secondsPerDay,
      );
      await account.onChange();
      expect(Accounts.account.containsKey('123'), isTrue);

      final gate = Completer<void>();
      Request.dio.interceptors.add(
        _RouterInterceptor((options) async {
          if (options.path == Api.refreshToken) {
            await gate.future;
            return {
              'code': 0,
              'data': _refreshResponseData(),
            };
          }
          if (options.path == Api.confirmRefresh) {
            return {'code': 0, 'data': {}};
          }
          throw StateError('Unexpected path: ${options.path}');
        }),
      );

      final refreshFuture = account.refreshTokenIfNeeded();
      await Future<void>.delayed(Duration.zero);
      await account.delete();
      gate.complete();
      await refreshFuture;

      expect(Accounts.account.containsKey('123'), isFalse);
    },
  );
}

class _EchoInterceptor extends Interceptor {
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    return handler.resolve(
      Response(
        data: {
          'code': 0,
          'data': {'options': options},
        },
        statusCode: 200,
        requestOptions: options,
      ),
    );
  }
}

class _RouterInterceptor extends Interceptor {
  final Future<Map<String, dynamic>> Function(RequestOptions options) onHandle;

  _RouterInterceptor(this.onHandle);

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    try {
      final data = await onHandle(options);
      handler.resolve(
        Response(
          data: data,
          statusCode: 200,
          requestOptions: options,
        ),
      );
    } on DioException catch (e) {
      handler.reject(e);
    } catch (e) {
      handler.reject(
        DioException(
          requestOptions: options,
          error: e,
        ),
      );
    }
  }
}
