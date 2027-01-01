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
      expect(
        HttpString.sponsorBlockSpeedTestUrl,
        'https://nkbe.top/bilisponsorblock/speedtest.html',
      );
      expect(
        HttpString.sponsorBlockServerListUrl,
        'https://nkbe.top/bilisponsorblock/servers.v4.json',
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

    test('uptime and ready validators handle JSON numeric double and text', () {
      expect(isValidSponsorBlockUptimeData(1141467.491097724), isTrue);
      expect(isValidSponsorBlockUptimeData(0), isTrue);
      expect(isValidSponsorBlockUptimeData('58116.994203764'), isTrue);
      expect(isValidSponsorBlockUptimeData(' 42 '), isTrue);
      expect(isValidSponsorBlockUptimeData(-1), isFalse);
      expect(isValidSponsorBlockUptimeData(double.nan), isFalse);
      expect(isValidSponsorBlockUptimeData('<html>502</html>'), isFalse);
      expect(isValidSponsorBlockUptimeData(null), isFalse);

      expect(isValidSponsorBlockReadyResponse(200, 'OK'), isTrue);
      expect(isValidSponsorBlockReadyResponse(200, 'ok\n'), isTrue);
      expect(isValidSponsorBlockReadyResponse(567, '<html>WAF</html>'), isFalse);
      expect(isValidSponsorBlockReadyResponse(200, '<html>WAF</html>'), isFalse);
    });

    test('shouldFailoverSponsorBlockStatus skips 200/404 and fails over on network/5xx', () {
      expect(shouldFailoverSponsorBlockStatus(-1), isTrue);
      expect(shouldFailoverSponsorBlockStatus(null), isTrue);
      expect(shouldFailoverSponsorBlockStatus(500), isTrue);
      expect(shouldFailoverSponsorBlockStatus(502), isTrue);
      expect(shouldFailoverSponsorBlockStatus(567), isTrue);
      expect(shouldFailoverSponsorBlockStatus(408), isTrue);
      expect(shouldFailoverSponsorBlockStatus(429), isTrue);

      expect(shouldFailoverSponsorBlockStatus(200), isFalse);
      expect(shouldFailoverSponsorBlockStatus(404), isFalse);
      expect(shouldFailoverSponsorBlockStatus(400), isFalse);
      expect(shouldFailoverSponsorBlockStatus(409), isFalse);
    });

    test('parseSponsorBlockServerCatalog orders IPv4/All before IPv6 and excludes primary', () {
      final list = parseSponsorBlockServerCatalog(
        {
          'servers': [
            {'url': 'https://bsb.prts.cc/', 'ipStack': 'All'},
            {'url': 'https://ipv6-only.example.org', 'ipStack': 'IPv6'},
            {'url': 'https://ipv4-node.example.org/', 'ipStack': 'IPv4'},
          ],
        },
        primaryServer: 'https://bsb.prts.cc',
      );
      expect(list, isNot(contains('https://bsb.prts.cc')));
      expect(list.indexOf('https://ipv4-node.example.org'), lessThan(list.indexOf('https://ipv6-only.example.org')));
      expect(list.first, kDefaultSponsorBlockMirrors.first);
    });

    test('SponsorBlockServerRouter fails over on official failure and recovers after cooldown', () {
      var now = DateTime.utc(2027, 1, 1, 0, 0, 0);
      final router = SponsorBlockServerRouter(
        mirrors: const ['https://mirror1.example.org', 'https://mirror2.example.org'],
        now: () => now,
        primaryCooldown: const Duration(minutes: 5),
      );

      expect(
        router.candidatesForRead('https://bsb.prts.cc'),
        ['https://bsb.prts.cc', 'https://mirror1.example.org', 'https://mirror2.example.org'],
      );

      // Official fails -> mirror2 succeeds
      router.markFailure('https://bsb.prts.cc', primaryServer: 'https://bsb.prts.cc');
      router.markFailure('https://mirror1.example.org', primaryServer: 'https://bsb.prts.cc');
      router.markSuccess('https://mirror2.example.org', primaryServer: 'https://bsb.prts.cc');

      expect(router.activeReadMirrorFor('https://bsb.prts.cc'), 'https://mirror2.example.org');
      expect(
        router.candidatesForRead('https://bsb.prts.cc').first,
        'https://mirror2.example.org',
      );

      // After cooldown expires -> official is tried first again
      now = now.add(const Duration(minutes: 6));
      expect(router.activeReadMirrorFor('https://bsb.prts.cc'), isNull);
      expect(
        router.candidatesForRead('https://bsb.prts.cc').first,
        'https://bsb.prts.cc',
      );

      // Custom self-hosted server never fails over to community mirrors
      expect(
        router.candidatesForRead('https://my-private-bsb.internal'),
        ['https://my-private-bsb.internal'],
      );
    });
  });
}
