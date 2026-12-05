import 'package:flutter_test/flutter_test.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:prismaura_storage/prismaura_storage.dart';

void main() {
  test('PrismauraStorage round-trips plugins, favorites, playlists, backup/restore', () {
    final storage = PrismauraStorage.openInMemory();
    try {
      const plugin = InstalledPlugin(
        id: 'plug_1',
        meta: PluginMeta(
          platform: 'DemoSource',
          version: '1.0.0',
          capabilities: PluginCapabilities(search: true, media: true, lyric: true),
        ),
        sourceCode: 'module.exports = { platform: "DemoSource" };',
        sourceHash: 'abc123',
        userVariables: {'token': 'secret-1'},
      );
      storage.upsertPlugin(plugin);
      final loaded = storage.loadPlugins();
      expect(loaded.length, 1);
      expect(loaded.first.platform, 'DemoSource');
      expect(loaded.first.userVariables['token'], 'secret-1');

      const track = MusicItem(
        pluginId: 'plug_1',
        id: 't1',
        title: 'Aurora',
        artist: 'Prism',
        raw: {'_src': 'demo', '_order': 1},
      );
      storage.toggleFavorite(track);
      expect(storage.isFavorite(track.key), isTrue);
      expect(storage.loadFavorites().single.raw['_src'], 'demo');

      storage.recordHistory(track);
      expect(storage.loadHistory().length, 1);

      final backup = storage.exportBackup();
      expect(backup.favorites.length, 1);
      storage.toggleFavorite(track);
      expect(storage.isFavorite(track.key), isFalse);

      storage.importBackup(backup);
      expect(storage.isFavorite(track.key), isTrue);
    } finally {
      storage.dispose();
    }
  });
}
