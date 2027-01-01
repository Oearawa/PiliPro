import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final akamaiVideo = Uri(
    scheme: 'https',
    host: CDNService.akamai.host,
    path: '/upgcxcode/01/video.m4s',
    queryParameters: const {'hdnts': '1'},
  ).toString();
  final akamaiAudio = Uri(
    scheme: 'https',
    host: CDNService.akamai.host,
    path: '/upgcxcode/01/audio.m4s',
    queryParameters: const {'hdnts': '1'},
  ).toString();
  final bilivideoUrl = Uri(
    scheme: 'https',
    host: CDNService.ali.host,
    path: '/upgcxcode/01/video.m4s',
    queryParameters: const {'os': 'alibv'},
  ).toString();
  final cosov4483 = Uri(
    scheme: 'https',
    host: 'upos-sz-mirrorcosov.bilivideo.com',
    port: 4483,
    path: '/upgcxcode/01/video.m4s',
    queryParameters: const {'os': 'cosovbv', 'upsig': 'cosov-signature'},
  ).toString();
  final cosov = Uri(
    scheme: 'https',
    host: 'upos-sz-mirrorcosov.bilivideo.com',
    path: '/upgcxcode/01/video.m4s',
    queryParameters: const {'os': 'cosovbv', 'upsig': 'cosov-signature'},
  ).toString();
  final aliNormalized = Uri(
    scheme: 'https',
    host: CDNService.ali.host,
    path: '/upgcxcode/01/video.m4s',
    queryParameters: const {'os': 'cosovbv', 'upsig': 'cosov-signature'},
  ).toString();

  test('Akamai bounded range detection', () {
    expect(VideoUtils.isAkamaiUrl(akamaiVideo), isTrue);
    expect(VideoUtils.isAkamaiUrl(bilivideoUrl), isFalse);
    expect(
      VideoUtils.needsAkamaiBoundedRange(akamaiVideo, akamaiAudio),
      isTrue,
    );
    expect(
      VideoUtils.needsAkamaiBoundedRange(akamaiVideo, bilivideoUrl),
      isFalse,
    );
    expect(
      VideoUtils.needsAkamaiBoundedRange(
        bilivideoUrl,
        akamaiAudio,
        onlyAudio: true,
      ),
      isTrue,
    );
  });

  test('UPOS mirror with explicit port keeps signed host for backup', () {
    expect(
      VideoUtils.getCdnUrl(
        [cosov4483],
        defaultCDNService: CDNService.backupUrl,
      ),
      cosov,
    );
    expect(
      VideoUtils.getCdnUrl(
        [cosov4483],
        defaultCDNService: CDNService.ali,
      ),
      aliNormalized,
    );
  });
}
