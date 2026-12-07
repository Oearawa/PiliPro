import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/utils/sponsor_block_server.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SponsorBlock server migration & normalization', () {
    test('default sponsorBlockBaseUrl points to community server without trailing slash', () {
      expect(HttpString.sponsorBlockBaseUrl, 'https://bsb.prts.cc');
      expect(HttpString.sponsorBlockWebUrl, 'https://bsb.prts.cc/');
      expect(
        HttpString.sponsorBlockPluginRepoUrl,
        'https://github.com/BilibiliSponsorBlock/plugin',
      );
      expect(
        HttpString.sponsorBlockServerRepoUrl,
        'https://github.com/BilibiliSponsorBlock/server',
      );
    });

    test('migrates legacy bsbsb.top variants to community default', () {
      const legacyVariants = [
        'https://www.bsbsb.top',
        'https://www.bsbsb.top/',
        'http://www.bsbsb.top',
        'http://www.bsbsb.top///',
        'https://bsbsb.top',
        'https://bsbsb.top/',
        'http://bsbsb.top',
        'bsbsb.top',
        'www.bsbsb.top/',
        '  HTTPS://WWW.BSBSB.TOP/  ',
      ];

      for (final legacy in legacyVariants) {
        final result = migrateSponsorBlockServer(legacy);
        expect(result.migrated, isTrue, reason: 'Failed for $legacy');
        expect(
          result.server,
          'https://bsb.prts.cc',
          reason: 'Failed for $legacy',
        );
      }
    });

    test('preserves custom or self-hosted server addresses without overwriting', () {
      const customServers = [
        'https://bsb.prts.cc',
        'https://custom.sponsor.example.com',
        'https://my.bsbsb.top.mirror.org',
        'http://192.168.1.10:8080',
        'https://example.com/bsb/',
      ];

      for (final custom in customServers) {
        final result = migrateSponsorBlockServer(custom);
        expect(result.migrated, isFalse, reason: 'Should not migrate $custom');
        expect(result.server, custom, reason: 'Should preserve $custom');
      }
    });

    test('null or empty stored value falls back to default without marking migrated', () {
      expect(
        migrateSponsorBlockServer(null),
        (server: 'https://bsb.prts.cc', migrated: false),
      );
      expect(
        migrateSponsorBlockServer('   '),
        (server: 'https://bsb.prts.cc', migrated: false),
      );
    });

    test('normalizeSponsorBlockServer strips trailing slashes and whitespace', () {
      expect(
        normalizeSponsorBlockServer('https://bsb.prts.cc/'),
        'https://bsb.prts.cc',
      );
      expect(
        normalizeSponsorBlockServer('  https://example.com/bsb///  '),
        'https://example.com/bsb',
      );
      expect(
        normalizeSponsorBlockServer(''),
        'https://bsb.prts.cc',
      );
    });
  });
}
