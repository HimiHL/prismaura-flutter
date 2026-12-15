import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prismaura_mobile/shell/prism_tab_bar.dart';
import 'package:prismaura_mobile/theme/aurora_themes.dart';
import 'package:prismaura_mobile/widgets/media_card.dart';
import 'package:prismaura_mobile/widgets/prism_ui.dart';
import 'package:prismaura_mobile/widgets/word_lyric_view.dart';

void main() {
  test('segment spring matches the desktop pill and overshoots', () {
    expect(kPrismPillSpring.mass, 1);
    expect(kPrismPillSpring.stiffness, 420);
    expect(kPrismPillSpring.damping, 29.5);
    expect(prismPillStretchX(0), 1);
    expect(prismPillStretchX(10), closeTo(1.015, 0.0001));

    final sim = SpringSimulation(kPrismPillSpring, 0, 1, 0);
    var overshot = false;
    for (var t = 0.0; t < 1.5; t += 1 / 60) {
      if (sim.x(t) > 1.001) overshot = true;
    }
    expect(overshot, isTrue);
  });

  test('playback provider stays identical to desktop', () {
    final mobile = File('lib/state/app_providers.dart').readAsStringSync();
    final desktop =
        File('../prismaura_desktop/lib/state/app_providers.dart').readAsStringSync();
    expect(mobile, desktop);
    expect(mobile.contains('nextCount: 3, prevCount: 2'), isTrue);
    expect(mobile.contains('_prefetchPool.length > 6'), isTrue);
  });

  test('bottom bar follows the frosted capsule and page tabs do not', () {
    final bar = File('lib/shell/prism_tab_bar.dart').readAsStringSync();
    final tabs = File('lib/widgets/prism_tabs.dart').readAsStringSync();
    expect(bar.contains('PrismPillTabs'), isFalse);
    expect(bar.contains('easeOutCubic'), isTrue);
    expect(PrismTabBar.moveDuration, const Duration(milliseconds: 300));
    expect(PrismTabBar.shakeDuration, const Duration(milliseconds: 200));
    expect(tabs.contains('SpringSimulation'), isFalse);
    expect(tabs.contains('kPrismPillSpring'), isFalse);
    expect(kArtworkFadeDuration, const Duration(milliseconds: 180));
    expect(kLyricFeather, 0.24);
    expect(kLyricScrollDuration, const Duration(milliseconds: 520));
    expect(kDiscoverFreshTtlMs, 30 * 60 * 1000);
    expect(kDiscoverTagCacheLimit, 8);
  });

  testWidgets('PrismMediaCard play button triggers haptic, loading state, and dedupes taps',
      (tester) async {
    final haptics = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          haptics.add(call.arguments?.toString() ?? '');
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    final completer = Completer<void>();
    var playCalls = 0;

    await tester.pumpWidget(
      PrismTheme(
        palette: PrismPalette.forId(AuroraThemeId.daybreak),
        child: CupertinoApp(
          home: CupertinoPageScaffold(
            child: Center(
              child: SizedBox(
                width: 160,
                child: PrismMediaCard(
                  title: '测试歌单',
                  artwork: null,
                  onTap: () {},
                  onPlayTap: () {
                    playCalls++;
                    return completer.future;
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.byIcon(CupertinoIcons.play_fill), findsOneWidget);
    expect(find.byType(CupertinoActivityIndicator), findsNothing);

    await tester.tap(find.byIcon(CupertinoIcons.play_fill));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(playCalls, 1);
    expect(haptics, contains('HapticFeedbackType.mediumImpact'));
    expect(find.byType(CupertinoActivityIndicator), findsOneWidget);

    // Duplicate tap while loading is ignored.
    await tester.tap(find.byType(CupertinoActivityIndicator));
    await tester.pump();
    expect(playCalls, 1);

    completer.complete();
    await tester.pumpAndSettle();

    expect(find.byIcon(CupertinoIcons.play_fill), findsOneWidget);
    expect(find.byType(CupertinoActivityIndicator), findsNothing);
  });
}
