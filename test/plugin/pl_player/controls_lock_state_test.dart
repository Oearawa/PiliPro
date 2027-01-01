import 'package:PiliPlus/plugin/pl_player/utils/controls_lock_state.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

void main() {
  group('ControlsLockState', () {
    test('locking hides normal controls, keeps lock button visible, and auto-hides after 3s', () {
      fakeAsync((async) {
        final state = ControlsLockState(
          autoHideDuration: () => const Duration(seconds: 3),
        );
        var showControls = true;

        expect(state.isLockBtnVisible(showControls), isTrue);

        state.setLocked(
          true,
          onHideControls: () => showControls = false,
        );

        expect(state.controlsLock.value, isTrue);
        expect(showControls, isFalse);
        expect(state.showLockBtn.value, isTrue);
        expect(state.isLockBtnVisible(showControls), isTrue);

        async.elapse(const Duration(milliseconds: 2999));
        expect(state.showLockBtn.value, isTrue);
        expect(state.isLockBtnVisible(showControls), isTrue);

        async.elapse(const Duration(milliseconds: 1));
        expect(state.showLockBtn.value, isFalse);
        expect(state.isLockBtnVisible(showControls), isFalse);

        state.dispose();
      });
    });

    test('toggleLockBtn toggles lock button visibility only when locked and restarts timer', () {
      fakeAsync((async) {
        final state = ControlsLockState(
          autoHideDuration: () => const Duration(seconds: 3),
        );

        // No-op when unlocked
        state.toggleLockBtn();
        expect(state.showLockBtn.value, isFalse);

        state.setLocked(true);
        async.elapse(const Duration(seconds: 3));
        expect(state.showLockBtn.value, isFalse);

        // Single tap while locked reveals lock button
        state.toggleLockBtn();
        expect(state.showLockBtn.value, isTrue);
        expect(state.isLockBtnVisible(false), isTrue);

        // Auto-hides again after 3s
        async.elapse(const Duration(seconds: 3));
        expect(state.showLockBtn.value, isFalse);
        expect(state.isLockBtnVisible(false), isFalse);

        // Show then tap again before timeout hides immediately
        state.toggleLockBtn();
        expect(state.showLockBtn.value, isTrue);
        async.elapse(const Duration(seconds: 1));
        state.toggleLockBtn();
        expect(state.showLockBtn.value, isFalse);

        state.dispose();
      });
    });

    test('unlocking cancels timer, clears lock, and restores normal controls', () {
      fakeAsync((async) {
        final state = ControlsLockState(
          autoHideDuration: () => const Duration(seconds: 3),
        );
        var showControls = false;

        state.setLocked(true);
        expect(state.controlsLock.value, isTrue);
        expect(state.showLockBtn.value, isTrue);

        state.setLocked(
          false,
          onShowControls: () => showControls = true,
        );

        expect(state.controlsLock.value, isFalse);
        expect(state.showLockBtn.value, isFalse);
        expect(showControls, isTrue);
        expect(state.isLockBtnVisible(showControls), isTrue);

        // Previous lock timer must not affect anything after unlock
        async.elapse(const Duration(seconds: 3));
        expect(state.controlsLock.value, isFalse);
        expect(showControls, isTrue);

        state.dispose();
      });
    });

    test('reset clears lock state and pending timer on boundary events', () {
      fakeAsync((async) {
        final state = ControlsLockState(
          autoHideDuration: () => const Duration(seconds: 3),
        );

        state.setLocked(true);
        expect(state.controlsLock.value, isTrue);
        expect(state.showLockBtn.value, isTrue);

        state.reset();
        expect(state.controlsLock.value, isFalse);
        expect(state.showLockBtn.value, isFalse);
        expect(state.isLockBtnVisible(false), isFalse);

        async.elapse(const Duration(seconds: 3));
        expect(state.controlsLock.value, isFalse);
        expect(state.showLockBtn.value, isFalse);

        state.dispose();
      });
    });

    testWidgets('IgnorePointer blocks blind taps when lock button is hidden while locked', (
      tester,
    ) async {
      final state = ControlsLockState(
        autoHideDuration: () => const Duration(seconds: 3),
      );
      final showControls = false.obs;
      var tapCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Obx(
                () => IgnorePointer(
                  ignoring: !state.isLockBtnVisible(showControls.value),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      tapCount++;
                      state.setLocked(
                        !state.controlsLock.value,
                        onHideControls: () => showControls.value = false,
                        onShowControls: () => showControls.value = true,
                      );
                    },
                    child: const SizedBox(
                      key: Key('lock_btn'),
                      width: 48,
                      height: 48,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      // Lock and let lock button hide
      state.setLocked(true, onHideControls: () => showControls.value = false);
      state.setLockBtnVisible(false);
      await tester.pump();

      // Blind tap must be ignored
      await tester.tap(find.byKey(const Key('lock_btn')), warnIfMissed: false);
      await tester.pump();
      expect(tapCount, 0);
      expect(state.controlsLock.value, isTrue);

      // Screen tap reveals lock button, then tapping lock button unlocks
      state.toggleLockBtn();
      await tester.pump();
      await tester.tap(find.byKey(const Key('lock_btn')));
      await tester.pump();
      expect(tapCount, 1);
      expect(state.controlsLock.value, isFalse);
      expect(showControls.value, isTrue);

      state.dispose();
    });
  });
}
