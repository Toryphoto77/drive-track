/// 国内优先更新通道测试（UpdateConfig.domestic）。
///
/// 覆盖：
/// - 配置值：jsDelivr 清单地址、回落 GitHub 地址均指向
///   Toryphoto77/drive-track（旧账号链接已清掉）；
/// - 仓库根 update-manifest.json：当前已发布版 1.8.4+5004、apkUrl 指向 CloudBase
///   国内 CDN（GitHub Release 地址保留在 apks.&lt;abi&gt;.url 兜底）；
/// - 本地 HttpServer 编排：清单成功时不走回落；清单失败时回落
///   GitHub 接口；两路都失败时返回 error、绝不谎称最新。
/// 不发真实网络请求（jsDelivr 可达性由沙箱 curl 另行核对）。

import 'dart:convert';
import 'dart:io';

import 'package:drive_track/update_service.dart';
import 'package:flutter_test/flutter_test.dart';

Future<HttpServer> _server(
    Future<void> Function(HttpRequest req) handler) async {
  final server = await HttpServer.bind('127.0.0.1', 0);
  server.listen((req) async {
    try {
      await handler(req);
    } catch (_) {
      try {
        req.response.statusCode = 500;
        await req.response.close();
      } catch (_) {}
    }
  });
  return server;
}

void main() {
  group('domestic config', () {
    test('manifest first is jsDelivr, fallback is corrected GitHub repo',
        () {
      const c = UpdateConfig.domestic();
      expect(c.manifestUrl,
          'https://6472-drive-track-d6gpv6d2863f6eabe-1527215761.tcb.qcloud.la/update-manifest.json');
      expect(c.manifestMirrors,
          const ['https://cdn.jsdelivr.net/gh/Toryphoto77/drive-track@main/update-manifest.json']);
      expect(c.fallbackGithubUrl,
          'https://api.github.com/repos/Toryphoto77/drive-track/releases/latest');
      expect(c.githubReleases, isFalse);
      expect(c.isConfigured, isTrue);
      expect(c.manifestUrl, isNot(contains('wangtao969')));
      expect(c.fallbackGithubUrl, isNot(contains('wangtao969')));
    });

    test('githubReleases config points at corrected repo', () {
      const c = UpdateConfig.githubReleases();
      expect(c.manifestUrl,
          'https://api.github.com/repos/Toryphoto77/drive-track/releases/latest');
      expect(c.manifestUrl, isNot(contains('wangtao969')));
    });

    test('repo-root update-manifest.json lists current release', () {
      final file = File('update-manifest.json');
      expect(file.existsSync(), isTrue);
      final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      // 版本从 pubspec 单一来源读：发版时清单在门禁之后生成，写死版本号
      // 会在下一次构建时误报（1.8.6 通用包补发时就踩到过）。
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final m = RegExp(r'^version:\s*([^+]*)\+(\d+)', multiLine: true)
          .firstMatch(pubspec)!;
      final name = m.group(1)!;
      final code = int.parse(m.group(2)!);
      // TEST 自用版只递增本机版本号，不推公开更新清单；公开清单仍指向
      // 最近一次正式版。此时要求清单版本更低，且包名与正式版基线一致。
      final isTestBuild = name.contains('-test');
      final publishedName = isTestBuild ? json['versionName'] as String : name;
      if (isTestBuild) {
        // TEST 版可能跨小版本迭代，公开清单只需是最近的正式版基线。
        expect(publishedName, isNot(contains('-test')));
        expect(code, greaterThan(json['versionCode'] as int));
      } else {
        expect(json['versionName'], name);
        expect(json['versionCode'], code);
      }
      final apkUrl = json['apkUrl'] as String;
      expect(apkUrl, contains('/apk/$publishedName/'));
      expect(apkUrl, endsWith('.apk'));
      final apks = json['apks'] as Map<String, dynamic>;
      // 三个 ABI 都要有可安装包；通用包模式下它们指向同一个文件，
      // 分架构模式下各指向自己的文件，两种都算合法。
      final urls = <String>{};
      for (final abi in const ['arm64-v8a', 'armeabi-v7a', 'x86_64']) {
        final url = apks[abi]['url'] as String;
        expect(url, contains('/download/v$publishedName/'));
        urls.add(url);
      }
      expect(urls.length, anyOf(1, 3),
          reason: '要么三个 ABI 共享一个通用包，要么各有分架构包');
      expect(json['notes'], isA<String>());
    });
  });

  group('check with local server', () {
    test('manifest success returns available and never hits fallback',
        () async {
      var githubHits = 0;
      final server = await _server((req) async {
        if (req.uri.path == '/manifest.json') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'versionName': '1.8.5',
            'versionCode': 5005,
            'apkUrl': 'https://example.invalid/app.apk',
            'notes': 'test',
          }));
        } else {
          githubHits++;
          req.response.statusCode = 404;
        }
        await req.response.close();
      });
      try {
        final base = 'http://127.0.0.1:${server.port}';
        final r = await UpdateService.check(
          config: UpdateConfig(
            manifestUrl: '$base/manifest.json',
            fallbackGithubUrl: '$base/releases/latest',
          ),
        );
        expect(r.status, UpdateCheckStatus.available);
        expect(r.remoteVersionName, '1.8.5');
        expect(r.remoteVersionCode, 5005);
        expect(r.downloadUrl, 'https://example.invalid/app.apk');
        expect(githubHits, 0);
      } finally {
        await server.close(force: true);
      }
    });

    test('primary manifest failure falls through to the mirror', () async {
      var mirrorHits = 0;
      final server = await _server((req) async {
        if (req.uri.path == '/primary.json') {
          req.response.statusCode = 500;
        } else if (req.uri.path == '/mirror.json') {
          mirrorHits++;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'versionName': '1.8.5',
            'versionCode': 5005,
            'apkUrl': 'https://example.invalid/app.apk',
          }));
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });
      try {
        final base = 'http://127.0.0.1:${server.port}';
        final r = await UpdateService.check(
          config: UpdateConfig(
            manifestUrl: '$base/primary.json',
            manifestMirrors: ['$base/mirror.json'],
          ),
        );
        expect(r.status, UpdateCheckStatus.available);
        expect(r.remoteVersionCode, 5005);
        expect(mirrorHits, 1);
      } finally {
        await server.close(force: true);
      }
    });

    test('manifest up to date returns upToDate without fallback', () async {
      var githubHits = 0;
      final server = await _server((req) async {
        if (req.uri.path == '/manifest.json') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'versionName': '1.7.7',
            'versionCode': 76,
            'apkUrl': 'https://example.invalid/app.apk',
          }));
        } else {
          githubHits++;
          req.response.statusCode = 404;
        }
        await req.response.close();
      });
      try {
        final base = 'http://127.0.0.1:${server.port}';
        final r = await UpdateService.check(
          config: UpdateConfig(
            manifestUrl: '$base/manifest.json',
            fallbackGithubUrl: '$base/releases/latest',
          ),
        );
        expect(r.status, UpdateCheckStatus.upToDate);
        expect(githubHits, 0);
      } finally {
        await server.close(force: true);
      }
    });

    test('manifest failure falls back to GitHub releases', () async {
      final server = await _server((req) async {
        if (req.uri.path == '/manifest.json') {
          req.response.statusCode = 500;
        } else {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'tag_name': 'v1.8.5',
            'body': 'fallback notes',
            'assets': [
              {
                'name': 'DriveTrack-v1.8.5-release-arm64-v8a.apk',
                'browser_download_url': 'https://example.invalid/v185.apk',
              },
            ],
          }));
        }
        await req.response.close();
      });
      try {
        final base = 'http://127.0.0.1:${server.port}';
        final r = await UpdateService.check(
          config: UpdateConfig(
            manifestUrl: '$base/manifest.json',
            fallbackGithubUrl: '$base/releases/latest',
          ),
        );
        expect(r.status, UpdateCheckStatus.available);
        expect(r.remoteVersionName, '1.8.5');
        expect(r.downloadUrl, 'https://example.invalid/v185.apk');
      } finally {
        await server.close(force: true);
      }
    });

    test('both channels failing returns error, never upToDate', () async {
      final server = await _server((req) async {
        req.response.statusCode = 500;
        await req.response.close();
      });
      try {
        final base = 'http://127.0.0.1:${server.port}';
        final r = await UpdateService.check(
          config: UpdateConfig(
            manifestUrl: '$base/manifest.json',
            fallbackGithubUrl: '$base/releases/latest',
          ),
        );
        expect(r.status, UpdateCheckStatus.error);
      } finally {
        await server.close(force: true);
      }
    });
  });
}
