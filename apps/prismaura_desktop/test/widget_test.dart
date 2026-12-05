import 'package:flutter_test/flutter_test.dart';
import 'package:prismaura_desktop/theme/aurora_themes.dart';

void main() {
  test('AuroraThemes builds all 4 themes cleanly', () {
    for (final id in AuroraThemeId.values) {
      final theme = AuroraThemes.build(id);
      expect(theme.useMaterial3, isTrue);
    }
  });
}
