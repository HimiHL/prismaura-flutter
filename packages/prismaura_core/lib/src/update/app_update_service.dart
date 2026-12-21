import 'dart:io';

import 'package:dio/dio.dart';

/// Platform target for picking the right GitHub Release asset.
enum UpdatePlatformTarget {
  windows,
  macos,
  android,
  other,
}

class ReleaseAssetInfo {
  const ReleaseAssetInfo({
    required this.name,
    required this.rawDownloadUrl,
    required this.proxiedDownloadUrl,
    this.sizeBytes = 0,
  });

  final String name;
  final String rawDownloadUrl;
  final String proxiedDownloadUrl;
  final int sizeBytes;
}

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.tagName,
    required this.hasUpdate,
    required this.releasePageUrl,
    this.releaseNotes = '',
    this.asset,
  });

  final String currentVersion;
  final String latestVersion;
  final String tagName;
  final bool hasUpdate;
  final String releasePageUrl;
  final String releaseNotes;
  final ReleaseAssetInfo? asset;
}

class UpdateCancelToken {
  final CancelToken _inner = CancelToken();
  bool get isCancelled => _inner.isCancelled;
  void cancel([String reason = 'user_cancelled']) {
    if (!_inner.isCancelled) _inner.cancel(reason);
  }
}

/// Checks GitHub Releases for `HimiHL/prismaura-flutter` and routes downloads
/// through `https://gh-proxy.com/` for fast access in mainland China.
class AppUpdateService {
  AppUpdateService({
    Dio? dio,
    this.repo = defaultRepo,
    this.proxyBase = defaultProxyBase,
  }) : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 15),
              headers: const {
                'Accept': 'application/vnd.github+json',
                'User-Agent': 'PrismAura-Updater',
              },
            ));

  static const String defaultRepo = 'HimiHL/prismaura-flutter';
  static const String defaultProxyBase = 'https://gh-proxy.com/';

  final Dio _dio;
  final String repo;
  final String proxyBase;

  static UpdatePlatformTarget detectCurrentPlatform() {
    if (Platform.isWindows) return UpdatePlatformTarget.windows;
    if (Platform.isMacOS) return UpdatePlatformTarget.macos;
    if (Platform.isAndroid) return UpdatePlatformTarget.android;
    return UpdatePlatformTarget.other;
  }

  /// Wraps a GitHub download URL with [proxyBase] (`https://gh-proxy.com/`).
  static String proxifyGithubUrl(
    String url, {
    String proxyBase = defaultProxyBase,
  }) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return trimmed;
    final cleanProxy = proxyBase.endsWith('/') ? proxyBase : '$proxyBase/';
    if (trimmed.startsWith(cleanProxy)) return trimmed;
    if (trimmed.startsWith('https://github.com/') ||
        trimmed.startsWith('https://objects.githubusercontent.com/') ||
        trimmed.startsWith('https://raw.githubusercontent.com/')) {
      return '$cleanProxy$trimmed';
    }
    return trimmed;
  }

  /// Strips leading `v`/`V` and trailing `+build` / `-pre` suffixes.
  static String normalizeVersion(String raw) {
    var s = raw.trim();
    if (s.startsWith('v') || s.startsWith('V')) {
      s = s.substring(1);
    }
    final plusIdx = s.indexOf('+');
    if (plusIdx >= 0) s = s.substring(0, plusIdx);
    final dashIdx = s.indexOf('-');
    if (dashIdx >= 0) s = s.substring(0, dashIdx);
    return s.trim();
  }

  /// Compares two semantic version strings; returns >0 if `a > b`, <0 if `a < b`, 0 if equal.
  static int compareVersions(String a, String b) {
    final pa = normalizeVersion(a)
        .split('.')
        .map((e) => int.tryParse(e) ?? 0)
        .toList();
    final pb = normalizeVersion(b)
        .split('.')
        .map((e) => int.tryParse(e) ?? 0)
        .toList();
    final len = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < len; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }

  /// Picks the best release asset for [target].
  static ReleaseAssetInfo? selectAssetForPlatform(
    List<Map<String, dynamic>> rawAssets,
    UpdatePlatformTarget target, {
    String proxyBase = defaultProxyBase,
  }) {
    ReleaseAssetInfo? matchBy(bool Function(String lowerName) test) {
      for (final a in rawAssets) {
        final name = a['name']?.toString() ?? '';
        final url = a['browser_download_url']?.toString() ?? '';
        if (name.isEmpty || url.isEmpty) continue;
        if (test(name.toLowerCase())) {
          return ReleaseAssetInfo(
            name: name,
            rawDownloadUrl: url,
            proxiedDownloadUrl: proxifyGithubUrl(url, proxyBase: proxyBase),
            sizeBytes: (a['size'] as num?)?.toInt() ?? 0,
          );
        }
      }
      return null;
    }

    return switch (target) {
      UpdatePlatformTarget.windows =>
        matchBy((n) => n.endsWith('.msi')) ??
            matchBy((n) => n.contains('windows') && n.endsWith('.zip')),
      UpdatePlatformTarget.macos =>
        matchBy((n) => n.endsWith('.dmg')) ??
            matchBy((n) => n.contains('macos') && n.endsWith('.zip')),
      UpdatePlatformTarget.android => matchBy((n) => n.endsWith('.apk')),
      UpdatePlatformTarget.other => null,
    };
  }

  /// Checks GitHub Releases for a newer version.
  /// Tries `api.github.com` first; if unreachable, falls back to querying
  /// `https://github.com/<repo>/releases/latest` via [proxyBase].
  Future<AppUpdateInfo> checkForUpdate({
    required String currentVersion,
    UpdatePlatformTarget? target,
  }) async {
    final platformTarget = target ?? detectCurrentPlatform();
    final apiUrl = 'https://api.github.com/repos/$repo/releases/latest';
    try {
      final resp = await _dio.get<Map<String, dynamic>>(apiUrl);
      final data = resp.data;
      if (data != null && data['tag_name'] != null) {
        final tag = data['tag_name'].toString().trim();
        final latest = normalizeVersion(tag);
        final htmlUrl = data['html_url']?.toString() ??
            'https://github.com/$repo/releases/tag/$tag';
        final body = data['body']?.toString().trim() ?? '';
        final rawAssets = (data['assets'] as List?)
                ?.whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList() ??
            const <Map<String, dynamic>>[];
        final asset = selectAssetForPlatform(
          rawAssets,
          platformTarget,
          proxyBase: proxyBase,
        );
        return AppUpdateInfo(
          currentVersion: normalizeVersion(currentVersion),
          latestVersion: latest,
          tagName: tag,
          hasUpdate: compareVersions(latest, currentVersion) > 0,
          releasePageUrl: htmlUrl,
          releaseNotes: body,
          asset: asset,
        );
      }
    } catch (_) {
      // Fall through to gh-proxy fallback below.
    }

    return _checkViaProxyFallback(
      currentVersion: currentVersion,
      target: platformTarget,
    );
  }

  Future<AppUpdateInfo> _checkViaProxyFallback({
    required String currentVersion,
    required UpdatePlatformTarget target,
  }) async {
    final latestWebUrl = 'https://github.com/$repo/releases/latest';
    final proxiedLatest = proxifyGithubUrl(latestWebUrl, proxyBase: proxyBase);
    final resp = await _dio.get<String>(
      proxiedLatest,
      options: Options(
        responseType: ResponseType.plain,
        followRedirects: true,
        validateStatus: (s) => s != null && s >= 200 && s < 400,
      ),
    );
    final realUri = resp.realUri.toString();
    final body = resp.data ?? '';
    final tagMatch = RegExp(r'/releases/tag/(v?\d+\.\d+\.\d+[^\s"/?#]*)')
            .firstMatch(realUri) ??
        RegExp(r'/releases/tag/(v?\d+\.\d+\.\d+[^\s"/?#]*)').firstMatch(body);
    if (tagMatch == null) {
      throw StateError('无法解析最新版本信息');
    }
    final tag = tagMatch.group(1)!;
    final latest = normalizeVersion(tag);
    final rawDownloadUrl = switch (target) {
      UpdatePlatformTarget.windows =>
        'https://github.com/$repo/releases/download/$tag/PrismAura-$tag-windows-x64.msi',
      UpdatePlatformTarget.android =>
        'https://github.com/$repo/releases/download/$tag/PrismAura-$tag-android.apk',
      _ => null,
    };
    final assetName = rawDownloadUrl?.split('/').last;
    return AppUpdateInfo(
      currentVersion: normalizeVersion(currentVersion),
      latestVersion: latest,
      tagName: tag,
      hasUpdate: compareVersions(latest, currentVersion) > 0,
      releasePageUrl: 'https://github.com/$repo/releases/tag/$tag',
      releaseNotes: '',
      asset: rawDownloadUrl != null && assetName != null
          ? ReleaseAssetInfo(
              name: assetName,
              rawDownloadUrl: rawDownloadUrl,
              proxiedDownloadUrl:
                  proxifyGithubUrl(rawDownloadUrl, proxyBase: proxyBase),
            )
          : null,
    );
  }

  /// Downloads [asset] via `gh-proxy.com` to [savePath] with progress callback.
  Future<File> downloadAsset(
    ReleaseAssetInfo asset,
    String savePath, {
    void Function(int received, int total)? onProgress,
    UpdateCancelToken? cancelToken,
  }) async {
    final downloadDio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(minutes: 10),
      followRedirects: true,
      maxRedirects: 8,
      headers: const {'User-Agent': 'PrismAura-Updater'},
    ));
    final partPath = '$savePath.part';
    final partFile = File(partPath);
    if (await partFile.exists()) {
      await partFile.delete();
    }
    try {
      await downloadDio.download(
        asset.proxiedDownloadUrl,
        partPath,
        cancelToken: cancelToken?._inner,
        onReceiveProgress: onProgress,
      );
      final targetFile = File(savePath);
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      return await partFile.rename(savePath);
    } catch (_) {
      if (await partFile.exists()) {
        await partFile.delete().catchError((_) => partFile);
      }
      rethrow;
    } finally {
      downloadDio.close(force: true);
    }
  }
}
