import 'dart:io' show Directory;

import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/sponsor_block.dart';
import 'package:PiliPlus/models/common/sponsor_block/action_type.dart';
import 'package:PiliPlus/models/common/sponsor_block/post_segment_model.dart';
import 'package:PiliPlus/models/common/sponsor_block/segment_type.dart';
import 'package:PiliPlus/common/widgets/pair.dart';
import 'package:PiliPlus/utils/accounts/account.dart' show NoAccount;
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('piliplus-sb-test-');
    Hive.init(tempDir.path);
    GStorage.setting = await Hive.openBox('setting');
    await GStorage.setting.put(
      SettingBoxKey.blockServer,
      HttpString.sponsorBlockBaseUrl,
    );
    await GStorage.setting.put(
      SettingBoxKey.blockUserID,
      '0123456789abcdef0123456789abcdef',
    );
    Request();
  });

  setUp(() async {
    await GStorage.setting.put(
      SettingBoxKey.blockServer,
      HttpString.sponsorBlockBaseUrl,
    );
    SponsorBlock.router
      ..reset()
      ..updateMirrors(const ['https://eo.bsb.9612306.xyz']);
  });

  tearDownAll(() async {
    Request.dio.interceptors.clear();
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  test('checkServerStatus succeeds when uptime returns JSON double', () async {
    final requested = <String>[];
    Request.dio.interceptors
      ..clear()
      ..add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.extra['account'], isA<NoAccount>());
            requested.add(options.uri.toString());
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: 1141467.491097724,
              ),
            );
          },
        ),
      );

    final status = await SponsorBlock.checkServerStatus(forceRefresh: true);
    expect(status.officialOnline, isTrue);
    expect(status.activeMirror, isNull);
    expect(status.isAvailable, isTrue);
    expect(requested, ['https://bsb.prts.cc/api/status/uptime']);
  });

  test('read APIs fail over to mirror when official is unreachable, while write/stats/userInfo ALWAYS hit official only', () async {
    final requested = <String>[];
    Request.dio.interceptors
      ..clear()
      ..add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.extra['account'], isA<NoAccount>());
            final url = options.uri.toString();
            requested.add(url);

            if (url.startsWith(HttpString.sponsorBlockServerListUrl)) {
              return handler.resolve(
                Response(requestOptions: options, statusCode: 500, data: ''),
              );
            }

            if (url.startsWith('https://bsb.prts.cc')) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: -1,
                  data: {'message': 'connection timeout'},
                ),
              );
            }

            if (url.startsWith('https://eo.bsb.9612306.xyz/api/status/uptime')) {
              return handler.resolve(
                Response(requestOptions: options, statusCode: 200, data: 637600.4),
              );
            }

            if (url.startsWith('https://eo.bsb.9612306.xyz/api/skipSegments')) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: [
                    {
                      'category': 'sponsor',
                      'actionType': 'skip',
                      'segment': [10.0, 20.0],
                      'UUID': 'seg-uuid-1',
                      'videoDuration': 100.0,
                    },
                  ],
                ),
              );
            }

            return handler.resolve(
              Response(requestOptions: options, statusCode: 500, data: 'unexpected'),
            );
          },
        ),
      );

    // 1. Health check fails over to mirror
    final status = await SponsorBlock.checkServerStatus(forceRefresh: true);
    expect(status.officialOnline, isFalse);
    expect(status.activeMirror, 'https://eo.bsb.9612306.xyz');
    expect(status.isAvailable, isTrue);

    // 2. Read getSkipSegments uses active mirror directly during cooldown
    requested.clear();
    final segRes = await SponsorBlock.getSkipSegments(bvid: 'BV1xx', cid: 123);
    expect(segRes, isA<Success>());
    expect(segRes.data.length, 1);
    expect(
      requested.where((u) => u.contains('/api/skipSegments')).toList(),
      ['https://eo.bsb.9612306.xyz/api/skipSegments?videoID=BV1xx&cid=123'],
    );

    // 3. Submit, vote, view-stat, userInfo, and portVideo POST must ONLY go to official server
    requested.clear();
    await SponsorBlock.postSkipSegments(
      bvid: 'BV1xx',
      cid: 123,
      videoDuration: 100,
      segments: [
        PostSegmentModel(
          segment: Pair(first: 10, second: 20),
          category: SegmentType.sponsor,
          actionType: ActionType.skip,
        ),
      ],
    );
    await SponsorBlock.voteOnSponsorTime(uuid: 'seg-uuid-1', type: 1);
    await SponsorBlock.viewedVideoSponsorTime('seg-uuid-1');
    await SponsorBlock.userInfo(const ['viewCount']);
    await SponsorBlock.postPortVideo(
      bvid: 'BV1xx',
      cid: 123,
      ytbId: 'yt123',
      videoDuration: 100,
    );

    expect(requested, isNotEmpty);
    expect(
      requested.every((u) => u.startsWith('https://bsb.prts.cc/api/')),
      isTrue,
      reason: 'Write/stats/userInfo must NEVER be sent to community mirrors: $requested',
    );
    expect(
      requested.any((u) => u.contains('eo.bsb.9612306.xyz')),
      isFalse,
    );
  });

  test('official 404 on getSkipSegments does not trigger mirror failover', () async {
    final requested = <String>[];
    Request.dio.interceptors
      ..clear()
      ..add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final url = options.uri.toString();
            if (url.contains('/api/')) {
              requested.add(url);
            }
            handler.resolve(
              Response(requestOptions: options, statusCode: 404, data: 'Not Found'),
            );
          },
        ),
      );

    final res = await SponsorBlock.getSkipSegments(bvid: 'BV1none', cid: 456);
    expect(res, isA<Error>());
    expect(requested, ['https://bsb.prts.cc/api/skipSegments?videoID=BV1none&cid=456']);
  });
}
