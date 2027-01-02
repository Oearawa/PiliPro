// Host-only unit and end-to-end tests for RangeCache and its integration into
// RipperRangeProxy and RipperPlayerBridge.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:PiliPlus/services/thread_ripper/player_bridge.dart';
import 'package:PiliPlus/services/thread_ripper/range_core.dart';
import 'package:PiliPlus/services/thread_ripper/range_proxy.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _seq(int start, int length) =>
    Uint8List.fromList(List<int>.generate(length, (int i) => (start + i) % 251));

class _CountingCdn {
  _CountingCdn(this.source);

  final Uint8List source;
  late HttpServer server;
  int requests = 0;

  Uri get uri => Uri.parse('http://127.0.0.1:${server.port}/media.m4s');

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest request) async {
      requests += 1;
      final HttpResponse response = request.response;
      try {
        final String? header = request.headers.value(HttpHeaders.rangeHeader);
        final RegExpMatch? match = RegExp(
          r'^bytes=(\d+)-(\d+)$',
        ).firstMatch(header ?? '');
        if (match == null) {
          response.statusCode = HttpStatus.badRequest;
          await response.close();
          return;
        }
        final int start = int.parse(match.group(1)!);
        final int end = math.min(int.parse(match.group(2)!), source.length - 1);
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${source.length}',
        );
        response.headers.contentLength = end - start + 1;
        response.add(Uint8List.sublistView(source, start, end + 1));
        await response.close();
      } on Object {
        try {
          await response.close();
        } on Object {
          // Client gone.
        }
      }
    });
  }

  Future<void> close() => server.close(force: true);
}

class _HttpResult {
  _HttpResult(this.status, this.bytes, this.headers);

  final int status;
  final Uint8List bytes;
  final HttpHeaders headers;
}

Future<_HttpResult> _fetch(
  HttpClient client,
  Uri uri, {
  String method = 'GET',
  String? range,
}) async {
  final HttpClientRequest request = await client.openUrl(method, uri);
  if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
  final HttpClientResponse response = await request.close();
  final BytesBuilder builder = BytesBuilder(copy: false);
  await for (final List<int> chunk in response) {
    builder.add(chunk);
  }
  return _HttpResult(response.statusCode, builder.takeBytes(), response.headers);
}

void main() {
  group('RangeCache unit', () {
    test('uses 48 MiB mobile/HarmonyOS default budget', () {
      expect(defaultRangeCacheLimitBytes, 48 * 1024 * 1024);
      final RangeCache cache = RangeCache();
      expect(cache.limitBytes, 48 * 1024 * 1024);
      expect(cache.size, 0);
    });

    test('deduplicates overlapping intervals and fills gaps only once', () {
      final RangeCache cache = RangeCache(limitBytes: 64)
        // 1-4 (4 bytes), then 2-5 (4 bytes, overlaps 2-4): stored once -> 5 bytes.
        ..put('v', 1, _seq(1, 4), 20);
      expect(cache.size, 4);
      cache.put('v', 2, _seq(2, 4), 20);
      expect(cache.size, 5);

      final RangeCacheHit? hit = cache.get('v', 1, 5);
      expect(hit, isNotNull);
      expect(hit!.total, 20);
      expect(hit.bytes, _seq(1, 5));

      // Re-putting a completely covered sub-range stores 0 extra bytes.
      cache.put('v', 2, _seq(2, 3), 20);
      expect(cache.size, 5);

      // Multi-gap filling: add 8-9, then put 0-11 to fill 0-0, 6-7, 10-11.
      cache.put('v', 8, _seq(8, 2), 20);
      expect(cache.size, 7);
      cache.put('v', 0, _seq(0, 12), 20);
      expect(cache.size, 12);

      final RangeCacheHit? full = cache.get('v', 0, 11);
      expect(full, isNotNull);
      expect(full!.bytes, _seq(0, 12));
    });

    test('multi-piece contiguous hit works and partial miss does not mutate LRU', () {
      final RangeCache cache = RangeCache(limitBytes: 8)
        // Store two non-contiguous pieces: [0..3] (older) and [6..9] (newer).
        ..put('v', 0, _seq(0, 4), 20)
        ..put('v', 6, _seq(6, 4), 20);
      expect(cache.size, 8);

      // Partial miss (late gap at 4..5) must return null AND NOT touch [0..3].
      expect(cache.get('v', 0, 7), isNull);
      // Early gap miss also returns null.
      expect(cache.get('v', 4, 9), isNull);

      // Adding 4 bytes must evict the untouched oldest piece [0..3], keeping [6..9].
      cache.put('v', 10, _seq(10, 4), 20);
      expect(cache.size, 8);
      expect(cache.get('v', 0, 3), isNull);

      // Now [6..9] and [10..13] are contiguous across two pieces!
      final RangeCacheHit? spanning = cache.get('v', 7, 12);
      expect(spanning, isNotNull);
      expect(spanning!.total, 20);
      expect(spanning.bytes, _seq(7, 6));
    });

    test('exact single-piece hit returns an independent copy', () {
      final RangeCache cache = RangeCache(limitBytes: 64);
      final Uint8List input = _seq(10, 5);
      cache.put('v', 0, input, 10);

      // Mutating caller input after put must not corrupt cache.
      input[0] ^= 0xff;
      final RangeCacheHit? hit1 = cache.get('v', 0, 4);
      expect(hit1, isNotNull);
      expect(hit1!.bytes, _seq(10, 5));

      // Mutating returned buffer from exact hit must not corrupt cache.
      hit1.bytes[2] ^= 0xff;
      final RangeCacheHit? hit2 = cache.get('v', 0, 4);
      expect(hit2, isNotNull);
      expect(hit2!.bytes, _seq(10, 5));
    });

    test('evicts single oldest piece and multiple pieces in LRU order', () {
      // Single-piece steady-state eviction.
      final RangeCache steady = RangeCache(limitBytes: 8)
        ..put('a', 0, _seq(0, 4), 16)
        ..put('b', 0, _seq(10, 4), 16);
      // Touch 'a' so 'b' becomes the least recently used.
      expect(steady.get('a', 0, 3)!.bytes, _seq(0, 4));
      steady.put('c', 0, _seq(20, 4), 16);
      expect(steady.size, 8);
      expect(steady.get('b', 0, 3), isNull);
      expect(steady.get('a', 0, 3)!.bytes, _seq(0, 4));
      expect(steady.get('c', 0, 3)!.bytes, _seq(20, 4));

      // Multi-piece batch eviction across multiple files.
      final RangeCache batch = RangeCache(limitBytes: 10)
        ..put('a', 0, _seq(0, 2), 16) // LRU #1
        ..put('a', 2, _seq(2, 2), 16) // LRU #2
        ..put('b', 0, _seq(10, 2), 16) // LRU #3
        ..put('b', 2, _seq(12, 2), 16); // LRU #4
      expect(batch.size, 8);

      // Putting 8 bytes brings total to 16 -> must evict 6 bytes (#1, #2, #3).
      batch.put('c', 0, _seq(30, 8), 16);
      expect(batch.size, 10);
      expect(batch.get('a', 0, 1), isNull);
      expect(batch.get('a', 2, 3), isNull);
      expect(batch.get('b', 0, 1), isNull);
      expect(batch.get('b', 2, 3)!.bytes, _seq(12, 2));
      expect(batch.get('c', 0, 7)!.bytes, _seq(30, 8));
    });

    test('file total change drops stale cached pieces', () {
      final RangeCache cache = RangeCache(limitBytes: 64)
        ..put('v', 0, _seq(0, 4), 10)
        ..put('v', 6, _seq(6, 4), 10);
      expect(cache.size, 8);

      cache.put('v', 0, _seq(100, 2), 20);
      expect(cache.size, 2);
      expect(cache.get('v', 6, 9), isNull);
      expect(cache.get('v', 0, 3), isNull);
      final RangeCacheHit? hit = cache.get('v', 0, 1);
      expect(hit, isNotNull);
      expect(hit!.total, 20);
      expect(hit.bytes, _seq(100, 2));
    });

    test('clear resets size and invalid inputs are ignored', () {
      final RangeCache zero = RangeCache(limitBytes: 0)
        ..put('v', 0, _seq(0, 4), 10);
      expect(zero.size, 0);

      final RangeCache cache = RangeCache(limitBytes: 8)
        ..put('v', 0, Uint8List(0), 10) // empty
        ..put('v', 0, _seq(0, 9), 20) // exceeds limitBytes
        ..put('v', 0, _seq(0, 4), 0) // non-positive total
        ..put('v', 0, _seq(0, 4), maxSafeInteger + 1) // unsafe total
        ..put('v', -1, _seq(0, 4), 10) // negative start
        ..put('v', 8, _seq(0, 4), 10); // end >= total
      expect(cache.size, 0);

      cache.put('v', 0, _seq(0, 4), 10);
      expect(cache.size, 4);
      expect(cache.get('v', -1, 2), isNull);
      expect(cache.get('v', 3, 1), isNull);
      expect(cache.get('v', 0, 10), isNull);

      cache.clear();
      expect(cache.size, 0);
      expect(cache.get('v', 0, 3), isNull);
    });
  });

  group('RangeCache integration', () {
    late Uint8List videoSource;
    late Uint8List audioSource;
    late _CountingCdn videoCdn;
    late _CountingCdn audioCdn;
    late HttpClient client;

    setUp(() async {
      videoSource = Uint8List.fromList(
        List<int>.generate(260000, (int i) => (i * 41 + 11) % 251),
      );
      audioSource = Uint8List.fromList(
        List<int>.generate(96000, (int i) => (i * 19 + 5) % 251),
      );
      videoCdn = _CountingCdn(videoSource);
      audioCdn = _CountingCdn(audioSource);
      await videoCdn.start();
      await audioCdn.start();
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await RipperPlayerBridge.instance.close();
      await videoCdn.close();
      await audioCdn.close();
    });

    test(
      'RipperRangeProxy serves repeated and sub-range requests from cache '
      'with zero network requests or telemetry callbacks, and clears on close',
      () async {
        final RipperRangeProxy proxy = RipperRangeProxy(
          concurrency: 4,
          userAgent: 'cache-proxy-test',
          cacheLimitBytes: 2 * 1024 * 1024,
        );
        int delivered = 0;
        int activity = 0;
        int statusEvents = 0;
        proxy
          ..setDeliveryListener((int bytes) => delivered += bytes)
          ..setActivityListener((int bytes) => activity += bytes)
          ..setHttpStatusListener((int status) => statusEvents += 1);
        await proxy.start();
        try {
          final Uri media = proxy.register(<Uri>[videoCdn.uri]);

          // First request populates cache via network.
          final _HttpResult first = await _fetch(
            client,
            media,
            range: 'bytes=0-199999',
          );
          expect(first.status, HttpStatus.partialContent);
          expect(first.bytes, videoSource.sublist(0, 200000));
          expect(videoCdn.requests, greaterThan(0));
          expect(delivered, greaterThan(0));
          expect(activity, greaterThan(0));
          expect(proxy.cacheBytes, 200000);

          final int reqAfterFirst = videoCdn.requests;
          final int deliveredAfterFirst = delivered;
          final int activityAfterFirst = activity;
          final int statusAfterFirst = statusEvents;

          // Second request for the exact same range must hit memory cache.
          final _HttpResult second = await _fetch(
            client,
            media,
            range: 'bytes=0-199999',
          );
          expect(second.status, HttpStatus.partialContent);
          expect(second.bytes, videoSource.sublist(0, 200000));

          // Third request for a sub-range across multiple cached pieces.
          final _HttpResult sub = await _fetch(
            client,
            media,
            range: 'bytes=12345-187654',
          );
          expect(sub.status, HttpStatus.partialContent);
          expect(sub.bytes, videoSource.sublist(12345, 187655));

          // Zero additional HTTP requests and zero downloader callbacks!
          expect(videoCdn.requests, reqAfterFirst);
          expect(delivered, deliveredAfterFirst);
          expect(activity, activityAfterFirst);
          expect(statusEvents, statusAfterFirst);
        } finally {
          await proxy.close();
        }
        expect(proxy.cacheBytes, 0);
      },
    );

    test(
      'RipperPlayerBridge caches ranges, exposes cacheBytes in diagnostics, '
      'and releases memory on open() switch and close()',
      () async {
        final RipperPlayerBridge bridge = RipperPlayerBridge.instance;
        final bool opened = await bridge.open(
          videoUrls: <Uri>[videoCdn.uri],
          audioUrls: <Uri>[audioCdn.uri],
          settings: const RipperSettings(concurrency: 4),
          userAgent: 'cache-bridge-test',
          cacheLimitBytes: 2 * 1024 * 1024,
        );
        expect(opened, isTrue);
        expect(bridge.cacheBytes, 0);
        expect(bridge.diagnostics()?['cacheBytes'], 0);

        // First full video fetch populates cache and advances deliveredBytes.
        final _HttpResult v1 = await _fetch(
          client,
          Uri.parse(bridge.proxiedVideoUrl),
        );
        expect(v1.status, HttpStatus.ok);
        expect(v1.bytes, videoSource);
        expect(bridge.deliveredBytes, greaterThan(0));
        expect(bridge.cacheBytes, videoSource.length);
        expect(bridge.diagnostics()?['cacheBytes'], videoSource.length);

        final int videoRequestsAfterFirst = videoCdn.requests;
        final int deliveredAfterFirst = bridge.deliveredBytes;

        // Repeat full range + sub-range hits cache: 0 CDN requests, 0 delivered increase.
        final _HttpResult v2 = await _fetch(
          client,
          Uri.parse(bridge.proxiedVideoUrl),
        );
        expect(v2.bytes, videoSource);
        final _HttpResult vSub = await _fetch(
          client,
          Uri.parse(bridge.proxiedVideoUrl),
          range: 'bytes=50000-150000',
        );
        expect(vSub.status, HttpStatus.partialContent);
        expect(vSub.bytes, videoSource.sublist(50000, 150001));
        expect(videoCdn.requests, videoRequestsAfterFirst);
        expect(bridge.deliveredBytes, deliveredAfterFirst);

        // Audio track caches independently without colliding with video.
        final _HttpResult a1 = await _fetch(
          client,
          Uri.parse(bridge.proxiedAudioUrl),
        );
        expect(a1.bytes, audioSource);
        expect(bridge.cacheBytes, videoSource.length + audioSource.length);
        expect(
          bridge.diagnostics()?['cacheBytes'],
          videoSource.length + audioSource.length,
        );
        final int audioRequestsAfterFirst = audioCdn.requests;
        final _HttpResult a2 = await _fetch(
          client,
          Uri.parse(bridge.proxiedAudioUrl),
          range: 'bytes=1000-20000',
        );
        expect(a2.bytes, audioSource.sublist(1000, 20001));
        expect(audioCdn.requests, audioRequestsAfterFirst);

        // Source/episode switch closes old proxy and starts with 0 cached bytes.
        final bool reopened = await bridge.open(
          videoUrls: <Uri>[videoCdn.uri],
          audioUrls: const <Uri>[],
          auto: false,
          cacheLimitBytes: 1024 * 1024,
        );
        expect(reopened, isTrue);
        expect(bridge.cacheBytes, 0);
        expect(bridge.diagnostics()?['mode'], 'manual');
        expect(bridge.diagnostics()?['cacheBytes'], 0);

        // Populate manual session cache, then close() must drop cacheBytes to 0.
        await _fetch(
          client,
          Uri.parse(bridge.proxiedVideoUrl),
          range: 'bytes=0-16383',
        );
        expect(bridge.cacheBytes, 16384);
        expect(bridge.diagnostics()?['cacheBytes'], 16384);

        await bridge.close();
        expect(bridge.cacheBytes, 0);
        expect(bridge.diagnostics(), isNull);
      },
    );
  });
}
