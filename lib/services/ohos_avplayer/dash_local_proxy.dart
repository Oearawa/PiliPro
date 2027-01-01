import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:PiliPlus/services/ohos_avplayer/dash_mpd_builder.dart';

/// Lightweight loopback HTTP proxy used by HarmonyOS native `AVPlayer` when BTR
/// is disabled. It serves `/manifest.mpd` dynamically and streams `/video` and
/// `/audio` single-threaded while injecting Bilibili `User-Agent` / `Referer`
/// and forwarding `Range` requests across candidate URLs.
class DashPassthroughProxy {
  DashPassthroughProxy({
    required this.userAgent,
    this.referer = 'https://www.bilibili.com/',
    HttpClient Function()? clientFactory,
  }) : _clientFactory = clientFactory ?? _defaultClientFactory;

  final String userAgent;
  final String referer;
  final HttpClient Function() _clientFactory;

  final String _token = _randomToken();
  final Map<String, List<Uri>> _tracks = <String, List<Uri>>{};
  final Set<HttpClient> _activeClients = <HttpClient>{};
  Uint8List? _manifestBytes;
  HttpServer? _server;
  bool _closed = false;

  static HttpClient _defaultClientFactory() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..idleTimeout = const Duration(seconds: 15);

  static String _randomToken() {
    final math.Random random = math.Random.secure();
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < 16; i += 1) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  int get port => _server?.port ?? 0;

  bool get isRunning => _server != null && !_closed;

  Future<String> start({
    required List<Uri> videoUrls,
    required List<Uri> audioUrls,
    required String Function(Uri videoUrl, Uri? audioUrl) manifestBuilder,
  }) async {
    await close();
    _closed = false;
    final List<Uri> videos = _sanitize(videoUrls);
    if (videos.isEmpty) {
      throw StateError('no http(s) video candidates');
    }
    final List<Uri> audios = _sanitize(audioUrls);

    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    if (_closed) {
      await server.close(force: true);
      throw StateError('proxy closed during bind');
    }
    _server = server;
    final String videoPath = '/$_token/video';
    _tracks[videoPath] = videos;
    final Uri videoUri = Uri.parse('http://127.0.0.1:$port$videoPath');

    Uri? audioUri;
    if (audios.isNotEmpty) {
      final String audioPath = '/$_token/audio';
      _tracks[audioPath] = audios;
      audioUri = Uri.parse('http://127.0.0.1:$port$audioPath');
    }

    _manifestBytes = Uint8List.fromList(
      utf8.encode(manifestBuilder(videoUri, audioUri)),
    );

    server.listen(
      (HttpRequest request) => _serve(request).catchError((Object _) {}),
    );
    return 'http://127.0.0.1:$port/$_token/manifest.mpd';
  }

  static List<Uri> _sanitize(List<Uri> raw) => raw
      .where((Uri uri) => uri.scheme == 'http' || uri.scheme == 'https')
      .toSet()
      .toList(growable: false);

  Future<void> _serve(HttpRequest request) async {
    if (_closed) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    if (request.uri.path == '/$_token/manifest.mpd' &&
        _manifestBytes != null) {
      if (request.method != 'GET' && request.method != 'HEAD') {
        request.response.statusCode = HttpStatus.methodNotAllowed;
        await request.response.close();
        return;
      }
      final Uint8List bytes = _manifestBytes!;
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.set(
          HttpHeaders.contentTypeHeader,
          'application/dash+xml; charset=utf-8',
        )
        ..headers.contentLength = bytes.length;
      if (request.method == 'GET') {
        request.response.add(bytes);
      }
      await request.response.close();
      return;
    }

    final List<Uri>? candidates = _tracks[request.uri.path];
    if (candidates == null || candidates.isEmpty) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    if (request.method != 'GET' && request.method != 'HEAD') {
      request.response.statusCode = HttpStatus.methodNotAllowed;
      await request.response.close();
      return;
    }

    final String? rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    final HttpClient client = _clientFactory();
    _activeClients.add(client);
    bool headersSent = false;
    try {
      for (final Uri candidate in candidates) {
        if (_closed) break;
        final HttpClientResponse? upstream = await _openUpstream(
          client,
          method: request.method,
          initialUri: candidate,
          rangeHeader: rangeHeader,
        );
        if (upstream == null) continue;
        if (upstream.statusCode >= 400) {
          await upstream.drain<void>().catchError((Object _) {});
          continue;
        }
        headersSent = true;
        final HttpResponse res = request.response;
        res.statusCode = upstream.statusCode;
        final String? contentType = upstream.headers.value(
          HttpHeaders.contentTypeHeader,
        );
        res.headers.set(
          HttpHeaders.contentTypeHeader,
          (contentType != null && contentType.isNotEmpty)
              ? contentType
              : 'application/octet-stream',
        );
        final String? contentRange = upstream.headers.value(
          HttpHeaders.contentRangeHeader,
        );
        if (contentRange != null) {
          res.headers.set(HttpHeaders.contentRangeHeader, contentRange);
        }
        final String? acceptRanges = upstream.headers.value(
          HttpHeaders.acceptRangesHeader,
        );
        res.headers.set(
          HttpHeaders.acceptRangesHeader,
          acceptRanges ?? 'bytes',
        );
        if (upstream.contentLength >= 0) {
          res.headers.contentLength = upstream.contentLength;
        }
        if (request.method == 'HEAD') {
          await upstream.drain<void>().catchError((Object _) {});
          await res.close();
          return;
        }
        await upstream.forEach((List<int> chunk) {
          if (_closed) throw const HttpException('proxy closed');
          res.add(chunk);
        });
        await res.close();
        return;
      }

      if (!headersSent) {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      }
    } on Object {
      if (!headersSent) {
        try {
          request.response.statusCode = HttpStatus.badGateway;
          await request.response.close();
        } on Object {
          // Client disconnected.
        }
      } else {
        try {
          await request.response.close();
        } on Object {
          // Client disconnected.
        }
      }
    } finally {
      _activeClients.remove(client);
      client.close(force: true);
    }
  }

  Future<HttpClientResponse?> _openUpstream(
    HttpClient client, {
    required String method,
    required Uri initialUri,
    required String? rangeHeader,
  }) async {
    Uri current = initialUri;
    for (int hop = 0; hop < 5; hop += 1) {
      if (_closed) return null;
      try {
        final HttpClientRequest req = await client.openUrl(method, current);
        req.followRedirects = false;
        req.headers.set(HttpHeaders.userAgentHeader, userAgent);
        req.headers.set(HttpHeaders.refererHeader, referer);
        if (rangeHeader != null && rangeHeader.isNotEmpty) {
          req.headers.set(HttpHeaders.rangeHeader, rangeHeader);
        }
        final HttpClientResponse res = await req.close();
        if (res.isRedirect) {
          final String? location = res.headers.value(
            HttpHeaders.locationHeader,
          );
          await res.drain<void>().catchError((Object _) {});
          if (location == null || location.isEmpty) return null;
          current = current.resolve(location);
          continue;
        }
        return res;
      } on Object {
        return null;
      }
    }
    return null;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _tracks.clear();
    _manifestBytes = null;
    for (final HttpClient client in _activeClients.toList()) {
      client.close(force: true);
    }
    _activeClients.clear();
    await _server?.close(force: true);
    _server = null;
  }
}

/// Coordinates the loopback DASH session for HarmonyOS `AVPlayer`, routing
/// through BTR (`openBtr`) when available and falling back to
/// [DashPassthroughProxy] when BTR is off.
class OhosDashSession {
  OhosDashSession._();

  static final OhosDashSession instance = OhosDashSession._();

  DashPassthroughProxy? _passthrough;
  int _sessionToken = 0;

  Future<String?> open({
    required DashManifestInput Function(Uri videoUrl, Uri? audioUrl)
    manifestBuilder,
    required List<Uri> videoUrls,
    required List<Uri> audioUrls,
    required String userAgent,
    Future<String?> Function()? openBtr,
  }) async {
    final int token = ++_sessionToken;
    await _closePassthroughOnly();
    if (token != _sessionToken) return null;
    if (openBtr != null) {
      final String? btrManifest = await openBtr();
      if (token != _sessionToken) {
        return null;
      }
      if (btrManifest != null && btrManifest.isNotEmpty) {
        return btrManifest;
      }
    }
    final DashPassthroughProxy proxy = DashPassthroughProxy(
      userAgent: userAgent,
    );
    _passthrough = proxy;
    try {
      final String url = await proxy.start(
        videoUrls: videoUrls,
        audioUrls: audioUrls,
        manifestBuilder: (Uri video, Uri? audio) =>
            buildDashMpd(manifestBuilder(video, audio)),
      );
      if (token != _sessionToken) {
        await proxy.close();
        if (identical(_passthrough, proxy)) {
          _passthrough = null;
        }
        return null;
      }
      return url;
    } on Object {
      await proxy.close();
      if (identical(_passthrough, proxy)) {
        _passthrough = null;
      }
      return null;
    }
  }

  Future<void> _closePassthroughOnly() async {
    final DashPassthroughProxy? proxy = _passthrough;
    _passthrough = null;
    await proxy?.close();
  }

  Future<void> close() async {
    _sessionToken += 1;
    await _closePassthroughOnly();
  }
}
