import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppLifecycleState;

import 'package:PiliPlus/common/widgets/video_card/video_card_transition.dart';
import 'package:PiliPlus/models/common/video/base_quality.dart';
import 'package:PiliPlus/models/common/video/video_decode_type.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/plugin/pl_player/models/video_fit_type.dart';
import 'package:PiliPlus/plugin/pl_player/widgets/webvtt_subtitle_overlay.dart';
import 'package:PiliPlus/services/ohos_avplayer/dash_local_proxy.dart';
import 'package:PiliPlus/services/ohos_avplayer/dash_mpd_builder.dart';
import 'package:PiliPlus/services/ohos_avplayer/ohos_avplayer_controller.dart';
import 'package:PiliPlus/services/ohos_avplayer/ohos_avplayer_view.dart';
import 'package:PiliPlus/services/thread_ripper/media_demand.dart';
import 'package:PiliPlus/services/thread_ripper/range_proxy.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('formatIso8601Duration', () {
    test('formats zero and negative durations as PT0S', () {
      expect(formatIso8601Duration(0), 'PT0S');
      expect(formatIso8601Duration(-100), 'PT0S');
    });

    test('formats fractional seconds, minutes, and hours cleanly', () {
      expect(formatIso8601Duration(500), 'PT0.5S');
      expect(formatIso8601Duration(45000), 'PT45S');
      expect(formatIso8601Duration(125340), 'PT2M5.34S');
      expect(formatIso8601Duration(3661005), 'PT1H1M1.005S');
    });
  });

  group('DashSegmentBase.fromJson', () {
    test('handles both Bilibili Pascal/camel and snake_case keys', () {
      final DashSegmentBase? camel = DashSegmentBase.fromJson(<String, Object?>{
        'Initialization': '0-987',
        'indexRange': '988-1650',
      });
      expect(camel?.initialization, '0-987');
      expect(camel?.indexRange, '988-1650');

      final DashSegmentBase? snake = DashSegmentBase.fromJson(<String, Object?>{
        'initialization': '0-820',
        'index_range': '821-1200',
      });
      expect(snake?.initialization, '0-820');
      expect(snake?.indexRange, '821-1200');

      expect(DashSegmentBase.fromJson(<String, Object?>{}), isNull);
    });
  });

  group('buildDashMpd', () {
    test('builds HEVC video + audio static SegmentBase MPD', () {
      final VideoItem video = VideoItem(
        id: 120,
        quality: VideoQuality.super4K,
        bandWidth: 16543210,
        mimeType: 'video/mp4',
        codecs: 'hev1.1.6.L150.90',
        width: 3840,
        height: 2160,
        frameRate: '60.000',
        sar: '1:1',
        startWithSap: 1,
        segmentBase: <String, String>{
          'Initialization': '0-1023',
          'indexRange': '1024-2895',
        },
      );
      final AudioItem audio = AudioItem.fromJson(<String, dynamic>{
        'id': 30280,
        'bandwidth': 192000,
        'mime_type': 'audio/mp4',
        'codecs': 'mp4a.40.2',
        'start_with_sap': 1,
        'segment_base': <String, String>{
          'initialization': '0-740',
          'index_range': '741-1220',
        },
      });

      final String xml = buildDashMpd(
        DashManifestInput(
          durationMs: 245670,
          minBufferTimeSeconds: 1.5,
          video: DashTrackInput.fromBaseItem(
            video,
            baseUrl: 'http://127.0.0.1:45678/tok/video',
            defaultMimeType: 'video/mp4',
          ),
          audio: DashTrackInput.fromBaseItem(
            audio,
            baseUrl: 'http://127.0.0.1:45678/tok/audio',
            defaultMimeType: 'audio/mp4',
          ),
        ),
      );

      expect(xml, contains('type="static"'));
      expect(xml, contains('mediaPresentationDuration="PT4M5.67S"'));
      expect(xml, contains('minBufferTime="PT1.5S"'));
      expect(
        xml,
        contains('profiles="urn:mpeg:dash:profile:isoff-on-demand:2011"'),
      );
      expect(xml, contains('contentType="video"'));
      expect(xml, contains('contentType="audio"'));
      expect(xml, contains('codecs="hev1.1.6.L150.90"'));
      expect(xml, contains('width="3840" height="2160" frameRate="60.000"'));
      expect(xml, contains('http://127.0.0.1:45678/tok/video'));
      expect(xml, contains('http://127.0.0.1:45678/tok/audio'));
      expect(xml, contains('<SegmentBase indexRange="1024-2895">'));
      expect(xml, contains('<Initialization range="0-1023"/>'));
      expect(xml, contains('codecs="mp4a.40.2"'));
      expect(xml, contains('<SegmentBase indexRange="741-1220">'));
      expect(xml, contains('<Initialization range="0-740"/>'));
    });

    test('supports AVC video-only stream without audio AdaptationSet', () {
      final VideoItem video = VideoItem(
        id: 80,
        quality: VideoQuality.high1080,
        bandWidth: 3200000,
        codecs: 'avc1.640028',
        width: 1920,
        height: 1080,
        frameRate: '30',
        segmentBase: <String, String>{
          'Initialization': '0-650',
          'indexRange': '651-1100',
        },
      );

      final String xml = buildDashMpd(
        DashManifestInput(
          durationMs: 60000,
          video: DashTrackInput.fromBaseItem(
            video,
            baseUrl: 'http://127.0.0.1:1234/abc/video',
            defaultMimeType: 'video/mp4',
          ),
        ),
      );

      expect(xml, contains('mediaPresentationDuration="PT1M0S"'));
      expect(xml, contains('codecs="avc1.640028"'));
      expect(xml, isNot(contains('contentType="audio"')));
    });

    test('escapes XML special characters in URLs and attributes', () {
      const DashTrackInput video = DashTrackInput(
        id: '1"2<3>',
        baseUrl: 'http://127.0.0.1:8080/video?a=1&b="x"<y>',
        mimeType: 'video/mp4',
        codecs: "avc1.'test'&",
        bandwidth: 1000,
        segmentBase: DashSegmentBase(
          initialization: '0-10&',
          indexRange: '11-20"',
        ),
      );

      final String xml = buildDashMpd(
        const DashManifestInput(durationMs: 5000, video: video),
      );

      expect(xml, contains('id="1&quot;2&lt;3&gt;"'));
      expect(
        xml,
        contains(
          '<BaseURL>http://127.0.0.1:8080/video?a=1&amp;b=&quot;x&quot;&lt;y&gt;</BaseURL>',
        ),
      );
      expect(xml, contains('codecs="avc1.&apos;test&apos;&amp;"'));
      expect(xml, contains('indexRange="11-20&quot;"'));
      expect(xml, contains('range="0-10&amp;"'));
    });
  });

  group('Loopback DASH proxy routes', () {
    test(
      'DashPassthroughProxy serves /manifest.mpd and forwards Range + Bilibili headers',
      () async {
        final List<int> payload = List<int>.generate(256, (int i) => i & 0xff);
        String? seenUa;
        String? seenReferer;
        String? seenRange;

        final HttpServer upstream = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        upstream.listen((HttpRequest req) async {
          seenUa = req.headers.value(HttpHeaders.userAgentHeader);
          seenReferer = req.headers.value(HttpHeaders.refererHeader);
          seenRange = req.headers.value(HttpHeaders.rangeHeader);
          if (seenRange == 'bytes=10-19') {
            req.response
              ..statusCode = HttpStatus.partialContent
              ..headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes 10-19/${payload.length}',
              )
              ..headers.contentLength = 10
              ..add(payload.sublist(10, 20));
          } else {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentLength = payload.length
              ..add(payload);
          }
          await req.response.close();
        });

        final DashPassthroughProxy proxy = DashPassthroughProxy(
          userAgent: 'TestAgent/1.0',
        );
        final HttpClient client = HttpClient();
        try {
          final String manifestUrl = await proxy.start(
            videoUrls: <Uri>[
              Uri.parse('http://127.0.0.1:${upstream.port}/v.m4s'),
            ],
            audioUrls: const <Uri>[],
            manifestBuilder: (Uri v, Uri? a) => buildDashMpd(
              DashManifestInput(
                durationMs: 10000,
                video: DashTrackInput(
                  id: '80',
                  baseUrl: v.toString(),
                  mimeType: 'video/mp4',
                  bandwidth: 1000000,
                  segmentBase: const DashSegmentBase(
                    initialization: '0-9',
                    indexRange: '10-19',
                  ),
                ),
              ),
            ),
          );

          final HttpClientRequest mpdReq = await client.getUrl(
            Uri.parse(manifestUrl),
          );
          final HttpClientResponse mpdRes = await mpdReq.close();
          expect(mpdRes.statusCode, HttpStatus.ok);
          expect(
            mpdRes.headers.contentType?.mimeType,
            'application/dash+xml',
          );
          final String mpdBody = await utf8.decodeStream(mpdRes);
          expect(
            mpdBody,
            contains('http://127.0.0.1:${proxy.port}/'),
          );
          expect(mpdBody, contains('/video</BaseURL>'));

          final RegExpMatch? baseMatch = RegExp(
            r'<BaseURL>(http://[^<]+)</BaseURL>',
          ).firstMatch(mpdBody);
          expect(baseMatch, isNotNull);

          final HttpClientRequest rangeReq = await client.getUrl(
            Uri.parse(baseMatch!.group(1)!),
          );
          rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=10-19');
          final HttpClientResponse rangeRes = await rangeReq.close();
          expect(rangeRes.statusCode, HttpStatus.partialContent);
          final List<int> bytes = await rangeRes.expand((e) => e).toList();
          expect(bytes, payload.sublist(10, 20));
          expect(seenUa, 'TestAgent/1.0');
          expect(seenReferer, 'https://www.bilibili.com/');
          expect(seenRange, 'bytes=10-19');
        } finally {
          client.close(force: true);
          await proxy.close();
          await upstream.close(force: true);
        }
      },
    );

    test(
      'RipperRangeProxy serves registered /manifest.mpd with application/dash+xml',
      () async {
        final RipperRangeProxy proxy = RipperRangeProxy(
          userAgent: 'TestAgent/1.0',
        );
        final HttpClient client = HttpClient();
        try {
          await proxy.start();
          final Uri manifestUri = proxy.registerManifest(
            '<?xml version="1.0"?><MPD/>',
          );
          final HttpClientRequest req = await client.getUrl(manifestUri);
          final HttpClientResponse res = await req.close();
          expect(res.statusCode, HttpStatus.ok);
          expect(res.headers.contentType?.mimeType, 'application/dash+xml');
          expect(await utf8.decodeStream(res), '<?xml version="1.0"?><MPD/>');
        } finally {
          client.close(force: true);
          await proxy.close();
        }
      },
    );

    test(
      'OhosDashSession rebuilds new .mpd on quality switch and closes old session',
      () async {
        final HttpClient client = HttpClient();
        try {
          final String? firstMpdUrl = await OhosDashSession.instance.open(
            videoUrls: <Uri>[Uri.parse('https://example.com/4k.m4s')],
            audioUrls: <Uri>[Uri.parse('https://example.com/audio.m4s')],
            userAgent: 'TestAgent/1.0',
            manifestBuilder: (Uri v, Uri? a) => buildDashMpdInputHelper(
              v,
              a,
              id: '120',
              codecs: 'hev1.1.6.L150.90',
              width: 3840,
              height: 2160,
              bandwidth: 14000000,
            ),
          );
          expect(firstMpdUrl, isNotNull);

          final String? secondMpdUrl = await OhosDashSession.instance.open(
            videoUrls: <Uri>[Uri.parse('https://example.com/1080p.m4s')],
            audioUrls: <Uri>[Uri.parse('https://example.com/audio2.m4s')],
            userAgent: 'TestAgent/1.0',
            manifestBuilder: (Uri v, Uri? a) => buildDashMpdInputHelper(
              v,
              a,
              id: '80',
              codecs: 'avc1.640032',
              width: 1920,
              height: 1080,
              bandwidth: 4500000,
            ),
          );
          expect(secondMpdUrl, isNotNull);
          expect(secondMpdUrl, isNot(equals(firstMpdUrl)));

          // Previous loopback proxy must be torn down when rebuilt.
          await expectLater(
            () async {
              final HttpClientRequest oldReq = await client.getUrl(
                Uri.parse(firstMpdUrl!),
              );
              await oldReq.close();
            }(),
            throwsA(isA<SocketException>()),
          );

          final HttpClientRequest newReq = await client.getUrl(
            Uri.parse(secondMpdUrl!),
          );
          final HttpClientResponse newRes = await newReq.close();
          expect(newRes.statusCode, HttpStatus.ok);
          final String body = await utf8.decodeStream(newRes);
          expect(body, contains('id="80"'));
          expect(body, contains('width="1920"'));
          expect(body, contains('height="1080"'));
          expect(body, contains('codecs="avc1.640032"'));
        } finally {
          client.close(force: true);
          await OhosDashSession.instance.close();
        }
      },
    );

    test(
      'OhosDashSession cancels superseded async open without disturbing newer session',
      () async {
        final Completer<String?> slowFirst = Completer<String?>();
        final HttpClient client = HttpClient();
        try {
          final Future<String?> firstFuture = OhosDashSession.instance.open(
            videoUrls: <Uri>[Uri.parse('https://example.com/old.m4s')],
            audioUrls: const <Uri>[],
            userAgent: 'TestAgent/1.0',
            manifestBuilder: (Uri v, Uri? a) => buildDashMpdInputHelper(
              v,
              a,
              id: '120',
              codecs: 'hev1.1.6.L150.90',
              width: 3840,
              height: 2160,
              bandwidth: 12000000,
            ),
            openBtr: () => slowFirst.future,
          );

          final Future<String?> secondFuture = OhosDashSession.instance.open(
            videoUrls: <Uri>[Uri.parse('https://example.com/new.m4s')],
            audioUrls: const <Uri>[],
            userAgent: 'TestAgent/1.0',
            manifestBuilder: (Uri v, Uri? a) => buildDashMpdInputHelper(
              v,
              a,
              id: '80',
              codecs: 'avc1.640032',
              width: 1920,
              height: 1080,
              bandwidth: 3000000,
            ),
          );

          final String? secondUrl = await secondFuture;
          slowFirst.complete('http://127.0.0.1:1/stale/manifest.mpd');
          final String? firstUrl = await firstFuture;

          expect(firstUrl, isNull);
          expect(secondUrl, isNotNull);

          final HttpClientRequest req = await client.getUrl(
            Uri.parse(secondUrl!),
          );
          final HttpClientResponse res = await req.close();
          expect(res.statusCode, HttpStatus.ok);
          expect(await utf8.decodeStream(res), contains('id="80"'));
        } finally {
          client.close(force: true);
          await OhosDashSession.instance.close();
        }
      },
    );
  });

  group('Dolby Vision selection and AVPlayer skip', () {
    test('detects Dolby Vision by quality code 126 or dvh1/dvhe codecs', () {
      expect(VideoUtils.isDolbyVisionStream(126, 'hev1.1.6.L150.90'), isTrue);
      expect(VideoUtils.isDolbyVisionStream(120, 'dvh1.05.06'), isTrue);
      expect(VideoUtils.isDolbyVisionStream(120, 'DVHE.08.07'), isTrue);
      expect(VideoUtils.isDolbyVisionStream(120, 'hev1.1.6.L150.90'), isFalse);
      expect(VideoUtils.isDolbyVisionStream(80, 'avc1.640032'), isFalse);
    });

    test(
      'findTargetVideo skips Dolby Vision when skipDolbyVision is true and falls down cleanly',
      () {
        final List<VideoItem> videos = <VideoItem>[
          VideoItem(
            id: 126,
            quality: VideoQuality.dolbyVision,
            codecs: 'dvh1.05.06',
            bandWidth: 20000000,
          ),
          VideoItem(
            id: 120,
            quality: VideoQuality.super4K,
            codecs: 'hev1.1.6.L150.90',
            bandWidth: 14000000,
          ),
          VideoItem(
            id: 80,
            quality: VideoQuality.high1080,
            codecs: 'avc1.640032',
            bandWidth: 4000000,
          ),
        ];
        final List<int> acceptQuality = <int>[126, 120, 80];
        final List<FormatItem> supportFormats = <FormatItem>[
          FormatItem(
            quality: 126,
            newDesc: '杜比视界',
            codecs: <String>['dvh1.05.06'],
          ),
          FormatItem(
            quality: 120,
            newDesc: '4K 超高清',
            codecs: <String>['hev1.1.6.L150.90'],
          ),
          FormatItem(
            quality: 80,
            newDesc: '1080P 高清',
            codecs: <String>['avc1.640032'],
          ),
        ];

        final (
          int defaultQa,
          FormatItem _,
          VideoDecodeFormatType _,
          VideoItem _,
        ) = VideoUtils.findTargetVideo(
          videos,
          VideoQuality.dolbyVision.code,
          acceptQuality,
          supportFormats,
          const <VideoDecodeFormatType>[
            VideoDecodeFormatType.HEVC,
            VideoDecodeFormatType.AVC,
          ],
        );
        expect(defaultQa, VideoQuality.dolbyVision.code);

        final (
          int skippedQa,
          FormatItem skippedFmt,
          VideoDecodeFormatType skippedDecode,
          VideoItem skippedVideo,
        ) = VideoUtils.findTargetVideo(
          videos,
          VideoQuality.dolbyVision.code,
          acceptQuality,
          supportFormats,
          const <VideoDecodeFormatType>[
            VideoDecodeFormatType.HEVC,
            VideoDecodeFormatType.AVC,
          ],
          skipDolbyVision: true,
        );
        expect(skippedQa, VideoQuality.super4K.code);
        expect(skippedFmt.quality, VideoQuality.super4K.code);
        expect(skippedDecode, VideoDecodeFormatType.HEVC);
        expect(skippedVideo.codecs, 'hev1.1.6.L150.90');
      },
    );

    test(
      'findTargetVideo keeps Dolby Vision when it is the only available stream',
      () {
        final List<VideoItem> onlyDv = <VideoItem>[
          VideoItem(
            id: 126,
            quality: VideoQuality.dolbyVision,
            codecs: 'dvh1.05.06',
          ),
        ];
        final (int qa, FormatItem _, VideoDecodeFormatType _, VideoItem _) =
            VideoUtils.findTargetVideo(
              onlyDv,
              VideoQuality.super4K.code,
              const <int>[126],
              <FormatItem>[
                FormatItem(
                  quality: 126,
                  newDesc: '杜比视界',
                  codecs: <String>['dvh1.05.06'],
                ),
              ],
              const <VideoDecodeFormatType>[VideoDecodeFormatType.HEVC],
              skipDolbyVision: true,
            );
        expect(qa, VideoQuality.dolbyVision.code);
      },
    );
  });

  group('HarmonySpringCurve', () {
    test('settles smoothly without overshoot from 0 to 1', () {
      for (final curve in [harmonyOpenSpringCurve, harmonyCloseSpringCurve]) {
        expect(curve.transform(0.0), 0.0);
        expect(curve.transform(1.0), 1.0);
        double prev = 0.0;
        for (int i = 1; i <= 20; i += 1) {
          final double t = i / 20.0;
          final double v = curve.transform(t);
          expect(v, greaterThanOrEqualTo(prev));
          expect(v, lessThanOrEqualTo(1.0));
          prev = v;
        }
      }
    });
  });

  group('computeOhosAvPlayerTextureSize', () {
    test('uses native videoSize for contain/cover/fitWidth/fitHeight', () {
      expect(
        computeOhosAvPlayerTextureSize(
          videoSize: const Size(1920, 1080),
          maxWidth: 800,
          maxHeight: 600,
          videoFit: VideoFitType.contain,
        ),
        const Size(1920, 1080),
      );
      expect(
        computeOhosAvPlayerTextureSize(
          videoSize: const Size(1920, 1080),
          maxWidth: 800,
          maxHeight: 600,
          videoFit: VideoFitType.cover,
        ),
        const Size(1920, 1080),
      );
    });

    test('applies forced aspect ratio and fill container bounds', () {
      final Size ratio16x9 = computeOhosAvPlayerTextureSize(
        videoSize: const Size(1920, 1080),
        maxWidth: 800,
        maxHeight: 600,
        videoFit: VideoFitType.ratio_16x9,
      );
      expect(ratio16x9.width, closeTo(16000 / 9, 0.01));
      expect(ratio16x9.height, 1000.0);

      final Size ratio4x3 = computeOhosAvPlayerTextureSize(
        videoSize: const Size(1920, 1080),
        maxWidth: 800,
        maxHeight: 600,
        videoFit: VideoFitType.ratio_4x3,
      );
      expect(ratio4x3.width, closeTo(4000 / 3, 0.01));
      expect(ratio4x3.height, 1000.0);
      expect(
        computeOhosAvPlayerTextureSize(
          videoSize: const Size(1920, 1080),
          maxWidth: 800,
          maxHeight: 600,
          videoFit: VideoFitType.fill,
        ),
        const Size(800, 600),
      );
      expect(
        computeOhosAvPlayerTextureSize(
          videoSize: Size.zero,
          maxWidth: 840,
          maxHeight: 385,
          videoFit: VideoFitType.contain,
        ),
        const Size(840, 385),
      );
    });
  });

  group('OhosWebVttSubtitleOverlay parser & lookup', () {
    test('parses HH:MM:SS.mmm, MM:SS.mmm, bilingual cues, and strips tags', () {
      const String vtt = '''
WEBVTT

1
00:00:01.000 --> 00:00:03.500 align:start position:10%
<b>Hello</b> &amp; world
你好世界

00:05.250 --> 00:07.500
<c.colorE5E5E5>Second</c> line
''';
      final List<WebVttCue> cues = parseWebVtt(vtt);
      expect(cues, hasLength(2));
      expect(cues[0].startMs, 1000);
      expect(cues[0].endMs, 3500);
      expect(cues[0].text, 'Hello & world\n你好世界');
      expect(cues[1].startMs, 5250);
      expect(cues[1].endMs, 7500);
      expect(cues[1].text, 'Second line');
    });

    test('sorts out-of-order cues and binary-searches active & overlapping cues', () {
      const String vtt = '''
WEBVTT

00:10.000 --> 00:12.000
Later

00:02.000 --> 00:06.000
First

00:04.000 --> 00:05.000
Overlap
''';
      final List<WebVttCue> cues = parseWebVtt(vtt);
      expect(cues.map((WebVttCue c) => c.text).toList(), <String>[
        'First',
        'Overlap',
        'Later',
      ]);
      expect(findActiveWebVttText(cues, 1500), '');
      expect(findActiveWebVttText(cues, 2000), 'First');
      expect(findActiveWebVttText(cues, 4500), 'First\nOverlap');
      expect(findActiveWebVttText(cues, 5500), 'First');
      expect(findActiveWebVttText(cues, 6000), '');
      expect(findActiveWebVttText(cues, 11000), 'Later');
    });
  });

  group('RipperMediaDemand portrait shortEdge', () {
    test('portrait 1080x1920 video is classified as 1080p not 1440p', () {
      const RipperMediaDemand portrait1080 = RipperMediaDemand(
        videoBandwidth: 2000000,
        width: 1080,
        height: 1920,
      );
      expect(portrait1080.suggestedInitialThreads(), 12);
    });
  });

  group('OhosAvPlayer fallback audio & release ordering', () {
    test('release(waitForNative: true) sends awaitRelease=true and awaits native completion', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const MethodChannel channel = MethodChannel(
        'com.oearawa.pilipro/avplayer',
      );
      final Completer<void> nativeReleaseDone = Completer<void>();
      final List<MethodCall> calls = <MethodCall>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call);
            if (call.method == 'release') {
              await nativeReleaseDone.future;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final OhosAvPlayerController ctrl = OhosAvPlayerController();
      bool dartReleaseReturned = false;
      final Future<void> releaseFuture = ctrl.release(waitForNative: true).then(
        (_) => dartReleaseReturned = true,
      );

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls.length, 1);
      expect(calls.single.method, 'release');
      final Map<Object?, Object?> args =
          calls.single.arguments as Map<Object?, Object?>;
      expect(args['awaitRelease'], isTrue);
      expect(dartReleaseReturned, isFalse);

      nativeReleaseDone.complete();
      await releaseFuture;
      expect(dartReleaseReturned, isTrue);
    });

    test('resolveMediaKitAudioSource retains direct audioSource and falls back to ohosDashMeta', () {
      final VideoItem dummyVideo = VideoItem(
        id: 80,
        quality: VideoQuality.high1080,
        bandWidth: 3200000,
        codecs: 'avc1.640028',
        width: 1920,
        height: 1080,
        frameRate: '30',
        segmentBase: <String, String>{
          'Initialization': '0-650',
          'indexRange': '651-1100',
        },
      );

      final NetworkSource withDirect = NetworkSource(
        videoSource: 'https://cdn.example/v.m4s',
        audioSource: 'https://cdn.example/a-direct.m4s',
        ohosDashMeta: OhosDashMeta(
          videoItem: dummyVideo,
          durationMs: 60000,
          videoCandidates: const <String>['https://cdn.example/v.m4s'],
          audioCandidates: const <String>['https://cdn.example/a-meta.m4s'],
          allowBtr: true,
        ),
      );
      expect(
        PlPlayerController.resolveMediaKitAudioSource(withDirect),
        'https://cdn.example/a-direct.m4s',
      );

      final NetworkSource metaFallback = NetworkSource(
        videoSource: 'https://cdn.example/v.m4s',
        audioSource: '',
        ohosDashMeta: OhosDashMeta(
          videoItem: dummyVideo,
          durationMs: 60000,
          videoCandidates: const <String>['https://cdn.example/v.m4s'],
          audioCandidates: const <String>['https://cdn.example/a-meta.m4s'],
          allowBtr: true,
        ),
      );
      expect(
        PlPlayerController.resolveMediaKitAudioSource(metaFallback),
        'https://cdn.example/a-meta.m4s',
      );

      final NetworkSource candidatesFallback = NetworkSource(
        videoSource: 'https://cdn.example/v.m4s',
        audioSource: null,
        audioCandidates: const <String>['https://cdn.example/a-btr.m4s'],
      );
      expect(
        PlPlayerController.resolveMediaKitAudioSource(candidatesFallback),
        'https://cdn.example/a-btr.m4s',
      );
    });

    test(
      'resolveMediaKitAudioCandidates falls back to ohosDashMeta.audioCandidates',
      () {
        final VideoItem dummyVideo = VideoItem.fromJson(
          <String, dynamic>{
            'id': 80,
            'baseUrl': 'https://cdn.example/v.m4s',
            'bandwidth': 4000000,
            'mimeType': 'video/mp4',
            'codecs': 'avc1.640032',
            'width': 1920,
            'height': 1080,
            'SegmentBase': <String, dynamic>{
              'Initialization': '0-650',
              'indexRange': '651-1100',
            },
          },
          null,
        );
        final NetworkSource onlyMetaAudio = NetworkSource(
          videoSource: 'https://cdn.example/v.m4s',
          audioSource: 'https://cdn.example/a-direct.m4s',
          audioCandidates: null,
          ohosDashMeta: OhosDashMeta(
            videoItem: dummyVideo,
            durationMs: 60000,
            videoCandidates: const <String>['https://cdn.example/v.m4s'],
            audioCandidates: const <String>[
              'https://cdn.example/a-meta-1.m4s',
              'https://cdn.example/a-meta-2.m4s',
            ],
            allowBtr: true,
          ),
        );
        expect(
          PlPlayerController.resolveMediaKitAudioCandidates(onlyMetaAudio),
          const <String>[
            'https://cdn.example/a-meta-1.m4s',
            'https://cdn.example/a-meta-2.m4s',
          ],
        );
      },
    );

    test(
      'resolveMediaKitVolume keeps 0..100+ media_kit scale for mobile and desktop',
      () {
        expect(
          PlPlayerController.resolveMediaKitVolume(
            isMobile: true,
            mobilePlayerVolume: 100.0,
            desktopVolume: 0.5,
          ),
          100.0,
        );
        expect(
          PlPlayerController.resolveMediaKitVolume(
            isMobile: false,
            mobilePlayerVolume: 100.0,
            desktopVolume: 0.85,
          ),
          closeTo(85.0, 0.001),
        );
        expect(
          PlPlayerController.resolveMediaKitVolume(
            isMobile: true,
            mobilePlayerVolume: -5.0,
            desktopVolume: 0.5,
          ),
          0.0,
        );
      },
    );

    test(
      'buildInitMpvOptions never sets global user-agent/referrer that duplicate Media.httpHeaders',
      () {
        final Map<String, String> opt = PlPlayerController.buildInitMpvOptions(
          videoSync: 'audio',
          isAndroid: false,
          androidAudioOutput: 'audiotrack',
          isMobile: true,
          mobilePlayerVolume: 100.0,
          desktopVolume: 0.5,
          measuresHdrPeak: false,
          isHarmonyTextureOutput: true,
          autosync: '0',
        );
        expect(opt.containsKey('user-agent'), isFalse);
        expect(opt.containsKey('referrer'), isFalse);
        expect(opt.containsKey('mute'), isFalse);
        expect(opt.containsKey('aid'), isFalse);
        expect(opt['volume'], '100.0');
        expect(opt['stream-lavf-o'], 'reconnect=1');
        expect(opt['scale'], 'bilinear');
        expect(opt.containsKey('autosync'), isFalse);

        final Map<String, String> desktopOpt =
            PlPlayerController.buildInitMpvOptions(
              videoSync: 'audio',
              isAndroid: false,
              androidAudioOutput: 'audiotrack',
              isMobile: false,
              mobilePlayerVolume: 100.0,
              desktopVolume: 0.75,
              measuresHdrPeak: true,
              isHarmonyTextureOutput: false,
              autosync: '30',
            );
        expect(desktopOpt.containsKey('user-agent'), isFalse);
        expect(desktopOpt.containsKey('referrer'), isFalse);
        expect(desktopOpt['volume'], '75.0');
        expect(desktopOpt['hdr-compute-peak'], 'yes');
        expect(desktopOpt['autosync'], '30');
        expect(desktopOpt['scale'], isNull);
      },
    );

    test(
      'resolveMediaKitAudioSource prefers non-empty direct audioSource for media_kit cold start',
      () {
        final NetworkSource coldStartSource = NetworkSource(
          videoSource: 'https://cdn.example/v-cold.m4s',
          audioSource: 'https://cdn.example/a-cold.m4s',
          videoCandidates: const <String>['https://cdn.example/v-cold.m4s'],
          audioCandidates: const <String>['https://cdn.example/a-cold.m4s'],
          ohosDashMeta: null,
        );
        expect(
          PlPlayerController.resolveMediaKitAudioSource(coldStartSource),
          'https://cdn.example/a-cold.m4s',
        );
        expect(
          PlPlayerController.resolveMediaKitAudioCandidates(coldStartSource),
          const <String>['https://cdn.example/a-cold.m4s'],
        );
      },
    );

    test(
      'buildMediaKitHttpHeaders includes trailing slash referer and desktop user-agent',
      () {
        final Map<String, String> headers =
            PlPlayerController.buildMediaKitHttpHeaders();
        expect(headers['referer'], 'https://www.bilibili.com/');
        expect(headers['user-agent'], isNotEmpty);
      },
    );

    test(
      'OhosDashSession.close preserves NetworkSource video/audio candidates for media_kit fallback',
      () async {
        final VideoItem dummyVideo = VideoItem.fromJson(
          <String, dynamic>{
            'id': 80,
            'baseUrl': 'https://cdn.example/v.m4s',
            'bandwidth': 4000000,
            'mimeType': 'video/mp4',
            'codecs': 'avc1.640032',
            'width': 1920,
            'height': 1080,
            'SegmentBase': <String, dynamic>{
              'Initialization': '0-650',
              'indexRange': '651-1100',
            },
          },
          null,
        );
        final NetworkSource source = NetworkSource(
          videoSource: 'https://cdn.example/v.m4s',
          audioSource: 'https://cdn.example/a.m4s',
          videoCandidates: const <String>['https://cdn.example/v.m4s'],
          audioCandidates: const <String>['https://cdn.example/a.m4s'],
          ohosDashMeta: OhosDashMeta(
            videoItem: dummyVideo,
            durationMs: 60000,
            videoCandidates: const <String>['https://cdn.example/v.m4s'],
            audioCandidates: const <String>['https://cdn.example/a.m4s'],
            allowBtr: false,
          ),
        );
        final String? manifestUrl = await OhosDashSession.instance.open(
          videoUrls: <Uri>[Uri.parse('https://cdn.example/v.m4s')],
          audioUrls: <Uri>[Uri.parse('https://cdn.example/a.m4s')],
          userAgent: 'TestAgent/1.0',
          manifestBuilder: (Uri v, Uri? a) => buildDashMpdInputHelper(
            v,
            a,
            id: '80',
            codecs: 'avc1.640032',
            width: 1920,
            height: 1080,
            bandwidth: 4000000,
          ),
        );
        expect(manifestUrl, isNotNull);
        await OhosDashSession.instance.close();

        expect(source.videoSource, 'https://cdn.example/v.m4s');
        expect(
          PlPlayerController.resolveMediaKitAudioSource(source),
          'https://cdn.example/a.m4s',
        );
        expect(
          PlPlayerController.resolveMediaKitAudioCandidates(source),
          const <String>['https://cdn.example/a.m4s'],
        );
      },
    );

    test(
      'shouldShowCenterLoading covers initial startup, prepared clear, non-autoPlay/audio-only exemption, and seek buffering',
      () {
        // 1. Initial startup (dataLoading or isInitializing with autoPlay=true) -> unified loading
        expect(
          PlPlayerController.shouldShowCenterLoading(
            dataLoading: true,
            isInitializing: false,
            isBuffering: false,
            isPlaying: false,
            autoPlay: true,
            onlyPlayAudio: false,
          ),
          isTrue,
        );
        expect(
          PlPlayerController.shouldShowCenterLoading(
            dataLoading: false,
            isInitializing: true,
            isBuffering: false,
            isPlaying: false,
            autoPlay: true,
            onlyPlayAudio: false,
          ),
          isTrue,
        );

        // 2. Prepared / playing / error clears isInitializing -> hides loading
        expect(
          PlPlayerController.shouldShowCenterLoading(
            dataLoading: false,
            isInitializing: false,
            isBuffering: false,
            isPlaying: true,
            autoPlay: true,
            onlyPlayAudio: false,
          ),
          isFalse,
        );

        // 3. autoPlay=false (manual play cover) -> never shows loading
        expect(
          PlPlayerController.shouldShowCenterLoading(
            dataLoading: false,
            isInitializing: true,
            isBuffering: false,
            isPlaying: false,
            autoPlay: false,
            onlyPlayAudio: false,
          ),
          isFalse,
        );

        // 4. onlyPlayAudio=true -> never shows loading (even when resuming video)
        expect(
          PlPlayerController.shouldShowCenterLoading(
            dataLoading: true,
            isInitializing: true,
            isResumingVideo: true,
            isBuffering: true,
            isPlaying: true,
            autoPlay: true,
            onlyPlayAudio: true,
          ),
          isFalse,
        );

        // 5. Seek / mid-playback buffering -> preserves loading indicator
        expect(
          PlPlayerController.shouldShowCenterLoading(
            dataLoading: false,
            isInitializing: false,
            isBuffering: true,
            isPlaying: true,
            autoPlay: true,
            onlyPlayAudio: false,
          ),
          isTrue,
        );

        // 6. Foreground resume alignment -> shows unified center loading while playing
        expect(
          PlPlayerController.shouldShowCenterLoading(
            dataLoading: false,
            isInitializing: false,
            isResumingVideo: true,
            isBuffering: false,
            isPlaying: true,
            autoPlay: true,
            onlyPlayAudio: false,
          ),
          isTrue,
        );
      },
    );
  });

  group('OhosBackgroundVideoMuteState & lifecycle', () {
    test('normal background/foreground transition mutes and unmutes video', () {
      DateTime now = DateTime(2026, 12, 3, 12, 0, 0);
      final OhosBackgroundVideoMuteState state = OhosBackgroundVideoMuteState(
        clock: () => now,
      );

      expect(
        OhosBackgroundVideoMuteState.shouldMuteOnLifecycle(
          AppLifecycleState.paused,
          isPipMode: false,
          continuePlayInBackground: true,
          isPlaying: true,
        ),
        isTrue,
      );
      expect(state.enterBackground(isPlaying: true), isTrue);
      state.recordNativeMuteResult(applied: true);
      expect(state.isBackgroundVideoMuted, isTrue);

      now = now.add(const Duration(seconds: 10));
      expect(
        OhosBackgroundVideoMuteState.shouldUnmuteOnLifecycle(
          AppLifecycleState.resumed,
          isPipMode: false,
        ),
        isTrue,
      );
      expect(
        state.resumeForeground(isCurrentlyPlaying: true),
        OhosResumeVideoAction.unmuteMedia,
      );
      expect(state.isBackgroundVideoMuted, isFalse);
    });

    test('background episode switch inherits mute state across sessions', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const MethodChannel channel = MethodChannel(
        'com.oearawa.pilipro/avplayer',
      );
      final List<MethodCall> calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call);
            if (call.method == 'open') return 42;
            return true;
          });
      addTearDown(() {
        OhosAvPlayerController.resetGlobalBackgroundVideoMuteForTest();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final DateTime now = DateTime(2026, 12, 3, 12, 0, 0);
      final OhosBackgroundVideoMuteState machine = OhosBackgroundVideoMuteState(
        clock: () => now,
      );
      expect(machine.enterBackground(isPlaying: true), isTrue);
      machine.recordNativeMuteResult(applied: true);
      expect(machine.inheritForNewSession(autoPlay: true), isTrue);
      expect(machine.isBackgroundVideoMuted, isTrue);
      machine.recordNativeMuteResult(applied: true);
      expect(
        machine.resumeForeground(isCurrentlyPlaying: true),
        OhosResumeVideoAction.unmuteMedia,
      );

      final OhosAvPlayerController first = OhosAvPlayerController();
      await first.open(url: 'http://127.0.0.1/ep1.mpd');
      await first.setVideoMuted(true);
      expect(first.isBackgroundVideoMuted, isTrue);
      await first.release();

      final OhosAvPlayerController second = OhosAvPlayerController();
      await second.open(url: 'http://127.0.0.1/ep2.mpd');
      expect(second.isBackgroundVideoMuted, isTrue);
      await second.setVideoMuted(false);
      expect(second.isBackgroundVideoMuted, isFalse);
      await second.release();

      final List<MethodCall> muteCalls = calls
          .where((MethodCall c) => c.method == 'setVideoMuted')
          .toList();
      expect(muteCalls.length, 2);
      expect((muteCalls[0].arguments as Map)['muted'], isTrue);
      expect((muteCalls[1].arguments as Map)['muted'], isFalse);
    });

    test('PiP mode and transient inactive/hidden states never mute video', () {
      expect(
        OhosBackgroundVideoMuteState.shouldMuteOnLifecycle(
          AppLifecycleState.paused,
          isPipMode: true,
          continuePlayInBackground: true,
          isPlaying: true,
        ),
        isFalse,
      );
      expect(
        OhosBackgroundVideoMuteState.shouldMuteOnLifecycle(
          AppLifecycleState.inactive,
          isPipMode: false,
          continuePlayInBackground: true,
          isPlaying: true,
        ),
        isFalse,
      );
      expect(
        OhosBackgroundVideoMuteState.shouldMuteOnLifecycle(
          AppLifecycleState.hidden,
          isPipMode: false,
          continuePlayInBackground: true,
          isPlaying: true,
        ),
        isFalse,
      );
      expect(
        OhosBackgroundVideoMuteState.shouldUnmuteOnLifecycle(
          AppLifecycleState.paused,
          isPipMode: true,
        ),
        isTrue,
      );
    });

    test('paused state never triggers background mute or fallback seek', () {
      DateTime now = DateTime(2026, 12, 3, 12, 0, 0);
      final OhosBackgroundVideoMuteState state = OhosBackgroundVideoMuteState(
        clock: () => now,
      );
      expect(
        OhosBackgroundVideoMuteState.shouldMuteOnLifecycle(
          AppLifecycleState.paused,
          isPipMode: false,
          continuePlayInBackground: true,
          isPlaying: false,
        ),
        isFalse,
      );
      expect(state.enterBackground(isPlaying: false), isFalse);
      now = now.add(const Duration(seconds: 5));
      expect(
        state.resumeForeground(isCurrentlyPlaying: false),
        OhosResumeVideoAction.none,
      );
    });

    test('unsupported setMediaMuted triggers fallbackSyncSeek only after 1500ms while playing', () {
      DateTime now = DateTime(2026, 12, 3, 12, 0, 0);
      final OhosBackgroundVideoMuteState shortBg = OhosBackgroundVideoMuteState(
        clock: () => now,
      );
      shortBg.enterBackground(isPlaying: true);
      shortBg.recordNativeMuteResult(applied: false);
      now = now.add(const Duration(milliseconds: 1000));
      expect(
        shortBg.resumeForeground(isCurrentlyPlaying: true),
        OhosResumeVideoAction.none,
      );

      final OhosBackgroundVideoMuteState longBg = OhosBackgroundVideoMuteState(
        clock: () => now,
      );
      longBg.enterBackground(isPlaying: true);
      longBg.recordNativeMuteResult(applied: false);
      now = now.add(const Duration(milliseconds: 2000));
      expect(
        longBg.resumeForeground(isCurrentlyPlaying: true),
        OhosResumeVideoAction.fallbackSyncSeek,
      );
    });
  });
}

DashManifestInput buildDashMpdInputHelper(
  Uri videoUrl,
  Uri? audioUrl, {
  required String id,
  required String codecs,
  required int width,
  required int height,
  required int bandwidth,
}) {
  return DashManifestInput(
    durationMs: 60000,
    video: DashTrackInput(
      id: id,
      baseUrl: videoUrl.toString(),
      mimeType: 'video/mp4',
      codecs: codecs,
      width: width,
      height: height,
      bandwidth: bandwidth,
      segmentBase: const DashSegmentBase(
        initialization: '0-999',
        indexRange: '1000-1999',
      ),
    ),
    audio: audioUrl == null
        ? null
        : DashTrackInput(
            id: '30280',
            baseUrl: audioUrl.toString(),
            mimeType: 'audio/mp4',
            codecs: 'mp4a.40.2',
            bandwidth: 192000,
            segmentBase: const DashSegmentBase(
              initialization: '0-500',
              indexRange: '501-999',
            ),
          ),
  );
}
