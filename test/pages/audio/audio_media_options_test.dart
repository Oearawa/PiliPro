import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/pages/audio/audio_media_options.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final akamaiAudio = Uri(
    scheme: 'https',
    host: CDNService.akamai.host,
    path: '/upgcxcode/01/audio.m4s',
    queryParameters: const {'hdnts': '1'},
  ).toString();
  final aliAudio = Uri(
    scheme: 'https',
    host: CDNService.ali.host,
    path: '/upgcxcode/01/audio.m4s',
    queryParameters: const {'os': 'alibv'},
  ).toString();
  final backupCosov = Uri(
    scheme: 'https',
    host: 'upos-sz-mirrorcosov.bilivideo.com',
    port: 4483,
    path: '/upgcxcode/01/audio.m4s',
    queryParameters: const {'os': 'cosovbv'},
  ).toString();

  test('hasValidAudioUrl rejects null and empty strings', () {
    expect(hasValidAudioUrl(null), isFalse);
    expect(hasValidAudioUrl(''), isFalse);
    expect(hasValidAudioUrl('   '), isFalse);
    expect(hasValidAudioUrl(akamaiAudio), isTrue);
  });

  test('buildAudioMediaHeaders enforces trailing slash on referer', () {
    expect(
      buildAudioMediaHeaders(
        ua: BrowserUa.pc,
        referer: HttpString.baseUrl,
      ),
      {
        'user-agent': BrowserUa.pc,
        'referer': 'https://www.bilibili.com/',
      },
    );
    expect(
      buildAudioMediaHeaders(ua: BrowserUa.pc),
      {
        'user-agent': BrowserUa.pc,
        'referer': 'https://www.bilibili.com/',
      },
    );
    expect(
      buildAudioMediaHeaders(
        ua: BrowserUa.pc,
        referer: 'https://www.bilibili.com/',
      ),
      {
        'user-agent': BrowserUa.pc,
        'referer': 'https://www.bilibili.com/',
      },
    );
  });

  test('buildAudioMediaExtras configures Akamai bounded range and resets for non-Akamai', () {
    final ohosAkamai = buildAudioMediaExtras(
      akamaiAudio,
      baseExtras: const {'lavfi-complex': '"[aid1] loudnorm [ao]"'},
      isHarmony: true,
    );
    expect(ohosAkamai['lavfi-complex'], '"[aid1] loudnorm [ao]"');
    expect(
      ohosAkamai['stream-lavf-o'],
      '$kOhosStreamLavfReconnectOptions,$kAkamaiRequestSizeOption',
    );

    final ohosNonAkamai = buildAudioMediaExtras(
      aliAudio,
      isHarmony: true,
    );
    expect(ohosNonAkamai['stream-lavf-o'], kOhosStreamLavfReconnectOptions);
    expect(ohosNonAkamai['stream-lavf-o'], isNot(contains('request_size=')));

    final nonOhosAkamai = buildAudioMediaExtras(
      akamaiAudio,
      isHarmony: false,
    );
    expect(
      nonOhosAkamai['stream-lavf-o'],
      'reconnect=1,$kAkamaiRequestSizeOption',
    );
  });

  test('buildAudioCandidateUrls keeps primary CDN and deduplicated backups', () {
    VideoUtils.disableAudioCDN = false;
    final candidates = buildAudioCandidateUrls(
      [akamaiAudio, backupCosov, akamaiAudio],
      defaultCDNService: CDNService.ali,
    );
    expect(candidates.length, 3);
    expect(Uri.parse(candidates.first).host, CDNService.ali.host);
    expect(candidates[1], akamaiAudio);
    expect(Uri.parse(candidates[2]).host, 'upos-sz-mirrorcosov.bilivideo.com');
    expect(Uri.parse(candidates[2]).hasPort, isFalse);

    VideoUtils.disableAudioCDN = true;
    final noRewrite = buildAudioCandidateUrls(
      [akamaiAudio, backupCosov],
      defaultCDNService: CDNService.ali,
    );
    expect(noRewrite.first, akamaiAudio);
    expect(noRewrite.length, 2);
  });

  test('isAudioLoadFatalError detects HTTP/open failures', () {
    expect(
      isAudioLoadFatalError('Failed to open https://upos-hz-mirrorakam.akamaized.net/...'),
      isTrue,
    );
    expect(isAudioLoadFatalError('HTTP error 403 Forbidden'), isTrue);
    expect(isAudioLoadFatalError('tcp: Connection refused'), isTrue);
    expect(isAudioLoadFatalError('Audio device underrun'), isFalse);
  });
}
