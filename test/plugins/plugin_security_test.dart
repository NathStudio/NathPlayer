import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nathplayer/plugins/plugin_manifest.dart';
import 'package:nathplayer/plugins/plugin_models.dart';
import 'package:nathplayer/plugins/plugin_network.dart';
import 'package:nathplayer/plugins/plugin_package.dart';

Map<String, dynamic> _manifest({
  Map<String, dynamic>? permissions,
  Map<String, dynamic> extra = const {},
}) => {
  'apiVersion': 1,
  'id': 'com.example.demo',
  'name': 'Demo',
  'version': '1.0.0',
  'author': 'Someone',
  'license': 'MIT',
  'description': 'A demo plugin.',
  'entry': 'plugin.js',
  'capabilities': ['search', 'stream'],
  'permissions':
      permissions ??
      {
        'network': ['api.example.com', '*.cdn.example.com'],
        'storage': true,
      },
  ...extra,
};

Uint8List _zip(Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _package({
  Map<String, dynamic>? manifest,
  Map<String, List<int>> extraFiles = const {},
  String script = 'host.register({});',
}) {
  return _zip({
    'manifest.json': utf8.encode(jsonEncode(manifest ?? _manifest())),
    'plugin.js': utf8.encode(script),
    ...extraFiles,
  });
}

void main() {
  group('manifest', () {
    test('accepts a valid manifest', () {
      final manifest = PluginManifest.fromJson(_manifest());
      expect(manifest.id, 'com.example.demo');
      expect(manifest.allowsHost('api.example.com'), isTrue);
      expect(manifest.allowsHost('a.cdn.example.com'), isTrue);
      expect(manifest.allowsHost('cdn.example.com'), isFalse);
      expect(manifest.allowsHost('evil.com'), isFalse);
      expect(manifest.allowsHost('api.example.com.evil.com'), isFalse);
    });

    test('rejects unknown fields and permissions', () {
      expect(
        () => PluginManifest.fromJson(_manifest(extra: {'autoUpdate': true})),
        throwsA(isA<PluginException>()),
      );
      expect(
        () => PluginManifest.fromJson(
          _manifest(permissions: {'network': <String>[], 'files': true}),
        ),
        throwsA(isA<PluginException>()),
      );
    });

    test('rejects dangerous network rules', () {
      for (final rule in [
        '*',
        '*.com',
        'localhost',
        '127.0.0.1',
        '192.168.1.5',
        'example.com:8080',
        'https://example.com',
        'exa mple.com',
        '',
      ]) {
        expect(
          () => PluginManifest.fromJson(
            _manifest(
              permissions: {
                'network': [rule],
              },
            ),
          ),
          throwsA(isA<PluginException>()),
          reason: 'rule "$rule" must be refused',
        );
      }
    });

    test('rejects wrong api version, id and entry', () {
      for (final bad in [
        {'apiVersion': 2},
        {'id': 'Demo'},
        {'id': 'demo'},
        {'entry': '../plugin.js'},
        {'entry': 'plugin.exe'},
        {'version': '1.0'},
        {'capabilities': <String>[]},
        {
          'capabilities': ['root'],
        },
      ]) {
        expect(
          () => PluginManifest.fromJson({..._manifest(), ...bad}),
          throwsA(isA<PluginException>()),
          reason: '$bad must be refused',
        );
      }
    });

    test('rejects control and bidi characters that could spoof the UI', () {
      expect(
        () => PluginManifest.fromJson(
          _manifest(extra: {'name': 'Safe‮evil'}),
        ),
        throwsA(isA<PluginException>()),
      );
    });

    test('permission fingerprint changes when permissions change', () {
      final a = PluginManifest.fromJson(_manifest());
      final b = PluginManifest.fromJson(
        _manifest(
          permissions: {
            'network': ['api.example.com', '*.cdn.example.com', 'new.site.org'],
            'storage': true,
          },
        ),
      );
      expect(a.permissionFingerprint, isNot(b.permissionFingerprint));
    });
  });

  group('package', () {
    test('parses a valid package and pins its hash', () {
      final bytes = _package();
      final package = PluginPackage.parse(bytes);
      expect(package.manifest.name, 'Demo');
      expect(package.script, 'host.register({});');
      expect(package.sha256Hex, hasLength(64));
      expect(PluginPackage.parse(bytes).sha256Hex, package.sha256Hex);
    });

    test('rejects non-zip, empty and oversized files', () {
      expect(
        () => PluginPackage.parse(Uint8List.fromList([1, 2, 3])),
        throwsA(isA<PluginException>()),
      );
      expect(
        () => PluginPackage.parse(Uint8List(0)),
        throwsA(isA<PluginException>()),
      );
      expect(
        () => PluginPackage.parse(Uint8List(3 * 1024 * 1024)),
        throwsA(isA<PluginException>()),
      );
    });

    test('rejects path traversal and unexpected files', () {
      for (final name in ['../evil.js', 'sub/dir.js', '.hidden', 'run.exe']) {
        expect(
          () => PluginPackage.parse(
            _package(
              extraFiles: {
                name: [1],
              },
            ),
          ),
          throwsA(isA<PluginException>()),
          reason: '"$name" must be refused',
        );
      }
    });

    test('rejects a missing manifest or entry', () {
      expect(
        () => PluginPackage.parse(
          _zip({
            'plugin.js': [1],
          }),
        ),
        throwsA(isA<PluginException>()),
      );
      expect(
        () => PluginPackage.parse(
          _zip({'manifest.json': utf8.encode(jsonEncode(_manifest()))}),
        ),
        throwsA(isA<PluginException>()),
      );
    });

    test('rejects an oversized script', () {
      expect(
        () => PluginPackage.parse(
          _package(script: 'x' * (PluginPackageLimits.maxScriptBytes + 1)),
        ),
        throwsA(isA<PluginException>()),
      );
    });
  });

  group('network policy', () {
    final manifest = PluginManifest.fromJson(_manifest());

    test('only https URLs on declared hosts are accepted', () {
      expect(
        validatePluginUrl('https://api.example.com/search?q=a', manifest).host,
        'api.example.com',
      );
      for (final url in [
        'http://api.example.com/',
        'https://evil.com/',
        'https://api.example.com.evil.com/',
        'https://user:pw@api.example.com/',
        'https://api.example.com:8443/',
        'https://127.0.0.1/',
        'https://[::1]/',
        'ftp://api.example.com/',
        'file:///etc/passwd',
        'javascript:alert(1)',
        '//api.example.com/',
        'https://api.example.com./',
      ]) {
        expect(
          () => validatePluginUrl(url, manifest),
          throwsA(isA<PluginException>()),
          reason: '$url must be refused',
        );
      }
    });

    test('private, loopback and special addresses are not public', () {
      for (final ip in [
        '127.0.0.1',
        '10.1.2.3',
        '172.16.0.1',
        '172.31.255.255',
        '192.168.0.10',
        '169.254.169.254',
        '100.64.0.1',
        '0.0.0.0',
        '224.0.0.1',
        '255.255.255.255',
        '::1',
        '::',
        'fe80::1',
        'fc00::1',
        'fd12:3456::1',
        '::ffff:127.0.0.1',
        '::ffff:192.168.1.1',
        '2002:c0a8:0101::1',
        '64:ff9b::7f00:1',
      ]) {
        expect(
          isPublicAddress(InternetAddress(ip)),
          isFalse,
          reason: '$ip must be refused',
        );
      }
    });

    test('ordinary public addresses are accepted', () {
      for (final ip in ['8.8.8.8', '1.1.1.1', '93.184.216.34', '2606:4700::1']) {
        expect(isPublicAddress(InternetAddress(ip)), isTrue, reason: ip);
      }
    });

    test('a host that resolves to a private address is refused', () async {
      final http = PluginHttp(
        manifest,
        resolver: (_) async => [InternetAddress('192.168.1.1')],
      );
      await expectLater(
        http.request(method: 'GET', url: 'https://api.example.com/'),
        throwsA(isA<PluginException>()),
      );
    });

    test('mixed public and private answers are refused (rebinding)', () async {
      final http = PluginHttp(
        manifest,
        resolver: (_) async => [
          InternetAddress('93.184.216.34'),
          InternetAddress('10.0.0.1'),
        ],
      );
      await expectLater(
        http.request(method: 'GET', url: 'https://api.example.com/'),
        throwsA(isA<PluginException>()),
      );
    });

    test('forbidden methods, headers and big bodies are refused', () async {
      final http = PluginHttp(
        manifest,
        resolver: (_) async => [InternetAddress('93.184.216.34')],
      );
      await expectLater(
        http.request(method: 'DELETE', url: 'https://api.example.com/'),
        throwsA(isA<PluginException>()),
      );
      await expectLater(
        http.request(
          method: 'POST',
          url: 'https://api.example.com/',
          body: 'x' * (PluginNetworkLimits.maxRequestBodyBytes + 1),
        ),
        throwsA(isA<PluginException>()),
      );
    });

    test('rate limit stops request floods', () async {
      final http = PluginHttp(
        manifest,
        resolver: (_) async => [InternetAddress('10.0.0.1')],
      );
      var refused = 0;
      for (var i = 0; i < PluginNetworkLimits.maxRequestsPerMinute + 5; i++) {
        try {
          await http.request(method: 'GET', url: 'https://api.example.com/');
        } on PluginException catch (e) {
          if (e.message.contains('rate limit')) refused++;
        }
      }
      expect(refused, greaterThan(0));
    });
  });

  group('plugin output validation', () {
    final manifest = PluginManifest.fromJson(_manifest());

    test('keeps good songs and drops malformed ones', () {
      final good = PluginSong.fromJson({
        'id': 'abc-123',
        'title': '  Hello\u0007 World ',
        'artist': 'Me',
        'duration': 200,
        'image': 'https://api.example.com/a.jpg',
      }, manifest);
      expect(good, isNotNull);
      expect(good!.title, 'Hello World');
      expect(good.songId, 'com.example.demo~abc-123');
      expect(splitSongId(good.songId)?.rawId, 'abc-123');

      for (final bad in [
        null,
        'text',
        {'title': 'no id'},
        {'id': 'bad id!', 'title': 'x'},
        {'id': '../../x', 'title': 'x'},
        {'id': 'ok'},
      ]) {
        expect(PluginSong.fromJson(bad, manifest), isNull, reason: '$bad');
      }
    });

    test('images must be https on a declared host', () {
      PluginSong? song(Object? image) => PluginSong.fromJson({
        'id': 'a',
        'title': 'x',
        'image': image,
      }, manifest);
      expect(song('https://api.example.com/a.jpg')!.imageUrl, isNotNull);
      expect(song('https://evil.com/a.jpg')!.imageUrl, isNull);
      expect(song('http://api.example.com/a.jpg')!.imageUrl, isNull);
      expect(song('https://192.168.1.1/a.jpg')!.imageUrl, isNull);
    });

    test('stream urls are validated and headers filtered', () {
      final stream = PluginStream.fromJson({
        'url': 'https://a.cdn.example.com/s.mp3',
        'headers': {
          'User-Agent': 'x',
          'Cookie': 'steal=me',
          'Authorization': 'secret',
          'Referer': 'https://api.example.com/',
        },
        'bitrate': 128,
      }, manifest);
      expect(stream, isNotNull);
      expect(stream!.headers.keys, unorderedEquals(['user-agent', 'referer']));
      expect(
        PluginStream.fromJson({'url': 'https://evil.com/s.mp3'}, manifest),
        isNull,
      );
      expect(
        PluginStream.fromJson({'url': 'http://a.cdn.example.com/s'}, manifest),
        isNull,
      );
    });

    test('suggestions are cleaned and capped', () {
      final out = cleanSuggestions([
        for (var i = 0; i < 30; i++) 'item $i',
        42,
        null,
      ]);
      expect(out, hasLength(10));
    });
  });
}
