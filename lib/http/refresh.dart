import 'package:PiliPlus/http/api.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/app_sign.dart';
import 'package:dio/dio.dart' show DioException, Options;

abstract final class RefreshHttp {
  static Future<LoadingState<Map>> oauthInfo(LoginAccount account) async {
    final params = {
      'access_key': account.accessKey,
    };
    AppSign.appSign(params);
    try {
      Request();
      final res = await Request.dio.get(
        Api.oauthInfo,
        queryParameters: params,
        options: Options(extra: {'account': account}),
      );
      if (res.data is Map && res.data['code'] == 0 && res.data['data'] is Map) {
        final Map map = res.data['data'];
        return Success(map);
      } else {
        return Error(res.data is Map ? res.data['message']?.toString() : null);
      }
    } on DioException catch (e) {
      return Error(e.message ?? e.error?.toString());
    }
  }

  static Future<LoadingState<Map>> refreshToken(LoginAccount account) async {
    final params = {
      'access_key': account.accessKey,
      'refresh_token': account.refresh,
    };
    AppSign.appSign(params);
    try {
      Request();
      final res = await Request.dio.post(
        Api.refreshToken,
        queryParameters: params,
        options: Options(extra: {'account': account}),
      );
      if (res.data is Map && res.data['code'] == 0 && res.data['data'] is Map) {
        final Map map = res.data['data'];
        return Success(map);
      } else {
        return Error(res.data is Map ? res.data['message']?.toString() : null);
      }
    } on DioException catch (e) {
      return Error(e.message ?? e.error?.toString());
    }
  }

  static Future<LoadingState<Map>> confirmRefresh(
    LoginAccount account, {
    required String session,
  }) async {
    final params = {
      'access_key': account.accessKey,
      'refresh_token': account.refresh,
      'mid': account.mid,
      'session': session,
    };
    AppSign.appSign(params);
    try {
      Request();
      final res = await Request.dio.post(
        Api.confirmRefresh,
        queryParameters: params,
        options: Options(extra: {'account': account}),
      );
      if (res.data is Map && res.data['code'] == 0) {
        return Success(res.data);
      } else {
        return Error(res.data is Map ? res.data['message']?.toString() : null);
      }
    } on DioException catch (e) {
      return Error(e.message ?? e.error?.toString());
    }
  }
}
