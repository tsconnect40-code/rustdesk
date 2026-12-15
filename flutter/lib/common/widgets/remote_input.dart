import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';

import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/input_model.dart';

import './gestures.dart';
import './ts_touch.dart';

class RawKeyFocusScope extends StatelessWidget {
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;
  final InputModel inputModel;
  final Widget child;

  RawKeyFocusScope({
    this.focusNode,
    this.onFocusChange,
    required this.inputModel,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    // https://github.com/flutter/flutter/issues/154053
    final useRawKeyEvents = isLinux && !isWeb;
    // FIXME: On Windows, `AltGr` will generate `Alt` and `Control` key events,
    // while `Alt` and `Control` are separated key events for en-US input method.
    return FocusScope(
        autofocus: true,
        child: Focus(
            autofocus: true,
            canRequestFocus: true,
            focusNode: focusNode,
            onFocusChange: onFocusChange,
            onKey: useRawKeyEvents
                ? (FocusNode data, RawKeyEvent event) =>
                    inputModel.handleRawKeyEvent(event)
                : null,
            onKeyEvent: useRawKeyEvents
                ? null
                : (FocusNode node, KeyEvent event) =>
                    inputModel.handleKeyEvent(event),
            child: child));
  }
}

// For virtual mouse when using the mouse mode on mobile.
// Special hold-drag mode: one finger holds a button (left/right button), another finger pans.
// This flag is to override the scale gesture to a pan gesture.
bool isSpecialHoldDragActive = false;
// Cache the last focal point to calculate deltas in special hold-drag mode.
Offset _lastSpecialHoldDragFocalPoint = Offset.zero;

class RawTouchGestureDetectorRegion extends StatefulWidget {
  final Widget child;
  final FFI ffi;
  final bool isCamera;
  late final InputModel inputModel = ffi.inputModel;
  late final FfiModel ffiModel = ffi.ffiModel;

  RawTouchGestureDetectorRegion({
    required this.child,
    required this.ffi,
    this.isCamera = false,
  });

  @override
  State<RawTouchGestureDetectorRegion> createState() =>
      _RawTouchGestureDetectorRegionState();
}

/// touchMode only:
///   LongPress -> right click
///   OneFingerPan -> start/end -> left down start/end
///   onDoubleTapDown -> move to
///   onLongPressDown => move to
///
/// mouseMode only:
///   DoubleFiner -> right click
///   HoldDrag -> left drag
class _RawTouchGestureDetectorRegionState
    extends State<RawTouchGestureDetectorRegion> {
  Offset _cacheLongPressPosition = Offset(0, 0);
  // Timestamp of the last long press event.
  int _cacheLongPressPositionTs = 0;
  double _mouseScrollIntegral = 0; // mouse scroll speed controller
  double _scale = 1;

  // Workaround tap down event when two fingers are used to scale(mobile)
  TapDownDetails? _lastTapDownDetails;

  PointerDeviceKind? lastDeviceKind;

  // For touch mode, onDoubleTap
  // `onDoubleTap()` does not provide the position of the tap event.
  Offset _lastPosOfDoubleTapDown = Offset.zero;
  bool _touchModePanStarted = false;
  Offset _doubleFinerTapPosition = Offset.zero;

  // For mouse mode, we need to block the events when the cursor is in a blocked area.
  // So we need to cache the last tap down position.
  Offset? _lastTapDownPositionForMouseMode;
  // Cache global position for onTap (which lacks position info).
  Offset? _lastTapDownGlobalPosition;

  FFI get ffi => widget.ffi;
  FfiModel get ffiModel => widget.ffiModel;
  InputModel get inputModel => widget.inputModel;
  bool get handleTouch => (isDesktop || isWebDesktop) || ffiModel.touchMode;
  SessionID get sessionId => ffi.sessionId;
  bool get canvasLocked => isMobile && ffi.canvasModel.locked;

  // TS원격 touch extras (phone -> PC).
  late final TsScroller _tsScroll = TsScroller(ffi);
  final TsPointerAccel _tsAccel = TsPointerAccel();
  final TsThreeFinger _tsThree = TsThreeFinger();
  int _tsTwoMode = 0; // 0 undecided, 1 scroll, 2 zoom, 3 canvas move
  Offset _tsTwoAccum = Offset.zero;
  // Instant taps: last click, to keep a double tap on the same PC point.
  int _tsLastTapMs = 0;
  Offset _tsLastTapPos = Offset.zero;
  // Long press: release = right click, move = left drag.
  bool _tsLpActive = false;
  bool _tsLpDrag = false;
  Offset _tsLpLast = Offset.zero;
  // Touch mode: one-finger drag moves the view, then scrolls the PC.
  bool _tsViewPan = false;
  bool _tsOneScrolled = false;
  // A touch that only stopped a scroll fling is not a click.
  int _tsFlingStopMs = 0;
  bool get _tsMobile => isMobile && !ffiModel.isPeerAndroid;
  bool get _tsSuppress => isMobile && _tsThree.recentlyMulti;

  @override
  void initState() {
    super.initState();
    if (isMobile) {
      TsTouch.load();
      _tsThree.onAction = (a) => tsRunThreeAction(ffi, a);
      _tsThree.onQuickTap = _tsQuickTap;
    }
  }

  @override
  void dispose() {
    _tsScroll.stopFling();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final detector = RawGestureDetector(
      child: widget.child,
      gestures: makeGestures(context),
    );
    if (!isMobile) return detector;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        TsTouch.pointersDown++;
        if (_tsScroll.flinging) {
          _tsFlingStopMs = DateTime.now().millisecondsSinceEpoch;
        }
        _tsScroll.stopFling();
        _tsThree.down(e);
      },
      onPointerMove: _tsThree.move,
      onPointerUp: (e) {
        TsTouch.pointersDown = max(0, TsTouch.pointersDown - 1);
        _tsThree.up(e);
      },
      onPointerCancel: (e) {
        TsTouch.pointersDown = max(0, TsTouch.pointersDown - 1);
        _tsThree.up(e, cancel: true);
      },
      child: detector,
    );
  }
  bool isNotTouchBasedDevice() {
    return !kTouchBasedDeviceKinds.contains(lastDeviceKind);
  }

  // Mobile, mouse mode.
  // Check if should block the mouse tap event (`_lastTapDownPositionForMouseMode`).
  bool shouldBlockMouseModeEvent() {
    return _lastTapDownPositionForMouseMode != null &&
        ffi.cursorModel.shouldBlock(_lastTapDownPositionForMouseMode!.dx,
            _lastTapDownPositionForMouseMode!.dy);
  }

  onTapDown(TapDownDetails d) async {
    lastDeviceKind = d.kind;
    _lastTapDownGlobalPosition = d.globalPosition;
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (handleTouch) {
      _lastPosOfDoubleTapDown = d.localPosition;
      // Desktop or mobile "Touch mode"
      _lastTapDownDetails = d;
    } else {
      _lastTapDownPositionForMouseMode = d.localPosition;
    }
  }

  onTapUp(TapUpDetails d) async {
    final TapDownDetails? lastTapDownDetails = _lastTapDownDetails;
    _lastTapDownDetails = null;
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (_tsSuppress || _tsMobile) return;
    // Filter duplicate touch tap events on iOS (Magic Mouse issue).
    if (inputModel.shouldIgnoreTouchTap(d.globalPosition)) {
      return;
    }
    if (handleTouch) {
      final isMoved =
          await ffi.cursorModel.move(d.localPosition.dx, d.localPosition.dy);
      if (isMoved) {
        // If pan already handled 'down', don't send it again.
        if (lastTapDownDetails != null && !_touchModePanStarted) {
          await inputModel.tapDown(MouseButtons.left);
        }
        await inputModel.tapUp(MouseButtons.left);
      }
    }
  }

  onTap() async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (_tsSuppress || _tsMobile) return;
    // Filter duplicate touch tap events on iOS (Magic Mouse issue).
    final lastPos = _lastTapDownGlobalPosition;
    if (lastPos != null && inputModel.shouldIgnoreTouchTap(lastPos)) {
      return;
    }
    if (!handleTouch) {
      // Cannot use `_lastTapDownDetails` because Flutter calls `onTapUp` before `onTap`, clearing the cached details.
      // Using `_lastTapDownPositionForMouseMode` instead.
      if (shouldBlockMouseModeEvent()) {
        return;
      }
      // Mobile, "Mouse mode"
      await inputModel.tap(MouseButtons.left);
    }
  }

  onDoubleTapDown(TapDownDetails d) async {
    lastDeviceKind = d.kind;
    if (isNotTouchBasedDevice() || _tsMobile) {
      return;
    }
    if (handleTouch) {
      _lastPosOfDoubleTapDown = d.localPosition;
      await ffi.cursorModel.move(d.localPosition.dx, d.localPosition.dy);
    } else {
      _lastTapDownPositionForMouseMode = d.localPosition;
    }
  }

  onDoubleTap() async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (_tsSuppress || _tsMobile) return;
    if (ffiModel.touchMode && ffi.cursorModel.lastIsBlocked) {
      return;
    }
    if (handleTouch &&
        !ffi.cursorModel.isInRemoteRect(_lastPosOfDoubleTapDown)) {
      return;
    }
    // Check if the position is in a blocked area when using the mouse mode.
    if (!handleTouch) {
      if (shouldBlockMouseModeEvent()) {
        return;
      }
    }
    await inputModel.tap(MouseButtons.left);
    await inputModel.tap(MouseButtons.left);
  }

  onLongPressDown(LongPressDownDetails d) async {
    lastDeviceKind = d.kind;
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (handleTouch) {
      _lastPosOfDoubleTapDown = d.localPosition;
      _cacheLongPressPosition = d.localPosition;
      if (!ffi.cursorModel.isInRemoteRect(d.localPosition)) {
        return;
      }
      _cacheLongPressPositionTs = DateTime.now().millisecondsSinceEpoch;
      if (ffiModel.isPeerMobile) {
        await ffi.cursorModel
            .move(_cacheLongPressPosition.dx, _cacheLongPressPosition.dy);
        await inputModel.tapDown(MouseButtons.left);
      }
    } else {
      _lastTapDownPositionForMouseMode = d.localPosition;
    }
  }

  onLongPressUp() async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (_tsMobile) {
      if (!_tsLpActive) return;
      _tsLpActive = false;
      if (_tsLpDrag) {
        _tsLpDrag = false;
        await inputModel.sendMouse('up', MouseButtons.left);
      } else if (!_tsSuppress) {
        await inputModel.tap(MouseButtons.right);
      }
      return;
    }
    if (handleTouch) {
      await inputModel.tapUp(MouseButtons.left);
    }
  }

  // for mobiles
  onLongPress() async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (_tsSuppress) return;
    if (_tsMobile) {
      // 0.5 s hold: buzz now; lifting = right click, moving = left drag.
      if (handleTouch) {
        if (!await ffi.cursorModel
            .move(_cacheLongPressPosition.dx, _cacheLongPressPosition.dy)) {
          return;
        }
        _tsLpLast = _cacheLongPressPosition;
      } else {
        if (shouldBlockMouseModeEvent()) return;
        _tsLpLast = _lastTapDownPositionForMouseMode ?? Offset.zero;
        _tsAccel.reset();
      }
      _tsLpActive = true;
      _tsLpDrag = false;
      TsTouch.haptic();
      return;
    }
    if (!ffi.ffiModel.isPeerMobile) {
      if (handleTouch) {
        final isMoved = await ffi.cursorModel
            .move(_cacheLongPressPosition.dx, _cacheLongPressPosition.dy);
        if (!isMoved) {
          return;
        }
      } else {
        if (shouldBlockMouseModeEvent()) {
          return;
        }
      }
      if (isMobile) TsTouch.haptic();
      await inputModel.tap(MouseButtons.right);
    } else {
      // It's better to send a message to tell the controlled device that the long press event is triggered.
      // We're now using a `TimerTask` in `InputService.kt` to decide whether to trigger the long press event.
      // It's not accurate and it's better to use the same detection logic in the controlling side.
    }
  }

  onLongPressMoveUpdate(LongPressMoveUpdateDetails d) async {
    if (_tsMobile) {
      if (!_tsLpActive || isNotTouchBasedDevice()) return;
      if (!_tsLpDrag) {
        _tsLpDrag = true;
        await inputModel.sendMouse('down', MouseButtons.left);
      }
      if (handleTouch) {
        if (ffi.cursorModel.isInRemoteRect(d.localPosition)) {
          await ffi.cursorModel.move(d.localPosition.dx, d.localPosition.dy);
        }
      } else {
        final delta = _tsAccel.apply(d.localPosition - _tsLpLast);
        await ffi.cursorModel.updatePan(delta, d.localPosition, false);
      }
      _tsLpLast = d.localPosition;
      return;
    }
    if (!ffiModel.isPeerMobile || isNotTouchBasedDevice()) {
      return;
    }
    if (handleTouch) {
      if (!ffi.cursorModel.isInRemoteRect(d.localPosition)) {
        return;
      }
      await ffi.cursorModel.move(d.localPosition.dx, d.localPosition.dy);
    }
  }

  onDoubleFinerTapDown(TapDownDetails d) async {
    lastDeviceKind = d.kind;
    if (isNotTouchBasedDevice()) {
      return;
    }
    _doubleFinerTapPosition = d.localPosition;
    // ignore for desktop and mobile
  }

  onDoubleFinerTap(TapDownDetails d) async {
    lastDeviceKind = d.kind;
    if (isNotTouchBasedDevice()) {
      return;
    }

    // mobile mouse mode or desktop touch screen
    final isMobileMouseMode =
        isMobile && (!ffiModel.touchMode || _tsMobile);
    // We can't use `d.localPosition` here because it's always (0, 0) on desktop.
    final isDesktopInRemoteRect = (isDesktop || isWebDesktop) &&
        ffi.cursorModel.isInRemoteRect(_doubleFinerTapPosition);
    if (isMobileMouseMode || isDesktopInRemoteRect) {
      if (_tsSuppress) return;
      if (_tsMobile && ffiModel.touchMode) {
        if (!await ffi.cursorModel
            .move(_doubleFinerTapPosition.dx, _doubleFinerTapPosition.dy)) {
          return;
        }
      }
      if (isMobile) TsTouch.haptic();
      await inputModel.tap(MouseButtons.right);
    }
  }

  onHoldDragStart(DragStartDetails d) async {
    lastDeviceKind = d.kind;
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (!handleTouch) {
      if (isSpecialHoldDragActive) return;
      _tsAccel.reset();
      await inputModel.sendMouse('down', MouseButtons.left);
    }
  }

  onHoldDragUpdate(DragUpdateDetails d) async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (!handleTouch) {
      if (isSpecialHoldDragActive) return;
      final delta = _tsMobile ? _tsAccel.apply(d.delta) : d.delta;
      await ffi.cursorModel.updatePan(delta, d.localPosition, handleTouch);
    }
  }

  onHoldDragEnd(DragEndDetails d) async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (!handleTouch) {
      await inputModel.sendMouse('up', MouseButtons.left);
    }
  }

  onOneFingerPanStart(BuildContext context, DragStartDetails d) async {
    final TapDownDetails? lastTapDownDetails = _lastTapDownDetails;
    _lastTapDownDetails = null;
    lastDeviceKind = d.kind ?? lastDeviceKind;
    if (isNotTouchBasedDevice()) {
      return;
    }
    _tsAccel.reset();
    if (handleTouch && _tsMobile) {
      // Touch mode: one finger moves the (zoomed) view, like a photo; what
      // the view cannot take (not zoomed, or at its edge) scrolls the PC,
      // like reading a page on the phone. Dragging on the PC is long-press
      // then move.
      _tsViewPan = true;
      _tsOneScrolled = false;
      _tsScroll.begin();
      return;
    }
    if (handleTouch) {
      if (lastTapDownDetails != null) {
        await ffi.cursorModel.move(lastTapDownDetails.localPosition.dx,
            lastTapDownDetails.localPosition.dy);
      }
      if (ffi.cursorModel.shouldBlock(d.localPosition.dx, d.localPosition.dy)) {
        return;
      }
      if (!ffi.cursorModel.isInRemoteRect(d.localPosition)) {
        return;
      }

      _touchModePanStarted = true;
      if (isDesktop || isWebDesktop) {
        ffi.cursorModel.trySetRemoteWindowCoords();
      }

      // Workaround for the issue that the first pan event is sent a long time after the start event.
      // If the time interval between the start event and the first pan event is less than 500ms,
      // we consider to use the long press position as the start position.
      //
      // TODO: We should find a better way to send the first pan event as soon as possible.
      if (DateTime.now().millisecondsSinceEpoch - _cacheLongPressPositionTs <
          500) {
        await ffi.cursorModel
            .move(_cacheLongPressPosition.dx, _cacheLongPressPosition.dy);
      }
      // In relative mouse mode, skip mouse down - only send movement via sendMobileRelativeMouseMove
      if (!inputModel.relativeMouseMode.value) {
        await inputModel.sendMouse('down', MouseButtons.left);
      }
      await ffi.cursorModel.move(d.localPosition.dx, d.localPosition.dy);
    } else {
      final offset = ffi.cursorModel.offset;
      final cursorX = offset.dx;
      final cursorY = offset.dy;
      final visible =
          ffi.cursorModel.getVisibleRect().inflate(1); // extend edges
      final size = MediaQueryData.fromView(View.of(context)).size;
      if (!visible.contains(Offset(cursorX, cursorY))) {
        await ffi.cursorModel.move(size.width / 2, size.height / 2);
      }
    }
  }

  onOneFingerPanUpdate(DragUpdateDetails d) async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (_tsViewPan) {
      final rest = _tsPanView(d.delta);
      // One-finger scroll only when turned on in the gesture panel; off, the
      // finger only moves the view (no accidental scrolling).
      if (rest != Offset.zero && TsTouch.oneScroll) {
        if (!_tsOneScrolled) _tsScrollAt(d.localPosition);
        _tsOneScrolled = true;
        _tsScroll.update(rest);
      }
      return;
    }
    if (ffi.cursorModel.shouldBlock(d.localPosition.dx, d.localPosition.dy)) {
      return;
    }
    if (handleTouch && !_touchModePanStarted) {
      return;
    }
    final delta =
        (_tsMobile && !handleTouch) ? _tsAccel.apply(d.delta) : d.delta;
    // In relative mouse mode, send delta directly without position tracking.
    if (inputModel.relativeMouseMode.value) {
      await inputModel.sendMobileRelativeMouseMove(delta.dx, delta.dy);
    } else {
      await ffi.cursorModel.updatePan(delta, d.localPosition, handleTouch);
    }
  }

  onOneFingerPanEnd(DragEndDetails d) async {
    _touchModePanStarted = false;
    if (_tsViewPan) {
      _tsViewPan = false;
      if (_tsOneScrolled) _tsScroll.end(d.velocity);
      return;
    }
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (isDesktop || isWebDesktop) {
      ffi.cursorModel.clearRemoteWindowCoords();
    }
    if (handleTouch) {
      // In relative mouse mode, skip mouse up - matches the skipped mouse down in onOneFingerPanStart
      if (!inputModel.relativeMouseMode.value) {
        await inputModel.sendMouse('up', MouseButtons.left);
      }
    }
  }

  // Reset `_touchModePanStarted` if the one-finger pan gesture is cancelled
  // or rejected by the gesture arena. Without this, the flag can remain
  // stuck in the "started" state and cause issues such as the Magic Mouse
  // double-click problem on iPad with magic mouse.
  /// Touch mode: put the PC pointer under the finger before scrolling, so
  /// the part of the page being touched is what scrolls. Mouse mode keeps
  /// the pointer where it is.
  void _tsScrollAt(Offset local) {
    if (handleTouch) ffi.cursorModel.move(local.dx, local.dy);
  }

  onOneFingerPanCancel() {
    _touchModePanStarted = false;
    _tsViewPan = false;
  }

  /// Move the view by [delta], only along an axis where the zoomed screen is
  /// bigger than the phone, and never past the screen's edges. Returns the
  /// part of [delta] the view could not take.
  Offset _tsPanView(Offset delta) {
    if (canvasLocked) return delta;
    final c = ffi.canvasModel;
    final iw = c.getDisplayWidth() * c.scale;
    final ih = c.getDisplayHeight() * c.scale;
    final vw = c.size.width, vh = c.size.height;
    var dx = 0.0, dy = 0.0;
    if (iw > vw) dx = (c.x + delta.dx).clamp(vw - iw, 0.0) - c.x;
    final adj = c.getAdjustY();
    if (ih + adj > vh) dy = (c.y + delta.dy).clamp(vh - ih - adj, 0.0) - c.y;
    if (dx != 0) c.panX(dx);
    if (dy != 0) c.panY(dy);
    return delta - Offset(dx, dy);
  }

  /// After a pinch or move: center the screen along an axis where it is
  /// smaller than the phone, and pull it back inside along the others.
  void _tsSettleView() {
    if (canvasLocked) return;
    final c = ffi.canvasModel;
    final iw = c.getDisplayWidth() * c.scale;
    final ih = c.getDisplayHeight() * c.scale;
    final vw = c.size.width, vh = c.size.height;
    final adj = c.getAdjustY();
    final tx = iw <= vw ? (vw - iw) / 2 : c.x.clamp(vw - iw, 0.0);
    final ty = ih + adj <= vh ? (vh - ih) / 2 : c.y.clamp(vh - ih - adj, 0.0);
    if (tx != c.x) c.panX(tx - c.x);
    if (ty != c.y) c.panY(ty - c.y);
  }

  /// A quick one-finger tap: left click right away (see TsThreeFinger).
  Future<void> _tsQuickTap(Offset local) async {
    if (!_tsMobile || _tsSuppress) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _tsFlingStopMs < 600) return;
    // A second tap close by keeps the first point, so the PC sees a double click.
    final again = now - _tsLastTapMs < 450 && (local - _tsLastTapPos).distance < 30;
    final p = again ? _tsLastTapPos : local;
    if (ffiModel.touchMode) {
      if (!ffi.cursorModel.isInRemoteRect(p)) return;
      if (!await ffi.cursorModel.move(p.dx, p.dy)) return;
    } else {
      _lastTapDownPositionForMouseMode = local;
      if (shouldBlockMouseModeEvent()) return;
    }
    _tsLastTapMs = now;
    _tsLastTapPos = p;
    await inputModel.tap(MouseButtons.left);
  }

  // scale + pan event
  onTwoFingerScaleStart(ScaleStartDetails d) {
    _lastTapDownDetails = null;
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (isSpecialHoldDragActive) {
      // Initialize the last focal point to calculate deltas manually.
      _lastSpecialHoldDragFocalPoint = d.focalPoint;
    }
    _tsTwoMode = 0;
    _tsTwoAccum = Offset.zero;
    _tsScroll.begin();
  }

  onTwoFingerScaleUpdate(ScaleUpdateDetails d) async {
    if (isNotTouchBasedDevice()) {
      return;
    }

    // If in special drag mode, perform a pan instead of a scale.
    if (isSpecialHoldDragActive) {
      // Calculate delta manually to avoid the jumpy behavior.
      final delta = d.focalPoint - _lastSpecialHoldDragFocalPoint;
      _lastSpecialHoldDragFocalPoint = d.focalPoint;
      await ffi.cursorModel.updatePan(delta * 2.0, d.focalPoint, handleTouch);
      return;
    }

    if (_tsMobile) {
      if (_tsThree.activeCount >= 3) return;
      if (_tsTwoMode == 0) {
        _tsTwoAccum += d.focalPointDelta;
        if (_tsThree.twoHoldArmed) {
          // held still ~0.6s first: move/zoom the canvas, no PC scroll
          _tsTwoMode = 3;
          _scale = d.scale;
        } else if (_tsTwoAccum.distance > 14 && (d.scale - 1).abs() < 0.15) {
          // a swipe whose finger gap drifts a little is still a scroll
          _tsTwoMode = 1;
          _tsScrollAt(d.localFocalPoint);
          _tsScroll.update(_tsTwoAccum);
          return;
        } else if ((d.scale - 1).abs() > 0.15) {
          _tsTwoMode = 2;
          _scale = 1;
        } else if (_tsTwoAccum.distance > 14) {
          _tsTwoMode = 1;
          _tsScrollAt(d.localFocalPoint);
          _tsScroll.update(_tsTwoAccum);
          return;
        } else {
          return;
        }
      }
      if (_tsTwoMode == 1) {
        _tsScroll.update(d.focalPointDelta);
        return;
      }
    }
    if (canvasLocked) return;
    if ((isDesktop || isWebDesktop)) {
      final scale = ((d.scale - _scale) * 1000).toInt();
      _scale = d.scale;

      if (scale != 0) {
        if (widget.isCamera) return;
        await bind.sessionSendPointer(
            sessionId: sessionId,
            msg: json.encode(
                PointerEventToRust(kPointerEventKindTouch, 'scale', scale)
                    .toJson()));
      }
    } else {
      // mobile
      ffi.canvasModel.updateScale(d.scale / _scale, d.focalPoint);
      _scale = d.scale;
      ffi.canvasModel.panX(d.focalPointDelta.dx);
      ffi.canvasModel.panY(d.focalPointDelta.dy);
    }
  }

  onTwoFingerScaleEnd(ScaleEndDetails d) async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if ((isDesktop || isWebDesktop)) {
      if (widget.isCamera) return;
      await bind.sessionSendPointer(
          sessionId: sessionId,
          msg: json.encode(
              PointerEventToRust(kPointerEventKindTouch, 'scale', 0).toJson()));
    } else {
      // mobile
      if (_tsTwoMode == 1 && _tsThree.activeCount < 3) {
        _tsScroll.end(d.velocity);
      }
      if (_tsMobile && (_tsTwoMode == 2 || _tsTwoMode == 3)) _tsSettleView();
      _tsTwoMode = 0;
      _scale = 1;
      // No idea why we need to set the view style to "" here.
      // bind.sessionSetViewStyle(sessionId: sessionId, value: "");
    }
    if (!isSpecialHoldDragActive) {
      await inputModel.sendMouse('up', MouseButtons.left);
    }
  }

  get onHoldDragCancel => null;
  get onThreeFingerVerticalDragUpdate => (isMobile || ffi.ffiModel.isPeerAndroid)
      ? null
      : (d) {
          _mouseScrollIntegral += d.delta.dy / 4;
          if (_mouseScrollIntegral > 1) {
            inputModel.scroll(1);
            _mouseScrollIntegral = 0;
          } else if (_mouseScrollIntegral < -1) {
            inputModel.scroll(-1);
            _mouseScrollIntegral = 0;
          }
        };

  makeGestures(BuildContext context) {
    return <Type, GestureRecognizerFactory>{
      // Official
      TapGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
              () => TsTapGestureRecognizer(), (instance) {
        instance
          ..onTapDown = onTapDown
          ..onTapUp = onTapUp
          ..onTap = onTap;
      }),
      DoubleTapGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
              () => TsDoubleTapGestureRecognizer(), (instance) {
        instance
          ..onDoubleTapDown = onDoubleTapDown
          ..onDoubleTap = onDoubleTap;
      }),
      LongPressGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => TsLongPressGestureRecognizer(), (instance) {
        instance
          ..onLongPressDown = onLongPressDown
          ..onLongPressUp = onLongPressUp
          ..onLongPress = onLongPress
          ..onLongPressMoveUpdate = onLongPressMoveUpdate;
      }),
      // Customized
      HoldTapMoveGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<HoldTapMoveGestureRecognizer>(
              () => HoldTapMoveGestureRecognizer(),
              (instance) => instance
                ..onHoldDragStart = onHoldDragStart
                ..onHoldDragUpdate = onHoldDragUpdate
                ..onHoldDragCancel = onHoldDragCancel
                ..onHoldDragEnd = onHoldDragEnd),
      DoubleFinerTapGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<DoubleFinerTapGestureRecognizer>(
              () => DoubleFinerTapGestureRecognizer(), (instance) {
        instance
          ..onDoubleFinerTap = onDoubleFinerTap
          ..onDoubleFinerTapDown = onDoubleFinerTapDown;
      }),
      CustomTouchGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
              () => CustomTouchGestureRecognizer(), (instance) {
        instance.onOneFingerPanStart =
            (DragStartDetails d) => onOneFingerPanStart(context, d);
        instance
          ..onOneFingerPanUpdate = onOneFingerPanUpdate
          ..onOneFingerPanEnd = onOneFingerPanEnd
          ..onOneFingerPanCancel = onOneFingerPanCancel
          ..onTwoFingerScaleStart = onTwoFingerScaleStart
          ..onTwoFingerScaleUpdate = onTwoFingerScaleUpdate
          ..onTwoFingerScaleEnd = onTwoFingerScaleEnd
          ..onThreeFingerVerticalDragUpdate = onThreeFingerVerticalDragUpdate;
      }),
    };
  }
}

class RawPointerMouseRegion extends StatelessWidget {
  final InputModel inputModel;
  final Widget child;
  final MouseCursor? cursor;
  final PointerEnterEventListener? onEnter;
  final PointerExitEventListener? onExit;
  final PointerDownEventListener? onPointerDown;
  final PointerUpEventListener? onPointerUp;

  RawPointerMouseRegion({
    this.onEnter,
    this.onExit,
    this.cursor,
    this.onPointerDown,
    this.onPointerUp,
    required this.inputModel,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerHover: inputModel.onPointHoverImage,
      onPointerDown: (evt) {
        onPointerDown?.call(evt);
        inputModel.onPointDownImage(evt);
      },
      onPointerUp: (evt) {
        onPointerUp?.call(evt);
        inputModel.onPointUpImage(evt);
      },
      onPointerMove: inputModel.onPointMoveImage,
      onPointerSignal: inputModel.onPointerSignalImage,
      onPointerPanZoomStart: inputModel.onPointerPanZoomStart,
      onPointerPanZoomUpdate: inputModel.onPointerPanZoomUpdate,
      onPointerPanZoomEnd: inputModel.onPointerPanZoomEnd,
      child: MouseRegion(
        cursor: inputModel.isViewOnly
            ? MouseCursor.defer
            : (cursor ?? MouseCursor.defer),
        onEnter: onEnter,
        onExit: onExit,
        child: child,
      ),
    );
  }
}

class CameraRawPointerMouseRegion extends StatelessWidget {
  final InputModel inputModel;
  final Widget child;
  final PointerEnterEventListener? onEnter;
  final PointerExitEventListener? onExit;
  final PointerDownEventListener? onPointerDown;
  final PointerUpEventListener? onPointerUp;

  CameraRawPointerMouseRegion({
    this.onEnter,
    this.onExit,
    this.onPointerDown,
    this.onPointerUp,
    required this.inputModel,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerHover: (evt) {
        final offset = evt.position;
        double x = offset.dx;
        double y = max(0.0, offset.dy);
        inputModel.handlePointerDevicePos(
            kPointerEventKindMouse, x, y, true, kMouseEventTypeDefault);
      },
      onPointerDown: (evt) {
        onPointerDown?.call(evt);
      },
      onPointerUp: (evt) {
        onPointerUp?.call(evt);
      },
      child: MouseRegion(
        cursor: MouseCursor.defer,
        onEnter: onEnter,
        onExit: onExit,
        child: child,
      ),
    );
  }
}
