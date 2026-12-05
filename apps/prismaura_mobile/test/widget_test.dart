import 'dart:io';

import 'package:flutter/physics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prismaura_mobile/shell/prism_tab_bar.dart';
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
}
