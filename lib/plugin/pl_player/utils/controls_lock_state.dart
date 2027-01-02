import 'dart:async';

import 'package:get/get_rx/src/rx_types/rx_types.dart';

/// 管理全屏播放器的控制栏锁定状态及左侧锁按钮的独立显隐与自动隐藏倒计时。
///
/// 锁定期间，常规控制栏（顶部/底部/右侧快捷按钮）保持隐藏且手势禁用；
/// 左侧锁按钮通过 [showLockBtn] 独立控制显隐，并在无操作后自动淡出。
class ControlsLockState {
  ControlsLockState({
    required Duration Function() autoHideDuration,
  }) : _autoHideDuration = autoHideDuration;

  final Duration Function() _autoHideDuration;

  final RxBool controlsLock = false.obs;
  final RxBool showLockBtn = false.obs;
  Timer? _lockTimer;

  /// 当前左侧锁按钮是否应可见且可响应点击。
  ///
  /// - 锁定时由 [showLockBtn] 决定；
  /// - 未锁定时跟随常规控制栏 [showControls]。
  bool isLockBtnVisible(bool showControls) =>
      controlsLock.value ? showLockBtn.value : showControls;

  /// 切换锁定状态。
  ///
  /// [locked] 为 `true` 时立即隐藏常规控制栏（由 [onHideControls] 执行），
  /// 并保持左侧「已锁定」按钮可见且启动自动隐藏倒计时。
  /// [locked] 为 `false` 时取消锁按钮倒计时并恢复显示常规控制栏（由 [onShowControls] 执行）。
  void setLocked(
    bool locked, {
    void Function()? onHideControls,
    void Function()? onShowControls,
  }) {
    controlsLock.value = locked;
    if (locked) {
      onHideControls?.call();
      setLockBtnVisible(true);
    } else {
      setLockBtnVisible(false);
      onShowControls?.call();
    }
  }

  /// 锁定状态下单击屏幕时切换左侧锁按钮的显示/隐藏。
  ///
  /// 未锁定时不执行任何操作。
  void toggleLockBtn() {
    if (!controlsLock.value) return;
    setLockBtnVisible(!showLockBtn.value);
  }

  /// 设置锁定状态下左侧锁按钮的显隐并管理自动隐藏倒计时。
  void setLockBtnVisible(bool visible) {
    _lockTimer?.cancel();
    _lockTimer = null;
    showLockBtn.value = visible;
    if (visible && controlsLock.value) {
      _lockTimer = Timer(_autoHideDuration(), () {
        _lockTimer = null;
        if (controlsLock.value) {
          showLockBtn.value = false;
        }
      });
    }
  }

  /// 重置锁定状态与锁按钮倒计时（用于退出全屏、切集/切页或销毁播放器）。
  void reset() {
    _lockTimer?.cancel();
    _lockTimer = null;
    controlsLock.value = false;
    showLockBtn.value = false;
  }

  void dispose() {
    reset();
  }
}
