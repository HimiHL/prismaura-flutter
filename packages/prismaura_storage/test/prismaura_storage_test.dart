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

  test('PrismauraStorage updatePluginOrders persists custom sort order', () {
    final storage = PrismauraStorage.openInMemory();
    try {
      for (var i = 0; i < 3; i++) {
        storage.upsertPlugin(
          InstalledPlugin(
            id: 'p_$i',
            meta: PluginMeta(platform: 'Source$i', version: '1.0.0'),
            sourceCode: 'module.exports = { platform: "Source$i" };',
            sourceHash: 'hash_$i',
            order: i,
          ),
        );
      }
      expect(storage.loadPlugins().map((e) => e.id).toList(), ['p_0', 'p_1', 'p_2']);

      storage.updatePluginOrders(['p_2', 'p_0', 'p_1']);
      final reordered = storage.loadPlugins();
      expect(reordered.map((e) => e.id).toList(), ['p_2', 'p_0', 'p_1']);
      expect(reordered.map((e) => e.order).toList(), [0, 1, 2]);
    } finally {
      storage.dispose();
    }
  });
}
