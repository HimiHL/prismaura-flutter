import 'package:prismaura_core/prismaura_core.dart';
import 'package:test/test.dart';

void main() {
  test('proxifyGithubUrl wraps github.com URLs with https://gh-proxy.com/ once',
      () {
    const raw =
        'https://github.com/HimiHL/prismaura-flutter/releases/download/v0.1.5/PrismAura-v0.1.5-windows-x64.msi';
    final proxied = AppUpdateService.proxifyGithubUrl(raw);
    expect(proxied, 'https://gh-proxy.com/$raw');
    // Idempotent when already proxied
    expect(AppUpdateService.proxifyGithubUrl(proxied), proxied);
  });

  test('compareVersions handles v-prefix, +build suffix, and multi-digit segments',
      () {
    expect(AppUpdateService.compareVersions('v0.1.5', '0.1.4+5'), greaterThan(0));
    expect(AppUpdateService.compareVersions('0.1.10', '0.1.9'), greaterThan(0));
    expect(AppUpdateService.compareVersions('v0.1.4', '0.1.4+5'), 0);
    expect(AppUpdateService.compareVersions('0.1.3', '0.1.4'), lessThan(0));
  });

  test('selectAssetForPlatform picks .msi for Windows and .apk for Android with gh-proxy.com URL',
      () {
    final assets = [
      {
        'name': 'PrismAura-v0.1.5-windows-x64-portable.zip',
        'browser_download_url':
            'https://github.com/HimiHL/prismaura-flutter/releases/download/v0.1.5/PrismAura-v0.1.5-windows-x64-portable.zip',
        'size': 25000000,
      },
      {
        'name': 'PrismAura-v0.1.5-windows-x64.msi',
        'browser_download_url':
            'https://github.com/HimiHL/prismaura-flutter/releases/download/v0.1.5/PrismAura-v0.1.5-windows-x64.msi',
        'size': 26000000,
      },
      {
        'name': 'PrismAura-v0.1.5-android.apk',
        'browser_download_url':
            'https://github.com/HimiHL/prismaura-flutter/releases/download/v0.1.5/PrismAura-v0.1.5-android.apk',
        'size': 32000000,
      },
    ];

    final win = AppUpdateService.selectAssetForPlatform(
      assets,
      UpdatePlatformTarget.windows,
    );
    expect(win?.name, 'PrismAura-v0.1.5-windows-x64.msi');
    expect(win?.proxiedDownloadUrl, startsWith('https://gh-proxy.com/https://github.com/'));

    final android = AppUpdateService.selectAssetForPlatform(
      assets,
      UpdatePlatformTarget.android,
    );
    expect(android?.name, 'PrismAura-v0.1.5-android.apk');
    expect(android?.proxiedDownloadUrl, startsWith('https://gh-proxy.com/https://github.com/'));
  });
}
