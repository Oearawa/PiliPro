import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/services/ohos_avplayer/ohos_avplayer_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'OhosResumingVideoState clears immediately on native resumeFrameRendered/startRenderFrame and falls back to 6000ms timeout',
    (WidgetTester tester) async {
      const MethodChannel channel = MethodChannel(
        'com.oearawa.pilipro/avplayer',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            if (call.method == 'open') return 7;
            return true;
          });
      addTearDown(() {
        OhosAvPlayerController.resetGlobalBackgroundVideoMuteForTest();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final OhosResumingVideoState state = OhosResumingVideoState();
      expect(state.active.value, isFalse);

      // Paused, audio-only, and PiP must never activate resuming loading.
      state.begin(isPlaying: false, onlyPlayAudio: false);
      expect(state.active.value, isFalse);

      state.begin(isPlaying: true, onlyPlayAudio: true);
      expect(state.active.value, isFalse);

      state.begin(isPlaying: true, onlyPlayAudio: false, isPipMode: true);
      expect(state.active.value, isFalse);

      // Path 1: native startRenderFrame / resumeFrameRendered clears immediately.
      final OhosAvPlayerController av = OhosAvPlayerController(
        onResumeFrameRendered: state.finish,
      );
      await av.open(url: 'http://127.0.0.1/resume.mpd');
      await av.setVideoMuted(true);
      state.begin(isPlaying: true, onlyPlayAudio: false);
      expect(state.active.value, isTrue);

      // Unmute IPC resolving alone must not clear active flag yet.
      await av.setVideoMuted(false);
      expect(state.active.value, isTrue);

      // Native emits resumeFrameRendered -> clears immediately.
      final ByteData resumeEvent = const StandardMethodCodec()
          .encodeMethodCall(
            MethodCall('resumeFrameRendered', <String, Object>{
              'playerId': av.playerId,
            }),
          );
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            'com.oearawa.pilipro/avplayer',
            resumeEvent,
            (_) {},
          );
      expect(state.active.value, isFalse);

      // Also support direct startRenderFrame event name.
      state.begin(isPlaying: true, onlyPlayAudio: false);
      expect(state.active.value, isTrue);
      final ByteData startRenderEvent = const StandardMethodCodec()
          .encodeMethodCall(
            MethodCall('startRenderFrame', <String, Object>{
              'playerId': av.playerId,
            }),
          );
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            'com.oearawa.pilipro/avplayer',
            startRenderEvent,
            (_) {},
          );
      expect(state.active.value, isFalse);
      await av.release();

      // Path 2: without native frame event, default 6000ms timeout clears active flag.
      state.begin(isPlaying: true, onlyPlayAudio: false);
      expect(state.active.value, isTrue);
      await tester.pump(const Duration(milliseconds: 5999));
      expect(state.active.value, isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      expect(state.active.value, isFalse);
    },
  );

  testWidgets(
    'OhosBackgroundVideoMuteDebouncer ignores brief <1200ms background switch and mutes only after 1200ms',
    (WidgetTester tester) async {
      final OhosBackgroundVideoMuteDebouncer debouncer =
          OhosBackgroundVideoMuteDebouncer();
      final OhosResumingVideoState resumeState = OhosResumingVideoState();
      addTearDown(() {
        debouncer.dispose();
        resumeState.finish();
      });

      int muteCount = 0;
      bool canMute = true;

      // Case 1: Return to foreground before 1200ms -> no mute, no resuming loading.
      debouncer.scheduleMute(
        canMuteNow: () => canMute,
        onApplyMute: () => muteCount++,
      );
      expect(debouncer.isPending, isTrue);
      expect(debouncer.isMutedApplied, isFalse);

      await tester.pump(const Duration(milliseconds: 1199));
      expect(muteCount, 0);
      expect(debouncer.isPending, isTrue);

      final bool needsRestoreBefore1200 =
          debouncer.cancelOrConsumeMuteForForeground();
      expect(needsRestoreBefore1200, isFalse);
      expect(debouncer.isPending, isFalse);
      if (needsRestoreBefore1200) {
        resumeState.begin(isPlaying: true, onlyPlayAudio: false);
      }
      expect(resumeState.active.value, isFalse);

      // Even after remaining time passes, cancelled timer must not fire.
      await tester.pump(const Duration(milliseconds: 50));
      expect(muteCount, 0);

      // Case 2: Cancel when entering PiP / paused before 1200ms -> never mutes.
      debouncer.scheduleMute(
        canMuteNow: () => canMute,
        onApplyMute: () => muteCount++,
      );
      await tester.pump(const Duration(milliseconds: 600));
      debouncer.cancelPending();
      await tester.pump(const Duration(milliseconds: 1000));
      expect(muteCount, 0);
      expect(debouncer.isMutedApplied, isFalse);

      // Case 3: Stay in background >= 1200ms -> mutes at 1200ms, foreground resume activates loading.
      debouncer.scheduleMute(
        canMuteNow: () => canMute,
        onApplyMute: () => muteCount++,
      );
      await tester.pump(const Duration(milliseconds: 1200));
      expect(muteCount, 1);
      expect(debouncer.isPending, isFalse);
      expect(debouncer.isMutedApplied, isTrue);

      final bool needsRestoreAfter1200 =
          debouncer.cancelOrConsumeMuteForForeground();
      expect(needsRestoreAfter1200, isTrue);
      expect(debouncer.isMutedApplied, isFalse);
      if (needsRestoreAfter1200) {
        resumeState.begin(isPlaying: true, onlyPlayAudio: false);
      }
      expect(resumeState.active.value, isTrue);
      resumeState.finish();
      debouncer.dispose();
    },
  );
}
