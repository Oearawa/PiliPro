import 'package:PiliPlus/common/widgets/video_card/video_card_transition.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'EntryCoverFadeOverlay holds at 1.0, fades 200ms easeOut on completion, ignores pointer, and unmounts',
    (WidgetTester tester) async {
      EntryCoverFadePhase phase = EntryCoverFadePhase.holding;
      int tappedUnderlying = 0;
      int fadeCompletedCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              return Stack(
                children: <Widget>[
                  Positioned.fill(
                    child: GestureDetector(
                      key: const ValueKey<String>('underlying_player'),
                      onTap: () => tappedUnderlying++,
                      child: const ColoredBox(color: Colors.black),
                    ),
                  ),
                  EntryCoverFadeOverlay(
                    tag: 'hero_test',
                    phase: phase,
                    onFadeCompleted: () {
                      fadeCompletedCount++;
                      setState(() {
                        phase = EntryCoverFadePhase.dismissed;
                      });
                    },
                    child: const ColoredBox(
                      key: ValueKey<String>('cover_content'),
                      color: Colors.blue,
                    ),
                  ),
                  ElevatedButton(
                    key: const ValueKey<String>('trigger_fade'),
                    onPressed: () {
                      setState(() {
                        phase = EntryCoverFadePhase.fading;
                      });
                    },
                    child: const Text('fade'),
                  ),
                ],
              );
            },
          ),
        ),
      );

      final Finder opacityFinder = find.byKey(
        const ValueKey<String>('entry_cover_fade_opacity'),
      );
      expect(opacityFinder, findsOneWidget);
      AnimatedOpacity opacityWidget = tester.widget<AnimatedOpacity>(
        opacityFinder,
      );
      expect(opacityWidget.opacity, 1.0);
      expect(opacityWidget.duration, const Duration(milliseconds: 200));
      expect(opacityWidget.curve, Curves.easeOut);

      // Cover overlay must not block gestures to underlying player controls.
      await tester.tap(find.byKey(const ValueKey<String>('underlying_player')));
      expect(tappedUnderlying, 1);

      // Route entry completes -> immediately switch to fading (0.0 over 200ms).
      await tester.tap(find.byKey(const ValueKey<String>('trigger_fade')));
      await tester.pump();
      opacityWidget = tester.widget<AnimatedOpacity>(opacityFinder);
      expect(opacityWidget.opacity, 0.0);

      // Advance past 200ms fade duration -> onFadeCompleted unmounts overlay.
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump();
      expect(fadeCompletedCount, 1);
      expect(opacityFinder, findsNothing);
      expect(find.byKey(const ValueKey<String>('cover_content')), findsNothing);
    },
  );

  testWidgets('EntryCoverFadeOverlay renders nothing when inactive', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(
          children: <Widget>[
            EntryCoverFadeOverlay(
              tag: 'hero_inactive',
              phase: EntryCoverFadePhase.inactive,
              onFadeCompleted: () {},
              child: const ColoredBox(color: Colors.red),
            ),
          ],
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey<String>('entry_cover_fade_opacity')),
      findsNothing,
    );
  });
}
