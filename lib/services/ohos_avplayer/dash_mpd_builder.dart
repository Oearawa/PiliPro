import 'package:PiliPlus/models/video/play/url.dart';

/// Byte range metadata (`SegmentBase` / `Initialization`) for an on-demand
/// ISO BMFF DASH representation.
class DashSegmentBase {
  const DashSegmentBase({
    this.initialization,
    this.indexRange,
  });

  final String? initialization;
  final String? indexRange;

  bool get hasAny =>
      (initialization != null && initialization!.isNotEmpty) ||
      (indexRange != null && indexRange!.isNotEmpty);

  static DashSegmentBase? fromJson(Map<dynamic, dynamic>? raw) {
    if (raw == null || raw.isEmpty) return null;
    final String? init = _nonEmpty(
      raw['Initialization'] ?? raw['initialization'],
    );
    final String? index = _nonEmpty(raw['indexRange'] ?? raw['index_range']);
    if (init == null && index == null) return null;
    return DashSegmentBase(initialization: init, indexRange: index);
  }

  static String? _nonEmpty(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}

/// Metadata for a single video or audio representation inside an `.mpd`.
class DashTrackInput {
  const DashTrackInput({
    required this.id,
    required this.baseUrl,
    required this.mimeType,
    this.codecs,
    this.bandwidth,
    this.width,
    this.height,
    this.frameRate,
    this.sar,
    this.startWithSap,
    this.segmentBase,
  });

  final String id;
  final String baseUrl;
  final String mimeType;
  final String? codecs;
  final int? bandwidth;
  final int? width;
  final int? height;
  final String? frameRate;
  final String? sar;
  final int? startWithSap;
  final DashSegmentBase? segmentBase;

  factory DashTrackInput.fromBaseItem(
    BaseItem item, {
    required String baseUrl,
    required String defaultMimeType,
  }) {
    final String mime = (item.mimeType?.trim().isNotEmpty == true)
        ? item.mimeType!.trim()
        : defaultMimeType;
    return DashTrackInput(
      id: item.id.toString(),
      baseUrl: baseUrl,
      mimeType: mime,
      codecs: item.codecs?.trim().isNotEmpty == true
          ? item.codecs!.trim()
          : null,
      bandwidth: item.bandWidth,
      width: item.width,
      height: item.height,
      frameRate: item.frameRate?.trim().isNotEmpty == true
          ? item.frameRate!.trim()
          : null,
      sar: item.sar?.trim().isNotEmpty == true ? item.sar!.trim() : null,
      startWithSap: item.startWithSap ?? 1,
      segmentBase: DashSegmentBase.fromJson(item.segmentBase),
    );
  }

  DashTrackInput copyWith({String? baseUrl}) {
    return DashTrackInput(
      id: id,
      baseUrl: baseUrl ?? this.baseUrl,
      mimeType: mimeType,
      codecs: codecs,
      bandwidth: bandwidth,
      width: width,
      height: height,
      frameRate: frameRate,
      sar: sar,
      startWithSap: startWithSap,
      segmentBase: segmentBase,
    );
  }
}

/// Input bundle used to build a static ISO/IEC 23009-1 `SegmentBase` MPD.
class DashManifestInput {
  const DashManifestInput({
    required this.durationMs,
    this.minBufferTimeSeconds = 1.5,
    required this.video,
    this.audio,
  });

  final int durationMs;
  final double minBufferTimeSeconds;
  final DashTrackInput video;
  final DashTrackInput? audio;
}

/// Formats milliseconds as an ISO 8601 duration (`PT...`) for MPD attributes.
String formatIso8601Duration(int durationMs) {
  if (durationMs <= 0) return 'PT0S';
  final int totalMs = durationMs;
  final int hours = totalMs ~/ 3600000;
  final int remAfterHours = totalMs % 3600000;
  final int minutes = remAfterHours ~/ 60000;
  final int remMs = remAfterHours % 60000;
  final int wholeSeconds = remMs ~/ 1000;
  final int fracMs = remMs % 1000;

  final StringBuffer sb = StringBuffer('PT');
  if (hours > 0) {
    sb
      ..write(hours)
      ..write('H');
  }
  if (hours > 0 || minutes > 0) {
    sb
      ..write(minutes)
      ..write('M');
  }
  sb.write(wholeSeconds);
  if (fracMs > 0) {
    final String frac = fracMs
        .toString()
        .padLeft(3, '0')
        .replaceFirst(RegExp(r'0+$'), '');
    sb
      ..write('.')
      ..write(frac);
  }
  sb.write('S');
  return sb.toString();
}

/// Escapes special XML characters for attribute values and text nodes.
String escapeXml(String value) {
  return value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}

/// Builds a standard static ISO/IEC 23009-1 `SegmentBase` DASH `.mpd` manifest
/// for one Bilibili video track and an optional audio track.
String buildDashMpd(DashManifestInput input) {
  final String mediaDuration = formatIso8601Duration(input.durationMs);
  final double minBuffer = input.minBufferTimeSeconds > 0
      ? input.minBufferTimeSeconds
      : 1.5;
  final String minBufferStr = formatIso8601Duration(
    (minBuffer * 1000).round(),
  );

  final StringBuffer sb = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
      '<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" '
      'type="static" '
      'mediaPresentationDuration="${escapeXml(mediaDuration)}" '
      'minBufferTime="${escapeXml(minBufferStr)}" '
      'profiles="urn:mpeg:dash:profile:isoff-on-demand:2011">',
    )
    ..writeln(
      '  <Period id="0" duration="${escapeXml(mediaDuration)}">',
    );

  _writeAdaptationSet(
    sb,
    adaptationSetId: 0,
    contentType: 'video',
    track: input.video,
  );
  if (input.audio case final audio?) {
    _writeAdaptationSet(
      sb,
      adaptationSetId: 1,
      contentType: 'audio',
      track: audio,
    );
  }

  sb
    ..writeln('  </Period>')
    ..writeln('</MPD>');
  return sb.toString();
}

void _writeAdaptationSet(
  StringBuffer sb, {
  required int adaptationSetId,
  required String contentType,
  required DashTrackInput track,
}) {
  final int sap = track.startWithSap ?? 1;
  final List<String> adaptAttrs = <String>[
    'id="$adaptationSetId"',
    'contentType="${escapeXml(contentType)}"',
    'mimeType="${escapeXml(track.mimeType)}"',
    'segmentAlignment="true"',
    'startWithSAP="$sap"',
  ];
  if (contentType == 'video' &&
      track.width != null &&
      track.width! > 0 &&
      track.height != null &&
      track.height! > 0) {
    adaptAttrs
      ..add('maxWidth="${track.width}"')
      ..add('maxHeight="${track.height}"');
  }
  sb.writeln('    <AdaptationSet ${adaptAttrs.join(' ')}>');

  final List<String> repAttrs = <String>[
    'id="${escapeXml(track.id)}"',
    'bandwidth="${track.bandwidth != null && track.bandwidth! > 0 ? track.bandwidth : 1}"',
  ];
  if (track.codecs != null && track.codecs!.isNotEmpty) {
    repAttrs.add('codecs="${escapeXml(track.codecs!)}"');
  }
  if (contentType == 'video') {
    if (track.width != null && track.width! > 0) {
      repAttrs.add('width="${track.width}"');
    }
    if (track.height != null && track.height! > 0) {
      repAttrs.add('height="${track.height}"');
    }
    if (track.frameRate != null && track.frameRate!.isNotEmpty) {
      repAttrs.add('frameRate="${escapeXml(track.frameRate!)}"');
    }
    if (track.sar != null && track.sar!.isNotEmpty) {
      repAttrs.add('sar="${escapeXml(track.sar!)}"');
    }
  }
  sb
    ..writeln('      <Representation ${repAttrs.join(' ')}>')
    ..writeln('        <BaseURL>${escapeXml(track.baseUrl)}</BaseURL>');

  final DashSegmentBase? seg = track.segmentBase;
  if (seg != null && seg.hasAny) {
    final String indexAttr =
        seg.indexRange != null && seg.indexRange!.isNotEmpty
        ? ' indexRange="${escapeXml(seg.indexRange!)}"'
        : '';
    if (seg.initialization != null && seg.initialization!.isNotEmpty) {
      sb
        ..writeln('        <SegmentBase$indexAttr>')
        ..writeln(
          '          <Initialization range="${escapeXml(seg.initialization!)}"/>',
        )
        ..writeln('        </SegmentBase>');
    } else {
      sb.writeln('        <SegmentBase$indexAttr/>');
    }
  }

  sb
    ..writeln('      </Representation>')
    ..writeln('    </AdaptationSet>');
}
