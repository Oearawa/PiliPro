import { media } from "@kit.MediaKit";
import { audio } from "@kit.AudioKit";
import { image } from "@kit.ImageKit";
import { BusinessError, ErrorCallback } from "@kit.BasicServicesKit";
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
  SurfaceTextureEntry,
  TextureRegistry,
} from "@ohos/flutter_ohos";

export const AVPLAYER_CHANNEL_NAME: string = "com.oearawa.pilipro/avplayer";

interface AvPlayerEventArgs {
  playerId: number;
  durationMs?: number;
  width?: number;
  height?: number;
  buffering?: boolean;
  playing?: boolean;
  positionMs?: number;
  bufferedMs?: number;
  code?: number;
  message?: string;
}

interface SpeedMapping {
  value: number;
  enumValue: media.PlaybackSpeed;
}

const SPEED_MAPPINGS: Array<SpeedMapping> = [
  { value: 0.25, enumValue: media.PlaybackSpeed.SPEED_FORWARD_0_25_X },
  { value: 0.5, enumValue: media.PlaybackSpeed.SPEED_FORWARD_0_50_X },
  { value: 0.75, enumValue: media.PlaybackSpeed.SPEED_FORWARD_0_75_X },
  { value: 1.0, enumValue: media.PlaybackSpeed.SPEED_FORWARD_1_00_X },
  { value: 1.25, enumValue: media.PlaybackSpeed.SPEED_FORWARD_1_25_X },
  { value: 1.5, enumValue: media.PlaybackSpeed.SPEED_FORWARD_1_50_X },
  { value: 1.75, enumValue: media.PlaybackSpeed.SPEED_FORWARD_1_75_X },
  { value: 2.0, enumValue: media.PlaybackSpeed.SPEED_FORWARD_2_00_X },
  { value: 3.0, enumValue: media.PlaybackSpeed.SPEED_FORWARD_3_00_X },
];

function mapPlaybackSpeed(speed: number): media.PlaybackSpeed {
  let best = SPEED_MAPPINGS[3];
  let bestDiff = Math.abs(best.value - speed);
  for (let i = 0; i < SPEED_MAPPINGS.length; i += 1) {
    const entry = SPEED_MAPPINGS[i];
    const diff = Math.abs(entry.value - speed);
    if (diff < bestDiff) {
      best = entry;
      bestDiff = diff;
    }
  }
  return best.enumValue;
}

function applyPlaybackRate(player: media.AVPlayer, speed: number): void {
  const clamped = Math.max(0.125, Math.min(4.0, speed));
  try {
    player.setPlaybackRate(clamped);
    return;
  } catch (_) {
    // Fallback to discrete PlaybackSpeed enum on runtimes without setPlaybackRate
  }
  try {
    player.setSpeed(mapPlaybackSpeed(clamped));
  } catch (_) {}
}

class AvPlayerSession {
  readonly playerId: number;
  private plugin: OhosAvPlayerPlugin;
  private textureRegistry: TextureRegistry | null;
  private textureId: number = -1;
  private surfaceEntry: SurfaceTextureEntry | null = null;
  private player: media.AVPlayer | null = null;
  private surfaceId: string = "";
  private released: boolean = false;
  private preparing: boolean = false;
  private appliedInitialParams: boolean = false;
  private errorReported: boolean = false;
  private textureWidth: number = 0;
  private textureHeight: number = 0;

  private autoPlay: boolean = true;
  private expectAudio: boolean = false;
  private pendingSeekMs: number = 0;
  private pendingSeekUntilMs: number = 0;
  private speed: number = 1.0;
  private volume: number = 1.0;
  private preferredWidth: number = 0;
  private preferredHeight: number = 0;
  private lastPositionEmitAt: number = 0;
  private isBackgroundVideoMuted: boolean = false;
  private videoMuteSupported: boolean = false;
  private videoMuteApplied: boolean = false;
  private backgroundMuteAtMs: number = 0;
  private wasPlayingBeforeBackground: boolean = false;
  private awaitingResumeFrame: boolean = false;
  private resumeMuteUnmutedAtMs: number = 0;
  private playbackOpQueue: Promise<void> = Promise.resolve();

  private stateChangeHandler: media.OnAVPlayerStateChangeHandle | null = null;
  private errorHandler: ErrorCallback | null = null;
  private timeUpdateHandler: Callback<number> | null = null;
  private bufferingHandler: media.OnBufferingUpdateHandler | null = null;
  private videoSizeHandler: media.OnVideoSizeChangeHandler | null = null;
  private seekDoneHandler: Callback<number> | null = null;
  private audioInterruptHandler: Callback<audio.InterruptEvent> | null = null;
  private startRenderFrameHandler: Callback<void> | null = null;

  constructor(playerId: number, plugin: OhosAvPlayerPlugin, textureRegistry: TextureRegistry | null) {
    this.playerId = playerId;
    this.plugin = plugin;
    this.textureRegistry = textureRegistry;
  }

  private ensureTexture(): number {
    if (this.textureId >= 0 && this.surfaceId.length > 0) {
      return this.textureId;
    }
    const registry = this.textureRegistry;
    if (!registry) {
      return -1;
    }
    const id = registry.getTextureId();
    const entry = registry.registerTexture(id);
    registry.setTextureBackGroundColor(id, 0xFF000000);
    this.textureId = id;
    this.surfaceEntry = entry;
    this.surfaceId = `${entry.getSurfaceId()}`;
    return id;
  }

  private updateTextureSize(width: number, height: number): void {
    if (this.released || this.textureId < 0 || width <= 0 || height <= 0) {
      return;
    }
    if (this.textureWidth === width && this.textureHeight === height) {
      return;
    }
    this.textureWidth = width;
    this.textureHeight = height;
    const registry = this.textureRegistry;
    if (!registry) {
      return;
    }
    try {
      registry.setTextureBufferSize(this.textureId, width, height);
      registry.notifyTextureResizing(this.textureId, width, height);
    } catch (err) {
      console.error("OhosAvPlayer", `updateTextureSize failed: ${JSON.stringify(err)}`);
    }
  }

  private releaseTexture(): void {
    const id = this.textureId;
    const entry = this.surfaceEntry;
    const registry = this.textureRegistry;
    this.textureId = -1;
    this.surfaceEntry = null;
    this.surfaceId = "";
    this.textureWidth = 0;
    this.textureHeight = 0;
    if (id >= 0 && registry) {
      try {
        registry.unregisterTexture(id);
      } catch (_) {}
    }
    if (entry) {
      try {
        entry.release();
      } catch (_) {}
    }
  }

  async open(
    url: string,
    autoPlay: boolean,
    seekMs: number,
    speed: number,
    volume: number,
    preferredWidth: number,
    preferredHeight: number,
    expectAudio: boolean,
  ): Promise<number> {
    if (this.released) {
      return -1;
    }
    this.autoPlay = autoPlay;
    this.expectAudio = expectAudio;
    this.pendingSeekMs = seekMs > 0 ? seekMs : 0;
    this.speed = speed > 0 ? speed : 1.0;
    this.volume = Math.max(0.0, Math.min(1.0, volume));
    this.preferredWidth = preferredWidth > 0 ? preferredWidth : 0;
    this.preferredHeight = preferredHeight > 0 ? preferredHeight : 0;
    this.appliedInitialParams = false;
    this.errorReported = false;
    this.preparing = false;

    const texId = this.ensureTexture();
    if (texId < 0 || this.surfaceId.length === 0) {
      this.emitError(-1, "TextureRegistry unavailable");
      return -1;
    }
    if (this.preferredWidth > 0 && this.preferredHeight > 0) {
      this.updateTextureSize(this.preferredWidth, this.preferredHeight);
    }

    let player: media.AVPlayer;
    try {
      player = await media.createAVPlayer();
    } catch (err) {
      const bizErr = err as BusinessError;
      this.emitError(bizErr.code ?? -1, bizErr.message ?? `${err}`);
      this.releaseTexture();
      return -1;
    }

    if (this.released) {
      await this.disposePlayer(player);
      this.releaseTexture();
      return -1;
    }
    this.player = player;
    this.registerCallbacks(player);

    try {
      const source = media.createMediaSourceWithUrl(url);
      const strategy: media.PlaybackStrategy = {
        showFirstFrameOnPrepare: true,
        preferredBufferDuration: 20,
      };
      if (this.preferredWidth > 0) {
        strategy.preferredWidth = this.preferredWidth;
      }
      if (this.preferredHeight > 0) {
        strategy.preferredHeight = this.preferredHeight;
      }
      await player.setMediaSource(source, strategy);
      if (this.released || this.player !== player) {
        return -1;
      }
    } catch (err) {
      if (this.released || this.player !== player) {
        return -1;
      }
      try {
        player.url = url;
      } catch (fallbackErr) {
        const bizErr = fallbackErr as BusinessError;
        this.emitError(bizErr.code ?? -1, bizErr.message ?? `${fallbackErr}`);
        this.releaseTexture();
        return -1;
      }
    }
    return texId;
  }

  private registerCallbacks(player: media.AVPlayer): void {
    this.stateChangeHandler = (state: media.AVPlayerState) => {
      if (this.released || this.player !== player) {
        return;
      }
      switch (state) {
        case "initialized": {
          try {
            player.audioRendererInfo = {
              usage: audio.StreamUsage.STREAM_USAGE_MOVIE,
              rendererFlags: 0,
            };
          } catch (_) {
            // 某些版本若不允许此时设渲染属性，沿用默认即可
          }
          if (this.surfaceId.length > 0) {
            this.bindSurfaceAndPrepare(player);
          }
          break;
        }
        case "prepared": {
          this.preparing = false;
          try {
            player.videoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_FIT;
          } catch (_) {}
          const w = player.width > 0 ? player.width : this.preferredWidth;
          const h = player.height > 0 ? player.height : this.preferredHeight;
          this.updateTextureSize(w, h);
          this.plugin.emitEvent("ready", {
            playerId: this.playerId,
            durationMs: player.duration > 0 ? player.duration : 0,
            width: w,
            height: h,
          });
          this.plugin.emitEvent("buffering", {
            playerId: this.playerId,
            buffering: false,
          });
          if (!this.appliedInitialParams) {
            this.appliedInitialParams = true;
            if (this.volume < 0.999) {
              try {
                player.setVolume(this.volume);
              } catch (_) {}
            }
            if (Math.abs(this.speed - 1.0) > 0.01) {
              applyPlaybackRate(player, this.speed);
            }
            if (this.expectAudio) {
              this.verifyAudioTrack(player);
            }
            if (this.pendingSeekMs > 0) {
              const target =
                player.duration > 0
                  ? Math.min(this.pendingSeekMs, player.duration)
                  : this.pendingSeekMs;
              this.pendingSeekMs = 0;
              this.pendingSeekUntilMs = Date.now() + 1500;
              try {
                player.seek(target, media.SeekMode.SEEK_CLOSEST);
              } catch (_) {
                this.pendingSeekUntilMs = 0;
              }
            }
            if (this.isBackgroundVideoMuted || this.plugin.isBackgroundVideoMuted()) {
              this.isBackgroundVideoMuted = true;
              if (this.backgroundMuteAtMs === 0) {
                this.backgroundMuteAtMs = Date.now();
              }
              if (this.autoPlay) {
                this.wasPlayingBeforeBackground = true;
              }
              void this.applyVideoMute(player, true).finally(() => {
                if (!this.released && this.player === player && this.autoPlay) {
                  player.play().catch((err: BusinessError) => {
                    this.emitError(err.code ?? -1, err.message ?? "play failed");
                  });
                }
              });
            } else if (this.autoPlay) {
              player.play().catch((err: BusinessError) => {
                this.emitError(err.code ?? -1, err.message ?? "play failed");
              });
            }
          }
          break;
        }
        case "playing": {
          this.plugin.emitEvent("buffering", {
            playerId: this.playerId,
            buffering: false,
          });
          this.plugin.emitEvent("playing", {
            playerId: this.playerId,
            playing: true,
          });
          break;
        }
        case "paused": {
          this.clearAwaitingResumeFrame();
          this.plugin.emitEvent("playing", {
            playerId: this.playerId,
            playing: false,
          });
          break;
        }
        case "completed": {
          this.clearAwaitingResumeFrame();
          this.plugin.emitEvent("playing", {
            playerId: this.playerId,
            playing: false,
          });
          this.plugin.emitEvent("completed", {
            playerId: this.playerId,
          });
          break;
        }
        case "error": {
          this.clearAwaitingResumeFrame();
          this.emitError(-1, "AVPlayer entered error state");
          break;
        }
        case "stopped":
        case "released": {
          this.clearAwaitingResumeFrame();
          break;
        }
        default:
          break;
      }
    };

    this.errorHandler = (err: BusinessError) => {
      if (this.released || this.player !== player) {
        return;
      }
      this.clearAwaitingResumeFrame();
      this.emitError(err.code ?? -1, err.message ?? "AVPlayer error");
    };

    this.timeUpdateHandler = (timeMs: number) => {
      if (this.released || this.player !== player) {
        return;
      }
      const now = Date.now();
      if (this.pendingSeekUntilMs > now) {
        return;
      }
      if (timeMs > 0 && now - this.lastPositionEmitAt < 95) {
        return;
      }
      this.lastPositionEmitAt = now;
      this.plugin.emitEvent("position", {
        playerId: this.playerId,
        positionMs: timeMs >= 0 ? timeMs : 0,
      });
    };

    this.bufferingHandler = (infoType: media.BufferingInfoType, value: number) => {
      if (this.released || this.player !== player) {
        return;
      }
      if (infoType === media.BufferingInfoType.BUFFERING_START) {
        this.plugin.emitEvent("buffering", {
          playerId: this.playerId,
          buffering: true,
        });
      } else if (infoType === media.BufferingInfoType.BUFFERING_END) {
        this.plugin.emitEvent("buffering", {
          playerId: this.playerId,
          buffering: false,
        });
      } else if (infoType === media.BufferingInfoType.CACHED_DURATION) {
        const cur = player.currentTime >= 0 ? player.currentTime : 0;
        const dur = player.duration > 0 ? player.duration : 0;
        let bufferedMs = cur + Math.max(0, value);
        if (dur > 0 && bufferedMs > dur) {
          bufferedMs = dur;
        }
        this.plugin.emitEvent("buffered", {
          playerId: this.playerId,
          bufferedMs: bufferedMs,
        });
      }
    };

    this.videoSizeHandler = (width: number, height: number) => {
      if (this.released || this.player !== player) {
        return;
      }
      if (width > 0 && height > 0) {
        this.updateTextureSize(width, height);
        this.plugin.emitEvent("videoSize", {
          playerId: this.playerId,
          width: width,
          height: height,
        });
      }
    };

    this.seekDoneHandler = (positionMs: number) => {
      if (this.released || this.player !== player) {
        return;
      }
      this.pendingSeekUntilMs = 0;
      this.lastPositionEmitAt = Date.now();
      this.plugin.emitEvent("position", {
        playerId: this.playerId,
        positionMs: positionMs >= 0 ? positionMs : 0,
      });
    };

    this.audioInterruptHandler = (info: audio.InterruptEvent) => {
      if (this.released || this.player !== player) {
        return;
      }
      if (info.forceType === audio.InterruptForceType.INTERRUPT_FORCE) {
        if (
          info.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE ||
          info.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP
        ) {
          this.autoPlay = false;
          this.plugin.emitEvent("playing", {
            playerId: this.playerId,
            playing: false,
          });
        }
      } else if (
        info.forceType === audio.InterruptForceType.INTERRUPT_SHARE &&
        info.hintType === audio.InterruptHint.INTERRUPT_HINT_RESUME
      ) {
        void this.play();
      }
    };

    this.startRenderFrameHandler = () => {
      if (this.released || this.player !== player) {
        return;
      }
      if (this.awaitingResumeFrame) {
        const elapsedMs = this.resumeMuteUnmutedAtMs > 0 ? Date.now() - this.resumeMuteUnmutedAtMs : 0;
        this.awaitingResumeFrame = false;
        this.resumeMuteUnmutedAtMs = 0;
        console.info("OhosAvPlayer", `resumeFrameRendered elapsedMs=${elapsedMs}`);
        this.plugin.emitEvent("resumeFrameRendered", {
          playerId: this.playerId,
        });
      }
    };

    player.on("stateChange", this.stateChangeHandler);
    player.on("error", this.errorHandler);
    player.on("timeUpdate", this.timeUpdateHandler);
    player.on("bufferingUpdate", this.bufferingHandler);
    player.on("videoSizeChange", this.videoSizeHandler);
    player.on("seekDone", this.seekDoneHandler);
    player.on("audioInterrupt", this.audioInterruptHandler);
    player.on("startRenderFrame", this.startRenderFrameHandler);
  }

  private verifyAudioTrack(player: media.AVPlayer): void {
    player.getTrackDescription().then((tracks: Array<media.MediaDescription>) => {
      if (this.released || this.player !== player || !this.expectAudio) {
        return;
      }
      if (!tracks || tracks.length === 0) {
        return;
      }
      let hasAudio = false;
      for (let i = 0; i < tracks.length; i += 1) {
        const trackType = tracks[i][media.MediaDescriptionKey.MD_KEY_TRACK_TYPE];
        if (trackType === media.MediaType.MEDIA_TYPE_AUD) {
          hasAudio = true;
          break;
        }
      }
      if (!hasAudio) {
        this.emitError(-2, "AVPlayer prepared without audio track");
      }
    }).catch(() => {
      // Ignore query errors on runtimes that don't expose DASH track metadata
    });
  }

  private bindSurfaceAndPrepare(player: media.AVPlayer): void {
    if (this.released || this.preparing || this.surfaceId.length === 0) {
      return;
    }
    this.preparing = true;
    try {
      player.surfaceId = this.surfaceId;
      player.prepare().catch((err: BusinessError) => {
        this.preparing = false;
        this.emitError(err.code ?? -1, err.message ?? "prepare failed");
      });
    } catch (err) {
      this.preparing = false;
      const bizErr = err as BusinessError;
      this.emitError(bizErr.code ?? -1, bizErr.message ?? `${err}`);
    }
  }

  private emitError(code: number, message: string): void {
    if (this.released || this.errorReported) {
      return;
    }
    this.errorReported = true;
    this.plugin.emitEvent("error", {
      playerId: this.playerId,
      code: code,
      message: message,
    });
  }

  async play(): Promise<void> {
    this.autoPlay = true;
    const op = this.playbackOpQueue.then(async () => {
      const player = this.player;
      if (!player || this.released || !this.autoPlay) {
        return;
      }
      const state = player.state;
      if (state === "prepared" || state === "paused" || state === "completed") {
        try {
          await player.play();
        } catch (err) {
          const bizErr = err as BusinessError;
          this.emitError(bizErr.code ?? -1, bizErr.message ?? "play failed");
        }
      }
    });
    this.playbackOpQueue = op.catch(() => {});
    await op;
  }

  async pause(): Promise<void> {
    this.autoPlay = false;
    this.clearAwaitingResumeFrame();
    const op = this.playbackOpQueue.then(async () => {
      const player = this.player;
      if (!player || this.released || this.autoPlay) {
        return;
      }
      if (player.state === "playing") {
        try {
          await player.pause();
        } catch (_) {}
      }
    });
    this.playbackOpQueue = op.catch(() => {});
    await op;
  }

  seek(positionMs: number, syncOnly: boolean = false): void {
    this.clearAwaitingResumeFrame();
    const clamped = positionMs < 0 ? 0 : positionMs;
    this.pendingSeekMs = clamped;
    const player = this.player;
    if (!player || this.released) {
      return;
    }
    const state = player.state;
    if (this.isControllableState(state)) {
      this.pendingSeekMs = 0;
      this.pendingSeekUntilMs = Date.now() + (state === "completed" ? 400 : 1500);
      try {
        player.seek(
          clamped,
          syncOnly ? media.SeekMode.SEEK_NEXT_SYNC : media.SeekMode.SEEK_CLOSEST,
        );
      } catch (_) {
        this.pendingSeekUntilMs = 0;
      }
    }
  }

  private isControllableState(state: media.AVPlayerState): boolean {
    return (
      state === "prepared" ||
      state === "playing" ||
      state === "paused" ||
      state === "completed"
    );
  }

  private async applyVideoMute(player: media.AVPlayer, muted: boolean): Promise<boolean> {
    if (this.released || this.player !== player || !this.isControllableState(player.state)) {
      return false;
    }
    try {
      await player.setMediaMuted(media.MediaType.MEDIA_TYPE_VID, muted);
      this.videoMuteSupported = true;
      this.videoMuteApplied = muted;
      return true;
    } catch (_) {
      this.videoMuteSupported = false;
      this.videoMuteApplied = false;
      return false;
    }
  }

  private clearAwaitingResumeFrame(): void {
    this.awaitingResumeFrame = false;
    this.resumeMuteUnmutedAtMs = 0;
  }

  async setVideoMuted(muted: boolean): Promise<void> {
    const player = this.player;
    if (muted) {
      if (this.isBackgroundVideoMuted) {
        return;
      }
      this.clearAwaitingResumeFrame();
      this.isBackgroundVideoMuted = true;
      this.backgroundMuteAtMs = Date.now();
      this.wasPlayingBeforeBackground = player?.state === "playing";
      if (player && !this.released && this.isControllableState(player.state)) {
        await this.applyVideoMute(player, true);
      }
      return;
    }

    this.isBackgroundVideoMuted = false;
    const elapsedMs = this.backgroundMuteAtMs > 0 ? Date.now() - this.backgroundMuteAtMs : 0;
    this.backgroundMuteAtMs = 0;
    const wasMuted = this.videoMuteApplied;
    this.videoMuteApplied = false;
    const wasPlaying = this.wasPlayingBeforeBackground;
    this.wasPlayingBeforeBackground = false;

    if (!player || this.released || !this.isControllableState(player.state)) {
      this.clearAwaitingResumeFrame();
      return;
    }
    if (wasMuted) {
      if (player.state === "playing" && wasPlaying) {
        this.awaitingResumeFrame = true;
        this.resumeMuteUnmutedAtMs = Date.now();
      } else {
        this.clearAwaitingResumeFrame();
      }
      const unmuted = await this.applyVideoMute(player, false);
      if (!unmuted) {
        this.clearAwaitingResumeFrame();
      }
      return;
    }
    this.clearAwaitingResumeFrame();
    if (elapsedMs > 1500 && player.state === "playing" && wasPlaying) {
      this.seek(player.currentTime, true);
    }
  }

  setSpeed(speed: number): void {
    this.speed = speed > 0 ? speed : 1.0;
    const player = this.player;
    if (!player || this.released) {
      return;
    }
    const state = player.state;
    if (
      state === "prepared" ||
      state === "playing" ||
      state === "paused" ||
      state === "completed"
    ) {
      applyPlaybackRate(player, this.speed);
    }
  }

  async captureScreenshot(): Promise<Uint8Array | null> {
    if (this.released || this.surfaceId.length === 0) {
      return null;
    }
    let pixelMap: image.PixelMap | null = null;
    let packer: image.ImagePacker | null = null;
    try {
      pixelMap = await image.createPixelMapFromSurface(this.surfaceId);
      packer = image.createImagePacker();
      const buffer: ArrayBuffer = await packer.packToData(pixelMap, {
        format: "image/png",
        quality: 100,
      });
      return new Uint8Array(buffer);
    } catch (err) {
      console.error("OhosAvPlayer", `screenshot failed: ${JSON.stringify(err)}`);
      return null;
    } finally {
      if (packer != null) {
        try {
          await packer.release();
        } catch (_) {}
      }
      if (pixelMap != null) {
        try {
          await pixelMap.release();
        } catch (_) {}
      }
    }
  }

  setVolume(volume: number): void {
    this.volume = Math.max(0.0, Math.min(1.0, volume));
    const player = this.player;
    if (!player || this.released) {
      return;
    }
    const state = player.state;
    if (
      state === "prepared" ||
      state === "playing" ||
      state === "paused" ||
      state === "completed"
    ) {
      try {
        player.setVolume(this.volume);
      } catch (_) {}
    }
  }

  async release(): Promise<void> {
    if (this.released) {
      return;
    }
    this.released = true;
    this.clearAwaitingResumeFrame();
    const player = this.player;
    this.player = null;
    if (player) {
      await this.disposePlayer(player);
    }
    this.releaseTexture();
  }

  private async disposePlayer(player: media.AVPlayer): Promise<void> {
    try {
      if (this.stateChangeHandler) {
        player.off("stateChange", this.stateChangeHandler);
      }
      if (this.errorHandler) {
        player.off("error", this.errorHandler);
      }
      if (this.timeUpdateHandler) {
        player.off("timeUpdate", this.timeUpdateHandler);
      }
      if (this.bufferingHandler) {
        player.off("bufferingUpdate", this.bufferingHandler);
      }
      if (this.videoSizeHandler) {
        player.off("videoSizeChange", this.videoSizeHandler);
      }
      if (this.seekDoneHandler) {
        player.off("seekDone", this.seekDoneHandler);
      }
      if (this.audioInterruptHandler) {
        player.off("audioInterrupt", this.audioInterruptHandler);
      }
      if (this.startRenderFrameHandler) {
        player.off("startRenderFrame", this.startRenderFrameHandler);
      }
    } catch (_) {}
    this.stateChangeHandler = null;
    this.errorHandler = null;
    this.timeUpdateHandler = null;
    this.bufferingHandler = null;
    this.videoSizeHandler = null;
    this.seekDoneHandler = null;
    this.audioInterruptHandler = null;
    this.startRenderFrameHandler = null;

    try {
      const state = player.state;
      if (
        state === "prepared" ||
        state === "playing" ||
        state === "paused" ||
        state === "completed"
      ) {
        await player.stop();
      }
    } catch (_) {}
    try {
      const state = player.state;
      if (state !== "idle" && state !== "released") {
        await player.reset();
      }
    } catch (_) {}
    try {
      if (player.state !== "released") {
        await player.release();
      }
    } catch (_) {}
  }
}

export default class OhosAvPlayerPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private textureRegistry: TextureRegistry | null = null;
  private sessions: Map<number, AvPlayerSession> = new Map();
  private backgroundVideoMuted: boolean = false;

  isBackgroundVideoMuted(): boolean {
    return this.backgroundVideoMuted;
  }

  getUniqueClassName(): string {
    return "OhosAvPlayerPlugin";
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.textureRegistry = binding.getTextureRegistry();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), AVPLAYER_CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.sessions.forEach((session: AvPlayerSession) => {
      session.release();
    });
    this.sessions.clear();
    this.textureRegistry = null;
  }

  emitEvent(method: string, args: AvPlayerEventArgs): void {
    this.channel?.invokeMethod(method, args);
  }

  private getOrCreateSession(playerId: number): AvPlayerSession {
    let session = this.sessions.get(playerId);
    if (!session) {
      session = new AvPlayerSession(playerId, this, this.textureRegistry);
      this.sessions.set(playerId, session);
    }
    return session;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    this.handleMethodCall(call, result).catch((err: BusinessError) => {
      try {
        result.error(
          String(err.code ?? "AVPLAYER_ERROR"),
          err.message ?? `${err}`,
          null,
        );
      } catch (_) {}
    });
  }

  private async handleMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    const playerId: number = call.argument("playerId") ?? -1;
    switch (call.method) {
      case "open": {
        if (playerId < 0) {
          result.error("INVALID_ARGS", "Missing playerId", null);
          return;
        }
        const url: string = call.argument("url") ?? "";
        if (url.length === 0) {
          result.error("INVALID_ARGS", "Missing url", null);
          return;
        }
        const existing = this.sessions.get(playerId);
        if (existing) {
          this.sessions.delete(playerId);
          void existing.release().catch(() => {});
        }
        const session = this.getOrCreateSession(playerId);
        const autoPlay: boolean = call.argument("autoPlay") ?? true;
        const seekMs: number = call.argument("seekMs") ?? 0;
        const speed: number = call.argument("speed") ?? 1.0;
        const volume: number = call.argument("volume") ?? 1.0;
        const width: number = call.argument("width") ?? 0;
        const height: number = call.argument("height") ?? 0;
        const expectAudio: boolean = call.argument("expectAudio") ?? false;
        const textureId = await session.open(
          url,
          autoPlay,
          seekMs,
          speed,
          volume,
          width,
          height,
          expectAudio,
        );
        result.success(textureId);
        break;
      }
      case "play": {
        await this.sessions.get(playerId)?.play();
        result.success(true);
        break;
      }
      case "pause": {
        await this.sessions.get(playerId)?.pause();
        result.success(true);
        break;
      }
      case "seek": {
        const positionMs: number = call.argument("positionMs") ?? 0;
        this.sessions.get(playerId)?.seek(positionMs);
        result.success(true);
        break;
      }
      case "setSpeed": {
        const speed: number = call.argument("speed") ?? 1.0;
        this.sessions.get(playerId)?.setSpeed(speed);
        result.success(true);
        break;
      }
      case "setVolume": {
        const volume: number = call.argument("volume") ?? 1.0;
        this.sessions.get(playerId)?.setVolume(volume);
        result.success(true);
        break;
      }
      case "setVideoMuted": {
        const muted: boolean = call.argument("muted") ?? false;
        this.backgroundVideoMuted = muted;
        await this.sessions.get(playerId)?.setVideoMuted(muted);
        result.success(true);
        break;
      }
      case "setTransform": {
        // Transform (flipX/flipY/rotate) is applied in Dart via Transform around Texture.
        result.success(true);
        break;
      }
      case "screenshot": {
        const bytes = await this.sessions.get(playerId)?.captureScreenshot() ?? null;
        result.success(bytes);
        break;
      }
      case "release": {
        const awaitRelease: boolean = call.argument("awaitRelease") ?? false;
        const session = this.sessions.get(playerId);
        if (session) {
          this.sessions.delete(playerId);
          if (awaitRelease) {
            await session.release().catch(() => {});
          } else {
            void session.release().catch(() => {});
          }
        }
        result.success(true);
        break;
      }
      default:
        result.notImplemented();
        break;
    }
  }
}
