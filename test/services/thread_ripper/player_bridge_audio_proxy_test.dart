import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:PiliPlus/services/thread_ripper/player_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

void _writeRangeResponse(HttpRequest req, Uint8List payload) {
  final String? header = req.headers.value(HttpHeaders.rangeHeader);
  final RegExpMatch? match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(header ?? '');
  if (match == null) {
    req.response
      ..statusCode = HttpStatus.ok
      ..headers.contentLength = payload.length
      ..add(payload);
    return;
  }
  final int start = int.parse(match.group(1)!);
  final int end = math.min(int.parse(match.group(2)!), payload.length - 1);
  req.response
    ..statusCode = HttpStatus.partialContent
    ..headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes $start-$end/${payload.length}',
    )
    ..headers.contentLength = end - start + 1
    ..add(Uint8List.sublistView(payload, start, end + 1));
}

void main() {
  test(
    'RipperPlayerBridge keeps video and single-concurrency audio proxy coexisting with full headers & CDN fallback',
    () async {
      final HttpServer upstream = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => upstream.close(force: true));

      final Uint8List videoBytes = Uint8List.fromList(List<int>.filled(64, 0x41));
      final Uint8List audioBytes = Uint8List.fromList(List<int>.filled(32, 0x42));
      final List<String> videoReferers = <String>[];
      final List<String> audioReferers = <String>[];
      final List<String> audioUas = <String>[];

      upstream.listen((HttpRequest req) async {
        if (req.uri.path == '/video.m4s') {
          videoReferers.add(req.headers.value(HttpHeaders.refererHeader) ?? '');
          _writeRangeResponse(req, videoBytes);
          await req.response.close();
        } else if (req.uri.path == '/audio-403.m4s') {
          audioReferers.add(req.headers.value(HttpHeaders.refererHeader) ?? '');
          audioUas.add(req.headers.value(HttpHeaders.userAgentHeader) ?? '');
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
        } else if (req.uri.path == '/audio-ok.m4s') {
          audioReferers.add(req.headers.value(HttpHeaders.refererHeader) ?? '');
          audioUas.add(req.headers.value(HttpHeaders.userAgentHeader) ?? '');
          _writeRangeResponse(req, audioBytes);
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final String base = 'http://127.0.0.1:${upstream.port}';
      final bool started = await RipperPlayerBridge.instance.open(
        videoUrls: <Uri>[Uri.parse('$base/video.m4s')],
        audioUrls: <Uri>[
          Uri.parse('$base/audio-403.m4s'),
          Uri.parse('$base/audio-ok.m4s'),
        ],
        userAgent: 'TestAgent/1.0',
        auto: false,
        audioMaxConcurrency: 1,
      );
      expect(started, isTrue);
      addTearDown(() => RipperPlayerBridge.instance.close());

      final String vUrl = RipperPlayerBridge.instance.proxiedVideoUrl;
      final String aUrl = RipperPlayerBridge.instance.proxiedAudioUrl;
      expect(vUrl, startsWith('http://127.0.0.1:'));
      expect(aUrl, startsWith('http://127.0.0.1:'));
      expect(vUrl, isNot(equals(aUrl)));

      final HttpClient client = HttpClient();
      addTearDown(client.close);

      final HttpClientRequest aReq = await client.getUrl(Uri.parse(aUrl));
      final HttpClientResponse aRes = await aReq.close();
      final List<int> aBytes = await aRes.fold<List<int>>(
        <int>[],
        (List<int> acc, List<int> chunk) => acc..addAll(chunk),
      );
      expect(aRes.statusCode, HttpStatus.ok);
      expect(aBytes.length, 32);

      final HttpClientRequest vReq = await client.getUrl(Uri.parse(vUrl));
      final HttpClientResponse vRes = await vReq.close();
      final List<int> vBytes = await vRes.fold<List<int>>(
        <int>[],
        (List<int> acc, List<int> chunk) => acc..addAll(chunk),
      );
      expect(vRes.statusCode, HttpStatus.ok);
      expect(vBytes.length, 64);

      expect(videoReferers, contains('https://www.bilibili.com/'));
      expect(audioReferers, everyElement('https://www.bilibili.com/'));
      expect(audioUas, everyElement('TestAgent/1.0'));
    },
  );
}
