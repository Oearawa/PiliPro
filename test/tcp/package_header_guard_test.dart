import 'dart:typed_data';

import 'package:PiliPlus/tcp/live.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _buildHeader({
  required int totalSize,
  required int headerSize,
  int protocolVer = 1,
  int operationCode = 3,
  int seq = 1,
  int extraBytes = 0,
}) {
  final bytes = Uint8List(16 + extraBytes);
  ByteData.sublistView(bytes)
    ..setUint32(0, totalSize, Endian.big)
    ..setUint16(4, headerSize, Endian.big)
    ..setUint16(6, protocolVer, Endian.big)
    ..setUint32(8, operationCode, Endian.big)
    ..setUint32(12, seq, Endian.big);
  return bytes;
}

void main() {
  test('rejects frames shorter than 16 bytes without throwing', () {
    for (var len = 0; len < 16; len++) {
      expect(PackageHeaderRes.fromBytesData(Uint8List(len)), isNull);
    }
  });

  test('rejects invalid headerSize or totalSize', () {
    expect(
      PackageHeaderRes.fromBytesData(
        _buildHeader(totalSize: 16, headerSize: 12),
      ),
      isNull,
    );
    expect(
      PackageHeaderRes.fromBytesData(
        _buildHeader(totalSize: 32, headerSize: 24),
      ),
      isNull,
    );
    expect(
      PackageHeaderRes.fromBytesData(
        _buildHeader(totalSize: 12, headerSize: 16),
      ),
      isNull,
    );
  });

  test('parses valid 16-byte header', () {
    final res = PackageHeaderRes.fromBytesData(
      _buildHeader(totalSize: 32, headerSize: 16, seq: 42),
    );
    expect(res, isNotNull);
    expect(res!.totalSize, 32);
    expect(res.headerSize, 16);
    expect(res.seq, 42);
  });
}
