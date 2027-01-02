// Port of Bilibili-thread-ripper `src/range-core.js` (MIT).
// Upstream: https://github.com/MrTangLuyao/Bilibili-thread-ripper
//
// This file is pure Dart: no Flutter, no third-party packages. It only keeps
// the parsing / splitting / URL helpers so the rest of the port can be diffed
// against the JavaScript source one function at a time.
//
// JS counterpart map:
//   parseByteRange      -> parseByteRange
//   parseRangeHeader    -> parseRange
//   parseContentRange   -> parseContentRange
//   splitRange          -> splitRange
//   concatChunks        -> concatChunks
//   createRangeCache    -> RangeCache
//   isBilibiliMediaUrl  -> isBilibiliMediaUrl
//   normalizeCdnHost    -> normalizeCdnHost
//   normalizeSettings   -> normalizeSettings / RipperSettings

import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

/// `Number.MAX_SAFE_INTEGER` from the JavaScript source. Dart ints are 64-bit,
/// but the upstream validation still refuses values JavaScript could not keep
/// exact, so the same inputs are rejected here.
const int maxSafeInteger = 9007199254740991;

/// `MEDIA_SUFFIX_RE`: Bilibili DASH/FLV media files only.
final RegExp mediaSuffixPattern = RegExp(
  r'\.(?:m4s|mp4|flv)$',
  caseSensitive: false,
);

/// `MEDIA_HOST_RE`: the signed download addresses are only ever sent to these.
final RegExp mediaHostPattern = RegExp(
  r'(?:^|\.)(?:bilivideo\.(?:com|cn|net)|akamaized\.net|szbdyd\.com|'
  r'hdslb\.com|xycdn\.com|mountaintoys\.cn|nexusedgeio\.com|ahdohpiechei\.com)$',
  caseSensitive: false,
);

final RegExp _byteRangePattern = RegExp(r'^(\d+)-(\d+)$');
final RegExp _rangeHeaderPattern = RegExp(
  r'^bytes=(\d+)-(\d+)$',
  caseSensitive: false,
);
final RegExp _contentRangePattern = RegExp(
  r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
  caseSensitive: false,
);
final RegExp _hostPattern = RegExp(
  r'^[a-z\d](?:[a-z\d-]*[a-z\d])?(?:\.[a-z\d](?:[a-z\d-]*[a-z\d])?)+$',
);

/// One byte span, `start` and `end` inclusive.
///
/// `total` is set by [parseContentRange] and `null` for a plain request range,
/// matching the JS object `{ start, end, length }` plus the `total` that
/// `parseContentRange` adds.
class ByteRange {
  const ByteRange(this.start, this.end, {this.total});

  final int start;
  final int end;

  /// File length announced by `Content-Range`, or `null` when unknown.
  final int? total;

  /// `end - start + 1`.
  int get length => end - start + 1;

  bool get isValid => start >= 0 && end >= start && end <= maxSafeInteger;

  /// JS `{ start, end, length }` with an optional total.
  Map<String, int?> toJson() => {
    'start': start,
    'end': end,
    'total': total,
    'length': length,
  };

  @override
  bool operator ==(Object other) =>
      other is ByteRange &&
      other.start == start &&
      other.end == end &&
      other.total == total;

  @override
  int get hashCode => Object.hash(start, end, total);

  @override
  String toString() => 'ByteRange($start-$end/${total ?? '*'})';
}

/// Port of `parseByteRange(value)`: strictly `"start-end"`.
ByteRange? parseByteRange(String? value) {
  if (value == null) return null;
  final Match? match = _byteRangePattern.firstMatch(value.trim());
  if (match == null) return null;
  final int? start = int.tryParse(match.group(1)!);
  final int? end = int.tryParse(match.group(2)!);
  if (start == null || end == null) return null;
  if (start > maxSafeInteger || end > maxSafeInteger) return null;
  if (end < start) return null;
  return ByteRange(start, end);
}

/// Port of `parseRangeHeader(value)`: `"bytes=start-end"`.
///
/// The upstream helper only accepts a bounded range. Open-ended and suffix
/// ranges are a player concern and live in `range_proxy.dart`.
ByteRange? parseRange(String? value) {
  if (value == null) return null;
  final Match? match = _rangeHeaderPattern.firstMatch(value.trim());
  if (match == null) return null;
  return parseByteRange('${match.group(1)}-${match.group(2)}');
}

/// Port of `parseContentRange(value)`: `"bytes start-end/total"`.
///
/// Returns `null` for a malformed header, an `end < start` pair, or a total
/// that does not sit past `end`. `*` total becomes `null`.
ByteRange? parseContentRange(String? value) {
  if (value == null) return null;
  final Match? match = _contentRangePattern.firstMatch(value.trim());
  if (match == null) return null;
  final int? start = int.tryParse(match.group(1)!);
  final int? end = int.tryParse(match.group(2)!);
  if (start == null || end == null) return null;
  if (start > maxSafeInteger || end > maxSafeInteger) return null;
  if (end < start) return null;
  final String totalText = match.group(3)!;
  final int? total = totalText == '*' ? null : int.tryParse(totalText);
  if (totalText != '*' && total == null) return null;
  if (total != null && (total > maxSafeInteger || total <= end)) return null;
  return ByteRange(start, end, total: total);
}

/// Port of `splitRange(start, end, concurrency, minChunkBytes)`.
///
/// The span is cut into at most `concurrency` (and at most 512) pieces, each at
/// least `minChunkBytes` whenever the span is long enough. Pieces are
/// contiguous and cover the whole span; the remainder is spread over the first
/// pieces, exactly like the JavaScript implementation.
///
/// Upstream defaults to 128 KiB, but `normalizeSettings` always passes 64 KiB;
/// this port keeps 64 KiB to match the value the downloader actually uses.
///
/// One native deviation: a span shorter than `minChunkBytes` is still split
/// when the caller asked for several connections. Upstream would keep such a
/// span whole to save round trips; here the only spans that short are probes
/// and tiny tails, and keeping the requested concurrency makes the split rules
/// predictable. Large ranges follow the upstream formula unchanged.
List<ByteRange> splitRange(
  int start,
  int end,
  int concurrency, [
  int minChunkBytes = 64 * 1024,
]) {
  if (start < 0) throw ArgumentError.value(start, 'start', 'must be >= 0');
  if (end < start) {
    throw ArgumentError.value(end, 'end', 'must be >= start');
  }
  final int length = end - start + 1;
  final int limit = math.max(1, math.min(512, concurrency));
  final int minimum = math.max(1, minChunkBytes);
  // Upstream: count = min(limit, ceil(length / minimum)), so a span shorter
  // than one chunk stays whole. The native proxy also splits a span shorter
  // than `minimum` when the caller asked for several connections: the only
  // such spans are probes and tiny tails, and keeping the requested
  // concurrency makes the split rules predictable for callers and tests.
  final int btrCount = math.max(1, math.min(limit, (length / minimum).ceil()));
  final int count = length < minimum
      ? math.max(1, math.min(limit, length))
      : btrCount;
  final int base = length ~/ count;
  final int remainder = length % count;
  final List<ByteRange> pieces = <ByteRange>[];
  int cursor = start;
  for (int index = 0; index < count; index += 1) {
    final int size = base + (index < remainder ? 1 : 0);
    pieces.add(ByteRange(cursor, cursor + size - 1));
    cursor += size;
  }
  return pieces;
}

/// Port of `concatChunks(chunks, expectedLength)`.
///
/// Throws [RangeError] when the chunks overflow the expected length or do not
/// fill it, so a broken transfer can never be mistaken for media data.
Uint8List concatChunks(Iterable<List<int>> chunks, int expectedLength) {
  final Uint8List output = Uint8List(expectedLength);
  int offset = 0;
  for (final List<int> chunk in chunks) {
    if (offset + chunk.length > expectedLength) {
      throw RangeError('chunk exceeds target length');
    }
    output.setRange(offset, offset + chunk.length, chunk);
    offset += chunk.length;
  }
  if (offset != expectedLength) {
    throw RangeError('chunk length mismatch: $offset/$expectedLength');
  }
  return output;
}

/// Default mobile / HarmonyOS in-memory range cache limit (48 MiB).
///
/// Desktop upstream uses 256 MiB; mobile/HarmonyOS keeps the cache strictly
/// within a 32-64 MiB memory budget and clears it on source switch or close.
const int defaultRangeCacheLimitBytes = 48 * 1024 * 1024;

/// A verified cache hit returning an independent byte copy and file length.
typedef RangeCacheHit = ({Uint8List bytes, int total});

class _CachedPiece {
  _CachedPiece({
    required this.key,
    required this.start,
    required this.end,
    required this.bytes,
  });

  final String key;
  final int start;
  final int end;
  final Uint8List bytes;
}

class _CachedFile {
  _CachedFile(this.total);

  final int total;
  final List<_CachedPiece> pieces = <_CachedPiece>[];
}

/// Port of `createRangeCache(limitBytes)` (upstream `5b64ed962`).
///
/// Keeps downloaded byte ranges in memory per file key without overlapping
/// intervals: new bytes only fill gaps, so `1-4` then `2-5` are held once.
/// Requests are answered only when cached pieces cover the entire requested
/// range; otherwise `null` is returned without mutating LRU order or
/// allocating an output buffer. Past [limitBytes], least-recently-used pieces
/// are evicted first. Bytes go in and come out as independent copies.
class RangeCache {
  RangeCache({int limitBytes = defaultRangeCacheLimitBytes})
    : _limit = limitBytes > 0 ? limitBytes : 0;

  final int _limit;
  final Map<String, _CachedFile> _files = <String, _CachedFile>{};

  // LinkedHashSet iteration is LRU order. Pieces touched together enter in
  // byte order.
  final LinkedHashSet<_CachedPiece> _lru = LinkedHashSet<_CachedPiece>();
  int _size = 0;

  /// Maximum total bytes retained across all cached files.
  int get limitBytes => _limit;

  /// Total bytes currently held across all cached files.
  int get size => _size;

  void _drop(String key) {
    final _CachedFile? file = _files.remove(key);
    if (file == null) return;
    for (final _CachedPiece piece in file.pieces) {
      _size -= piece.bytes.length;
      _lru.remove(piece);
    }
  }

  // Non-overlapping pieces are sorted by both start and end.
  static int _firstAt(List<_CachedPiece> pieces, int start) {
    int low = 0;
    int high = pieces.length;
    while (low < high) {
      final int mid = (low + high) ~/ 2;
      if (pieces[mid].end < start) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  void _evict() {
    if (_size <= _limit) return;
    Set<String>? affected;
    while (_size > _limit && _lru.isNotEmpty) {
      final _CachedPiece piece = _lru.first;
      _lru.remove(piece);
      _size -= piece.bytes.length;
      // At steady state a new segment often displaces just one old segment.
      if (affected == null && _size <= _limit) {
        final _CachedFile? file = _files[piece.key];
        if (file != null) {
          final List<_CachedPiece> pieces = file.pieces;
          final int index = _firstAt(pieces, piece.start);
          if (index < pieces.length && identical(pieces[index], piece)) {
            pieces.removeAt(index);
          }
          if (pieces.isEmpty) _files.remove(piece.key);
        }
        return;
      }
      affected ??= <String>{};
      affected.add(piece.key);
    }
    if (affected == null) return;
    // Compact each affected file once, even when a large put displaced many
    // pieces.
    for (final String key in affected) {
      final _CachedFile? file = _files[key];
      if (file == null) continue;
      file.pieces.retainWhere(_lru.contains);
      if (file.pieces.isEmpty) _files.remove(key);
    }
  }

  /// Returns an independent copy of `[start, end]` (inclusive) and the file's
  /// total length, or `null` if any byte in the range is missing.
  RangeCacheHit? get(String key, int start, int end) {
    final _CachedFile? file = _files[key];
    if (file == null || start < 0 || end < start || end >= file.total) {
      return null;
    }
    final List<_CachedPiece> pieces = file.pieces;
    final int first = _firstAt(pieces, start);
    // Check coverage before allocating or changing recency, even for a late
    // gap.
    if (first == pieces.length || pieces[first].start > start) return null;
    final _CachedPiece hit = pieces[first];
    if (hit.start == start && hit.end == end) {
      // Caller owns its buffer copy.
      final Uint8List bytes = Uint8List.fromList(hit.bytes);
      _lru
        ..remove(hit)
        ..add(hit);
      return (bytes: bytes, total: file.total);
    }
    int last = first;
    while (pieces[last].end < end) {
      if (last + 1 >= pieces.length ||
          pieces[last + 1].start != pieces[last].end + 1) {
        return null;
      }
      last += 1;
    }
    final Uint8List output = Uint8List(end - start + 1);
    for (int i = first; i <= last; i += 1) {
      final _CachedPiece piece = pieces[i];
      final int from = math.max(start, piece.start);
      final int to = math.min(end, piece.end);
      output.setRange(
        from - start,
        to - start + 1,
        piece.bytes,
        from - piece.start,
      );
      _lru
        ..remove(piece)
        ..add(piece);
    }
    return (bytes: output, total: file.total);
  }

  /// Stores missing byte gaps of `[start, start + bytes.length - 1]` for [key].
  void put(String key, int start, Uint8List bytes, int total) {
    if (_limit <= 0 ||
        bytes.isEmpty ||
        bytes.length > _limit ||
        total <= 0 ||
        total > maxSafeInteger ||
        start < 0 ||
        start > total - bytes.length) {
      return;
    }
    final int end = start + bytes.length - 1;
    _CachedFile? file = _files[key];
    // Another length is another file: what was kept of the old one is no use.
    if (file != null && file.total != total) {
      _drop(key);
      file = null;
    }
    if (file == null) {
      file = _CachedFile(total);
      _files[key] = file;
    }
    final List<_CachedPiece> pieces = file.pieces;
    final int first = pieces.isEmpty || pieces.last.end < start
        ? pieces.length
        : _firstAt(pieces, start);
    final List<(int, int)> gaps = <(int, int)>[];
    int at = start;
    for (int i = first; i < pieces.length; i += 1) {
      final _CachedPiece piece = pieces[i];
      if (piece.start > end) break;
      if (piece.start > at) gaps.add((at, piece.start - 1));
      at = math.max(at, piece.end + 1);
      if (at > end) break;
    }
    if (at <= end) gaps.add((at, end));
    if (gaps.isEmpty) return;
    for (final (int from, int to) in gaps) {
      final _CachedPiece piece = _CachedPiece(
        key: key,
        start: from,
        end: to,
        bytes: bytes.sublist(from - start, to - start + 1),
      );
      // A single gap needs one insertion. Several gaps are appended in byte
      // order and sorted together to avoid repeated splices.
      if (gaps.length == 1 && first < pieces.length) {
        pieces.insert(_firstAt(pieces, from), piece);
      } else {
        pieces.add(piece);
      }
      _lru.add(piece);
      _size += to - from + 1;
    }
    if (gaps.length > 1) {
      pieces.sort(
        (_CachedPiece a, _CachedPiece b) => a.start.compareTo(b.start),
      );
    }
    _evict();
  }

  /// Drops all cached files and pieces immediately.
  void clear() {
    _files.clear();
    _lru.clear();
    _size = 0;
  }
}

/// Port of `isBilibiliMediaUrl(value)`.
///
/// https, a media suffix, and a host on Bilibili's media whitelist. Anything
/// else keeps native behavior and is never proxied.
bool isBilibiliMediaUrl(Object? value) {
  if (value == null) return false;
  final Uri? uri = value is Uri ? value : Uri.tryParse(value.toString());
  if (uri == null) return false;
  if (uri.scheme != 'https') return false;
  if (!mediaSuffixPattern.hasMatch(uri.path)) return false;
  return mediaHostPattern.hasMatch(uri.host);
}

/// Port of `normalizeCdnHost(value)`.
///
/// Accepts a bare host or a full URL and returns the lower-case host only when
/// it is on Bilibili's media whitelist. Signed addresses must never be sent to
/// a server picked from arbitrary text.
String? normalizeCdnHost(String? value) {
  final String text = (value ?? '').trim().toLowerCase();
  if (text.isEmpty || text.length > 253) return null;
  final RegExp schemePattern = RegExp(r'^[a-z][a-z\d+.-]*://');
  final Uri? uri = Uri.tryParse(
    schemePattern.hasMatch(text) ? text : 'https://$text',
  );
  final String host = uri?.host ?? '';
  if (!_hostPattern.hasMatch(host)) return null;
  if (!mediaHostPattern.hasMatch(host)) return null;
  return host;
}

/// Runtime settings mirroring `normalizeSettings`.
///
/// Only the fields the downloader needs in this stage; the browser-only ones
/// (theme, floating button, live, notices) are intentionally absent.
class RipperSettings {
  const RipperSettings({
    this.enabled = true,
    this.concurrency = 8,
    this.minChunkBytes = 64 * 1024,
    this.firstByteTimeout = const Duration(milliseconds: 5500),
    this.stallTimeout = const Duration(seconds: 4),
    this.attemptTimeout = const Duration(seconds: 15),
    this.hedgeDelay = const Duration(milliseconds: 900),
    this.maxRounds = 3,
  });

  final bool enabled;

  /// Thread budget, one of `[4, 8, 16, 32, 64, 128]` upstream.
  final int concurrency;
  final int minChunkBytes;
  final Duration firstByteTimeout;
  final Duration stallTimeout;
  final Duration attemptTimeout;
  final Duration hedgeDelay;
  final int maxRounds;

  static const List<int> allowedConcurrency = <int>[
    2,
    4,
    6,
    8,
    12,
    16,
    24,
    32,
    48,
    64,
  ];

  RipperSettings copyWith({int? concurrency, int? minChunkBytes}) =>
      RipperSettings(
        enabled: enabled,
        concurrency: concurrency ?? this.concurrency,
        minChunkBytes: minChunkBytes ?? this.minChunkBytes,
        firstByteTimeout: firstByteTimeout,
        stallTimeout: stallTimeout,
        attemptTimeout: attemptTimeout,
        hedgeDelay: hedgeDelay,
        maxRounds: maxRounds,
      );

  @override
  String toString() =>
      'RipperSettings(concurrency: $concurrency, minChunk: $minChunkBytes)';
}

/// Port of `normalizeSettings(input)` for the subset this stage uses.
///
/// Unknown or out-of-range concurrency falls back to 8, matching upstream.
RipperSettings normalizeSettings([Map<String, Object?>? input]) {
  final Map<String, Object?> source = input ?? const <String, Object?>{};
  final Object? raw = source['concurrency'];
  final int requested = raw is num ? raw.truncate() : 8;
  final int concurrency = RipperSettings.allowedConcurrency.contains(requested)
      ? requested
      : 8;
  final Object? rawChunk = source['minChunkBytes'];
  final int minChunkBytes = rawChunk is num && rawChunk > 0
      ? rawChunk.truncate()
      : 64 * 1024;
  return RipperSettings(
    enabled: source['enabled'] != false,
    concurrency: concurrency,
    minChunkBytes: minChunkBytes,
  );
}
