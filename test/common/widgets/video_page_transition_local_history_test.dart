import 'package:PiliPlus/common/widgets/video_card/video_card_transition.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'VideoPageTransitionRoute.didPop does not toggle returningNotifier when popping a LocalHistoryEntry',
    (WidgetTester tester) async {
      final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
      late VideoPageTransitionRoute<void> videoRoute;
      final List<bool> returningEvents = <bool>[];
      int localHistoryRemovedCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: const Scaffold(body: Text('home')),
        ),
      );

      videoRoute = VideoPageTransitionRoute<void>(
        settings: const RouteSettings(
          name: '/videoV',
          arguments: <String, Object>{'heroTag': 'test_local_history'},
        ),
        builder: (BuildContext context) => const Scaffold(body: Text('video')),
      );
      videoRoute.returningNotifier.addListener(() {
        returningEvents.add(videoRoute.returningNotifier.value);
      });

      navKey.currentState!.push<void>(videoRoute);
      await tester.pumpAndSettle();

      expect(find.text('video'), findsOneWidget);
      expect(videoRoute.returningNotifier.value, isFalse);
      returningEvents.clear();

      // Simulate MiniScaffold.showBottomSheet registering a LocalHistoryEntry
      // (e.g. opening 评论详情 / 楼中楼回复).
      videoRoute.addLocalHistoryEntry(
        LocalHistoryEntry(
          onRemove: () {
            localHistoryRemovedCount++;
          },
        ),
      );
      expect(videoRoute.willHandlePopInternally, isTrue);

      // Closing the comment sheet pops only the LocalHistoryEntry.
      navKey.currentState!.pop();
      await tester.pump();

      expect(localHistoryRemovedCount, 1);
      expect(videoRoute.willHandlePopInternally, isFalse);
      expect(videoRoute.returningNotifier.value, isFalse);
      expect(
        returningEvents,
        isEmpty,
        reason:
            'Closing a LocalHistoryEntry must not transiently flip returningNotifier to true and pause playback',
      );
      expect(find.text('video'), findsOneWidget);

      // A real pop with no remaining LocalHistoryEntry must trigger returningNotifier.
      navKey.currentState!.pop();
      await tester.pump();

      expect(returningEvents, isNotEmpty);
      expect(returningEvents.first, isTrue);
      await tester.pumpAndSettle();
      expect(find.text('home'), findsOneWidget);
    },
  );

  testWidgets(
    'VideoPageTransitionRoute back gesture respects LocalHistoryEntry and resets on cancel',
    (WidgetTester tester) async {
      final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
      late VideoPageTransitionRoute<void> videoRoute;
      final List<bool> returningEvents = <bool>[];
      int localHistoryRemovedCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: const Scaffold(body: Text('home')),
        ),
      );

      videoRoute = VideoPageTransitionRoute<void>(
        settings: const RouteSettings(
          name: '/videoV',
          arguments: <String, Object>{'heroTag': 'test_back_gesture'},
        ),
        builder: (BuildContext context) => const Scaffold(body: Text('video')),
      );
      videoRoute.returningNotifier.addListener(() {
        returningEvents.add(videoRoute.returningNotifier.value);
      });

      navKey.currentState!.push<void>(videoRoute);
      await tester.pumpAndSettle();
      returningEvents.clear();

      // Back gesture while a LocalHistoryEntry is active must not mark route returning.
      videoRoute
        ..addLocalHistoryEntry(
          LocalHistoryEntry(
            onRemove: () {
              localHistoryRemovedCount++;
            },
          ),
        )
        ..handleStartBackGesture(progress: 1.0);
      expect(videoRoute.popGestureInProgress, isTrue);
      expect(videoRoute.returningNotifier.value, isFalse);
      videoRoute.handleCommitBackGesture();
      await tester.pump();

      expect(localHistoryRemovedCount, 1);
      expect(videoRoute.returningNotifier.value, isFalse);
      expect(returningEvents, isEmpty);
      expect(find.text('video'), findsOneWidget);

      // Real back gesture cancelled at progress=1.0 must reset returningNotifier to false.
      videoRoute.handleStartBackGesture(progress: 1.0);
      expect(videoRoute.returningNotifier.value, isTrue);
      videoRoute.handleCancelBackGesture();
      await tester.pumpAndSettle();

      expect(videoRoute.returningNotifier.value, isFalse);
      expect(find.text('video'), findsOneWidget);
    },
  );
}
