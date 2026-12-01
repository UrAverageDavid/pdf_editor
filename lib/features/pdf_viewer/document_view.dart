import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ViewFocusEvent, ViewFocusState;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';

import '../annotations/editor_controller.dart';
import '../annotations/ink.dart';
import '../annotations/ink_filter.dart';
import '../annotations/ink_painter.dart';
import '../annotations/ink_predictor.dart';
import '../annotations/ink_trace.dart';
import '../annotations/pen_haptics.dart';
import '../annotations/shape_detector.dart';
import '../annotations/windows_wet_ink.dart';
import '../document/app_document.dart';
import 'document_scrollbar.dart';
import 'page_image.dart';
import 'render_service.dart';
import 'scroll_motion.dart';
import 'viewport_controller.dart';
import 'writing_paper_painter.dart';

class DocumentView extends StatefulWidget {
  const DocumentView({super.key, required this.editor, required this.renders,
    required this.viewport, this.writingSpacePadding = 40})
      : assert(writingSpacePadding > 0);
  final EditorController editor;
  final RenderService renders;
  final ViewportController viewport;
  /// Minimum blank space to the right of writing, in logical screen pixels.
  final double writingSpacePadding;
  @override
  State<DocumentView> createState() => DocumentViewState();
}

class DocumentViewState extends State<DocumentView>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _ink = ActiveInk();
  final _filter = InkFilter();
  final _predictor = InkPredictor();
  final _trace = InkTrace();
  Timer? _predictionExpiry;
  final _haptics = PenHaptics();
  final _wetInk = WindowsWetInk();
  final _cursor = ValueNotifier<Offset?>(null);
  bool _detectShape = false;
  late final ScrollMotion _scroll;
  bool _penInking = false;
  final _touches = <int, Offset>{};
  final _erased = <String>{};
  int? _pointer;
  int? _page;
  double? _resizedWritingWidth;
  final _noteRightEdges = <String, double>{};
  // Stored strokes are immutable. Cache normalized bounds without retaining
  // deleted strokes, and reuse them across pen-downs and zoom changes.
  final _noteMaxX = Expando<double>('note right bound');
  double _activeNotesRight = 0;
  double _committedNotesRight = 0;
  int? _resizeFrame;
  bool _erasing = false;
  Offset? _erasePosition;
  Offset? _previousErase;
  double _trackpadScale = 1;
  int _strokeSequence = 0;
  int? _edgePage;
  Rect? _edgePopup;
  Offset? _viewportOrigin;
  bool _originCheckScheduled = false;
  Timer? _viewSettleTimer;
  bool _viewMoving = false;
  DateTime _lastPen = DateTime.fromMillisecondsSinceEpoch(0);
  ViewportController get view => widget.viewport;

  @override
  void initState() {
    super.initState();
    _wetInk.addListener(_wetInkChanged);
    _scroll = ScrollMotion(view, this);
    WidgetsBinding.instance.addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_inputActivity);
    HardwareKeyboard.instance.addHandler(_keyActivity);
    _syncWritingAreas();
    view.addListener(_rebuild);
    widget.editor.addListener(_editorChanged);
  }
  void _wetInkChanged() {
    if (!mounted) return;
    _ink.nativePreview = _wetInk.visible;
    if (_wetInk.visible) _cursor.value = null;
    _ink.changed();
  }

  void _beginWetInk(PointerDownEvent event) {
    final box = context.findRenderObject()! as RenderBox;
    final origin = box.localToGlobal(Offset.zero);
    final rect = view.screenRect(_ink.surface == InkSurface.page
      ? view.layout.pages[_page!] : view.layout.notes[_page!]);
    // Notes may grow during this gesture; allow the preview into that space.
    final drawingRect = _ink.surface == InkSurface.notes
      ? Rect.fromLTRB(rect.left, rect.top, view.size.width, rect.bottom) : rect;
    final clip = drawingRect.intersect(Offset.zero & view.size).shift(origin);
    unawaited(_wetInk.begin(position: event.position, clip: clip,
      referenceRect: (rect.topLeft & view.pageSize(_page!)).shift(origin),
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      width: _ink.width * view.scale, color: _ink.color, style: _ink.penStyle!));
  }
  // Observe input across the editor, including toolbar menus and scrollbars.
  // These hooks only restart the idle timer; they never consume input or repaint.
  void _inputActivity(PointerEvent event) {
    if (!event.synthesized && event is! PointerAddedEvent && event is! PointerRemovedEvent) {
      widget.editor.recordInputActivity();
    }
  }
  bool _keyActivity(KeyEvent event) {
    widget.editor.recordInputActivity();
    return false;
  }

  void _editorChanged() {
    _wetInk.removeMissingStrokes((stroke) => widget.editor.strokes(stroke.pageIndex)
      .any((saved) => saved.id == stroke.id));
    _syncWritingAreas();
    if (mounted) setState(() {});
  }
  void _syncWritingAreas() => view.setWritingAreas({
    for (final entry in widget.editor.document.writingAreas.entries)
      if (entry.value.visible) entry.key: entry.key == _page
        ? (_resizedWritingWidth ?? entry.value.width) : entry.value.width,
  });
  void _rebuild() {
    if (!view.inputActive) {
      _wetInk.invalidate();
      _viewMoving = true;
      _viewSettleTimer?.cancel();
      _viewSettleTimer = Timer(const Duration(milliseconds: 120), () {
        if (mounted) setState(() => _viewMoving = false);
      });
    }
    if (mounted) setState(() { _edgePage = null; _edgePopup = null; });
  }

  void _hideEdgePopup() {
    if (_edgePage != null) setState(() { _edgePage = null; _edgePopup = null; });
  }

  void _hover(PointerHoverEvent e) {
    _updateCursor(e);
    if (_pointer != null || _touches.isNotEmpty ||
        (e.kind != PointerDeviceKind.mouse && !_isPen(e))) return;
    final position = e.localPosition;
    // Keep the action still and reachable as the pointer moves onto it.
    if (_edgePopup?.inflate(8).contains(position) ?? false) return;
    final page = view.layout.pageAtY(view.toDocument(position).dy);
    final notes = view.layout.notes[page];
    final rect = view.screenRect(notes.width > 0 ? notes : view.layout.pages[page]);
    if (rect.right < 0 || rect.right > view.size.width ||
        position.dy < rect.top || position.dy > rect.bottom ||
        (position.dx - rect.right).abs() > 24 ||
        view.size.width < 64 || view.size.height < 60) {
      _hideEdgePopup();
      return;
    }
    if (_edgePage == page) return;
    final width = math.min(208.0, view.size.width - 16);
    setState(() {
      _edgePage = page;
      _edgePopup = Rect.fromLTWH(
        (rect.right - width - 8).clamp(8.0, view.size.width - width - 8),
        (position.dy - 22).clamp(8.0, view.size.height - 52), width, 44);
    });
  }

  void _addSpaceAtEdge() {
    final page = _edgePage;
    if (page == null) return;
    _hideEdgePopup();
    finishInput();
    final area = widget.editor.document.writingAreas[page];
    if (area == null || !area.visible) {
      widget.editor.toggleWritingArea(page);
    } else {
      widget.editor.expandWritingArea(page);
    }
    view.revealWritingArea(page);
  }

  bool _isPen(PointerEvent e) => e.kind == PointerDeviceKind.stylus ||
      e.kind == PointerDeviceKind.invertedStylus;
  void _updateCursor(PointerEvent e) {
    _cursor.value = !_wetInk.visible && (e.kind == PointerDeviceKind.mouse || e.kind == PointerDeviceKind.stylus)
      ? e.localPosition : null;
  }
  bool get _palmSuppressed => _pointer != null ||
      DateTime.now().difference(_lastPen).inMilliseconds < 180;

  void _down(PointerDownEvent e) {
    _updateCursor(e);
    // The popup's button handles this contact; it must never create ink below it.
    if (_edgePopup?.contains(e.localPosition) ?? false) return;
    _hideEdgePopup();
    _scroll.stop();
    if (_isPen(e)) { _lastPen = DateTime.now(); _touches.clear(); }
    if (_pointer != null) return;
    final drawingDevice = _isPen(e) || (e.kind == PointerDeviceKind.mouse &&
      (e.buttons & kPrimaryMouseButton) != 0);
    if (drawingDevice && widget.editor.tool != EditorTool.hand) {
      final position = view.toDocument(e.localPosition);
      final page = view.layout.pageAtY(position.dy);
      final onPage = view.layout.pages[page].contains(position);
      if (!onPage && !view.layout.notes[page].contains(position)) return;
      _pointer = e.pointer;
      _page = page;
      _erasing = widget.editor.tool == EditorTool.eraser ||
          e.kind == PointerDeviceKind.invertedStylus;
      view.inputActive = true;
      widget.renders.inkActive = true;
      _ink.page = page;
      _ink.surface = onPage ? InkSurface.page : InkSurface.notes;
      _ink.width = widget.editor.activeWidth;
      _ink.penStyle = widget.editor.penStyle.forNewStroke;
      _ink.color = widget.editor.activeColor;
      _ink.kind = widget.editor.highlighting ? InkKind.highlighter : InkKind.pen;
      _detectShape = widget.editor.detectShapes && _ink.kind == InkKind.pen;
      _filter.reset();
      _predictor.reset();
      _trace.reset();
      _filter.stabilization = _ink.penStyle!.stabilization;
      _predictor.mode = _ink.penStyle!.prediction;
      _noteRightEdges.clear();
      _activeNotesRight = 0;
      if (_ink.surface == InkSurface.notes) {
        for (final stroke in widget.editor.strokes(page)) {
          if (stroke.surface == InkSurface.notes) {
            final maxX = _noteMaxX[stroke] ??= stroke.points.fold<double>(
              0, (right, point) => math.max(right, point.x));
            _noteRightEdges[stroke.id] = maxX * view.layout.pages[page].width + stroke.width * .85;
          }
        }
      }
      _committedNotesRight = _noteRightEdges.values.fold<double>(0, math.max);
      _penInking = _isPen(e) && !_erasing;
      if (_penInking) unawaited(_haptics.start());
      _sample(e);
      if (_penInking && _pointer != null) _beginWetInk(e);
    } else if (e.kind != PointerDeviceKind.touch || !_palmSuppressed) {
      _touches[e.pointer] = e.localPosition;
      if (_touches.length == 1) _scroll.begin(e.timeStamp);
    }
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer == _pointer || _pointer == null) _updateCursor(e);
    if (_isPen(e)) _lastPen = DateTime.now();
    if (e.pointer == _pointer) { _sample(e); return; }
    if (_pointer != null || !_touches.containsKey(e.pointer)) return;
    if (_touches.length == 1) {
      final previous = _touches[e.pointer]!;
      _touches[e.pointer] = e.localPosition;
      _scroll.drag(e.localPosition - previous, e.timeStamp);
    } else {
      _scroll.stop();
      final before = _touches.values.take(2).toList();
      final oldCenter = (before[0] + before[1]) / 2;
      final oldDistance = (before[0] - before[1]).distance;
      _touches[e.pointer] = e.localPosition;
      final after = _touches.values.take(2).toList();
      final center = (after[0] + after[1]) / 2;
      final distance = (after[0] - after[1]).distance;
      if (oldDistance > 4) view.setZoom(view.zoom * distance / oldDistance, focal: oldCenter);
      view.pan(center - oldCenter);
    }
  }

  double _rightEdge(List<InkPoint> points, double width, double pageWidth) =>
    points.fold<double>(0, (right, point) => math.max(right, point.x * pageWidth)) + width * .85;

  double get _existingNotesRight => !_erasing ? _committedNotesRight : _noteRightEdges.entries
    .where((entry) => !_erased.contains(entry.key))
    .fold<double>(0, (right, entry) => math.max(right, entry.value));

  void _fitWritingSpace(double activeRight, {bool immediate = false}) {
    var width = math.max(WritingArea.minimumWidth,
      (math.max(_existingNotesRight, activeRight) + widget.writingSpacePadding / view.scale) /
        view.layout.pages[_page!].width);
    final previous = _resizedWritingWidth;
    if (!immediate && previous != null) {
      if (width <= previous) return;
      // Reserve space in screen-sized steps, rather than relaying out every
      // page and repainting all saved notes for each advancing pen sample.
      // The initial fit and pen-up fit remain exact; coordinates stay fixed.
      final step = 128 / view.scale / view.layout.pages[_page!].width;
      width = previous + ((width - previous) / step).ceil() * step;
    }
    if (_resizedWritingWidth == width) return;
    _resizedWritingWidth = width;
    if (immediate) { _syncWritingAreas(); return; }
    // Pointer samples can arrive faster than frames. Resize the layout at most once per frame.
    _resizeFrame ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
      _resizeFrame = null;
      if (mounted && _pointer != null && _resizedWritingWidth != null) _syncWritingAreas();
    });
  }

  void _sample(PointerEvent e) {
    final page = _page!;
    var rect = _ink.surface == InkSurface.page ? view.layout.pages[page] : view.layout.notes[page];
    final reference = view.layout.pages[page].size;
    final local = view.toDocument(e.localPosition) - rect.topLeft;
    if (_ink.surface == InkSurface.notes && !_erasing &&
        local.dx >= 0 && local.dy >= 0 && local.dy < rect.height) {
      _activeNotesRight = math.max(_activeNotesRight, local.dx + _ink.width * .85);
      _fitWritingSpace(_activeNotesRight);
      // Accept samples past the old edge before the next frame applies the resize.
      rect = Rect.fromLTWH(rect.left, rect.top,
        _resizedWritingWidth! * reference.width, rect.height);
    }
    // End at the top, bottom or left boundary; never bridge unrelated pages.
    if (!(Offset.zero & rect.size).contains(local)) { finishInput(); return; }
    if (_erasing) {
      final from = _previousErase ?? local;
      for (final stroke in widget.editor.strokes(page)) {
        if (stroke.surface == _ink.surface &&
            strokeIntersects(stroke, reference, from, local, 12 / view.scale)) {
          _erased.add(stroke.id);
        }
      }
      _previousErase = local;
      setState(() => _erasePosition = e.localPosition);
      return;
    }
    final range = e.pressureMax - e.pressureMin;
    final pressure = _isPen(e) && range > 0
        ? ((e.pressure - e.pressureMin) / range).clamp(.05, 1.0).toDouble() : .75;
    _trace.add(local * view.scale, pressure, e.timeStamp.inMicroseconds);
    // Filter in screen units so stabilization feels the same at every zoom.
    // Store the filtered samples so live ink, saved ink and erasing agree.
    _ink.points.add(_filter.add(local * view.scale, pressure,
      e.timeStamp.inMicroseconds, reference * view.scale));
    _predictionExpiry?.cancel();
    _ink.prediction = _isPen(e) ? _predictor.add(local * view.scale,
      e.timeStamp.inMicroseconds, reference * view.scale, _ink.points.last.pressure) : const [];
    if (_ink.prediction.isNotEmpty) {
      // Drivers may stop sending events while the nib rests on the screen.
      // Remove speculative ink even when no stationary sample arrives.
      _predictionExpiry = Timer(InkPredictor.expiry, () {
        _ink.prediction = const [];
        _predictor.reset();
        _ink.changed();
      });
    }
    _ink.changed();
  }

  /// Also used before focus loss, document switching, export, and normal exit.
  void finishInput({bool recognizeShape = false}) {
    _trace.finish();
    InkStroke? committed;
    _predictionExpiry?.cancel();
    _predictor.reset();
    _scroll.stop();
    if (_penInking) unawaited(_haptics.stop());
    _penInking = false;
    if (_pointer == null) { _touches.clear(); unawaited(_wetInk.finish()); return; }
    if (_erasing) {
      if (_ink.surface == InkSurface.notes && _erased.isNotEmpty) {
        _fitWritingSpace(0, immediate: true);
      }
      widget.editor.erase(_erased, _page!, writingAreaWidth: _resizedWritingWidth);
    } else if (_ink.points.isNotEmpty) {
      final endpoint = _filter.endpoint;
      final last = _ink.points.last;
      if (endpoint != null && (endpoint.x != last.x || endpoint.y != last.y)) {
        _ink.points.add(endpoint);
      }
      final now = DateTime.now();
      var detected = _detectShape && recognizeShape ? ShapeDetector.detect(_ink.points,
        view.layout.pages[_page!].size) : null;
      // Snapping must never put saved ink beyond its page or writing area.
      final maxX = _ink.surface == InkSurface.page ? 1.0 :
        view.layout.notes[_page!].width / view.layout.pages[_page!].width;
      if (detected != null && detected.points.any((p) =>
          p.x < 0 || p.x > maxX || p.y < 0 || p.y > 1)) detected = null;
      if (_ink.surface == InkSurface.notes) {
        _fitWritingSpace(_rightEdge(detected?.points ?? _ink.points,
          _ink.width, view.layout.pages[_page!].width), immediate: true);
      }
      committed = InkStroke(
        id: '${now.microsecondsSinceEpoch}-${_strokeSequence++}', pageIndex: _page!,
        points: detected?.points ?? _ink.points, width: _ink.width, color: _ink.color, createdAt: now,
        kind: _ink.kind, penStyle: _ink.penStyle, shape: detected?.shape ?? InkShape.freehand,
        surface: _ink.surface);
      widget.editor.addStroke(committed, writingAreaWidth: _resizedWritingWidth);
    }
    final original = committed;
    final editor = widget.editor;
    final reference = _page == null ? Size.zero : view.layout.pages[_page!].size;
    final detect = _detectShape && recognizeShape;
    final maxX = original?.surface == InkSurface.notes
      ? view.layout.notes[original!.pageIndex].width / reference.width : 1.0;
    editor.trackInk(_wetInk.finish(stroke: original, onSamples: original == null ? null : (points) {
      // Native clipping is in screen coordinates; reject a mismatched reply
      // instead of saving samples outside this document surface.
      if (points.any((p) => p.x > maxX)) return;
      var detected = detect ? ShapeDetector.detect(points, reference) : null;
      if (detected != null && detected.points.any((p) =>
          p.x < 0 || p.x > maxX || p.y < 0 || p.y > 1)) detected = null;
      editor.reconcileStroke(original, InkStroke(id: original.id,
        pageIndex: original.pageIndex, points: detected?.points ?? points,
        width: original.width, color: original.color, createdAt: original.createdAt,
        surface: original.surface, kind: original.kind, penStyle: original.penStyle,
        shape: detected?.shape ?? InkShape.freehand));
    }));
    _pointer = null;
    _page = null;
    _resizedWritingWidth = null;
    if (_resizeFrame != null) SchedulerBinding.instance.cancelFrameCallbackWithId(_resizeFrame!);
    _resizeFrame = null;
    _noteRightEdges.clear();
    _previousErase = null;
    _erased.clear();
    _ink.clear();
    _filter.reset();
    view.inputActive = false;
    widget.renders.inkActive = false;
    if (mounted) setState(() => _erasePosition = null);
  }

  void _up(PointerEvent e) {
    if (e.pointer == _pointer) finishInput(recognizeShape: e is PointerUpEvent);
    if (e is PointerCancelEvent) _cursor.value = null;
    final wasDragging = _touches.remove(e.pointer) != null;
    if (wasDragging && _touches.isEmpty && e is PointerUpEvent &&
        e.kind == PointerDeviceKind.touch) {
      _scroll.end(e.timeStamp);
    } else if (wasDragging) {
      _scroll.stop();
      if (_touches.length == 1) _scroll.begin(e.timeStamp);
    }
  }

  void _signal(PointerSignalEvent e) {
    if (e is PointerScrollInertiaCancelEvent) { _scroll.stop(); return; }
    if (e is! PointerScrollEvent || _pointer != null) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (event) {
      final scroll = event as PointerScrollEvent;
      if (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed) {
        view.setZoom(view.zoom * math.exp(-scroll.scrollDelta.dy * .002), focal: scroll.localPosition);
      } else { _scroll.wheel(-scroll.scrollDelta, scroll.timeStamp); }
    });
  }

  void _trackpadStart(PointerPanZoomStartEvent e) {
    _trackpadScale = 1;
    _scroll.begin(e.timeStamp);
  }

  void _trackpadUpdate(PointerPanZoomUpdateEvent e) {
    if (_pointer != null) return;
    if (e.scale != _trackpadScale) {
      _scroll.stop();
      view.setZoom(view.zoom * e.scale / _trackpadScale, focal: e.localPosition);
      view.pan(e.panDelta);
    } else {
      _scroll.drag(e.panDelta, e.timeStamp);
    }
    _trackpadScale = e.scale;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) { finishInput(); _cursor.value = null; }
  }

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (event.state == ViewFocusState.unfocused) { finishInput(); _cursor.value = null; }
  }

  @override
  void dispose() {
    _viewSettleTimer?.cancel();
    _wetInk.removeListener(_wetInkChanged);
    _wetInk.dispose();
    _predictionExpiry?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_inputActivity);
    HardwareKeyboard.instance.removeHandler(_keyActivity);
    if (_resizeFrame != null) SchedulerBinding.instance.cancelFrameCallbackWithId(_resizeFrame!);
    _scroll.dispose();
    if (_penInking) unawaited(_haptics.stop());
    view.inputActive = false;
    widget.renders.inkActive = false;
    view.removeListener(_rebuild);
    widget.editor.removeListener(_editorChanged);
    _cursor.dispose();
    _ink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
    if (view.size != constraints.biggest) {
      _edgePage = null; _edgePopup = null;
      _wetInk.invalidate();
    }
    view.configure(constraints.biggest);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // Ancestor transforms (including route transitions) need completed layout.
    // Until their origin is known, use vectors rather than resampling ink.
    if (!_originCheckScheduled) {
      _originCheckScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _originCheckScheduled = false;
        if (!mounted) return;
        final origin = (context.findRenderObject()! as RenderBox).localToGlobal(Offset.zero);
        if (origin != _viewportOrigin) setState(() => _viewportOrigin = origin);
      });
    }
    Rect visibleInk(Rect rect) => rect.intersect(Offset.zero & view.size)
      .shift(-rect.topLeft);
    Rect visiblePaper(Rect rect) {
      final visible = visibleInk(rect);
      // Keep a small overscan so subpixel pans retain the grid display list.
      return Rect.fromLTRB((visible.left / 256).floor() * 256,
        (visible.top / 256).floor() * 256, (visible.right / 256).ceil() * 256,
        (visible.bottom / 256).ceil() * 256);
    }
    Offset? physicalOrigin(Rect rect) => _viewportOrigin == null ? null :
      (_viewportOrigin! + rect.topLeft) * dpr;
    final visible = view.visibleDocument;
    final pages = view.layout.visible(visible).toList();
    return Stack(fit: StackFit.expand, children: [
      Semantics(label: 'PDF canvas. Pen or mouse draws; touch scrolls and pinches to zoom.',
      child: MouseRegion(cursor: widget.editor.tool == EditorTool.hand
        ? SystemMouseCursors.grab : widget.editor.tool == EditorTool.eraser
          ? SystemMouseCursors.precise : SystemMouseCursors.none,
        onExit: (_) { _cursor.value = null; _hideEdgePopup(); },
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _down, onPointerMove: _move,
          onPointerHover: _hover,
          onPointerUp: _up, onPointerCancel: _up, onPointerSignal: _signal,
          onPointerPanZoomStart: _trackpadStart,
          onPointerPanZoomUpdate: _trackpadUpdate,
          onPointerPanZoomEnd: (e) => _scroll.end(e.timeStamp),
          // Menu/toolbar animations must not repaint the document underneath.
          child: RepaintBoundary(key: const ValueKey('document-surface'),
            child: ClipRect(child: ColoredBox(color: const Color(0xffe9e9e5),
            child: Stack(children: [
              for (final page in pages)
                Positioned(key: ValueKey('page-$page'),
                  left: view.pageRect(page).left, top: view.pageRect(page).top,
                  width: view.pageSize(page).width, height: view.pageSize(page).height,
                  child: RepaintBoundary(child: DecoratedBox(
                    decoration: BoxDecoration(color: Colors.white,
                      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .08), blurRadius: 12, offset: const Offset(0, 3))]),
                    child: ClipRect(child: Stack(fit: StackFit.expand, children: [
                      RepaintBoundary(child: PageImage(key: ValueKey('pdf-$page'),
                        renders: widget.renders, page: page, scale: view.scale * dpr,
                        deferRendering: _viewMoving,
                        priority: page == view.currentPage ? 0 : view.layout.pages[page].overlaps(visible) ? 1 : 3)),
                      if (!_viewMoving) RepaintBoundary(key: ValueKey('pdf-tiles-$page'), child: PageTiles(
                        renders: widget.renders, page: page, scale: view.scale * dpr,
                        displaySize: view.pageSize(page), visibleRect: visibleInk(view.pageRect(page)))),
                      RepaintBoundary(key: ValueKey('saved-ink-$page'), child: CommittedInk(
                        editor: widget.editor, page: page, pageWidth: view.layout.pages[page].width,
                        viewMoving: _viewMoving,
                        documentSize: view.layout.pages[page].size,
                        visibleRect: visibleInk(view.pageRect(page)),
                        physicalOrigin: physicalOrigin(view.pageRect(page)),
                        hidden: _erasing && _page == page && _ink.surface == InkSurface.page
                          ? Set.of(_erased) : const {})),
                      RepaintBoundary(child: CustomPaint(painter: ActiveInkPainter(
                        _ink, page, view.layout.pages[page].width))),
                    ])),
                  )),
                ),
              for (final page in pages)
                // PDF neighbours are prefetched, but blank margins have no
                // asynchronous work to warm up. Only mount visible margins.
                if (view.layout.notes[page].width > 0 &&
                    view.layout.notes[page].overlaps(visible))
                  Positioned(key: ValueKey('notes-$page'),
                    left: view.screenRect(view.layout.notes[page]).left,
                    top: view.pageRect(page).top,
                    width: view.notesSize(page).width, height: view.notesSize(page).height,
                    // Retain the paper, border and clips too, not just the ink.
                    // Otherwise every scroll frame records that whole surface.
                    child: RepaintBoundary(child: Semantics(label: 'Writing space for page ${page + 1}',
                      child: ClipRect(child: DecoratedBox(
                        decoration: const BoxDecoration(color: Color(0xfffffdf5),
                          border: Border(left: BorderSide(color: Color(0xffd6d1bf)))),
                        child: Stack(fit: StackFit.expand, children: [
                          RepaintBoundary(child: CustomPaint(painter: WritingPaperPainter(
                            pattern: widget.editor.document.writingAreas[page]!.pattern,
                            spacing: widget.editor.document.writingAreas[page]!.spacing,
                            visibleRect: visiblePaper(view.screenRect(view.layout.notes[page])),
                            scale: view.scale))),
                          RepaintBoundary(child: CommittedInk(
                            editor: widget.editor, page: page, pageWidth: view.layout.pages[page].width,
                            viewMoving: _viewMoving,
                            documentSize: view.layout.pages[page].size,
                            visibleRect: visibleInk(view.screenRect(view.layout.notes[page])),
                            physicalOrigin: physicalOrigin(view.screenRect(view.layout.notes[page])),
                            surface: InkSurface.notes, referenceSize: view.pageSize(page),
                            hidden: _erasing && _page == page && _ink.surface == InkSurface.notes
                              ? Set.of(_erased) : const {})),
                          RepaintBoundary(child: CustomPaint(painter: ActiveInkPainter(
                            _ink, page, view.layout.pages[page].width,
                            surface: InkSurface.notes, referenceSize: view.pageSize(page)))),
                        ]),
                      ))))),
              if (_erasePosition != null) Positioned(left: _erasePosition!.dx - 12,
                top: _erasePosition!.dy - 12, width: 24, height: 24,
                child: IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(
                  shape: BoxShape.circle, color: Colors.white.withValues(alpha: .5),
                  border: Border.all(color: const Color(0xff2947c7), width: 1.5))))),
              if (widget.editor.tool == EditorTool.pen || widget.editor.highlighting)
                Positioned.fill(child: IgnorePointer(child: RepaintBoundary(child: ValueListenableBuilder<Offset?>(
                  valueListenable: _cursor, builder: (context, position, _) =>
                    CustomPaint(key: const ValueKey('pen-cursor-dot'),
                      painter: _PenDotPainter(position, Color(widget.editor.activeColor))),
                )))),
              if (_edgePage != null && _edgePopup != null)
                Positioned.fromRect(rect: _edgePopup!,
                  child: Material(elevation: 4, color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(10), clipBehavior: Clip.antiAlias,
                    child: TextButton.icon(
                      key: const ValueKey('edge-writing-space'),
                      onPressed: _addSpaceAtEdge,
                      icon: const Icon(Icons.add, size: 18),
                      label: Text(widget.editor.document.writingAreas[_edgePage] == null
                        ? 'Add writing space'
                        : widget.editor.document.writingAreas[_edgePage]!.visible
                          ? 'Add more space' : 'Show writing space'),
                    ))),
            ]))),
          ),
        ),
      ),
      ),
      Positioned(top: 8, bottom: 8, right: 0, width: 24,
        child: Listener(onPointerSignal: _signal,
          child: DocumentScrollbar(viewport: view, onInteractionStart: () {
          _scroll.stop();
          _hideEdgePopup();
        }))),
    ]);
  });
}

class _PenDotPainter extends CustomPainter {
  const _PenDotPainter(this.position, this.color);
  final Offset? position;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    if (position == null) return;
    canvas.drawCircle(position!, 3.5, Paint()..color = Colors.white);
    canvas.drawCircle(position!, 2.5, Paint()..color = color);
  }
  @override
  bool shouldRepaint(_PenDotPainter old) => old.position != position || old.color != color;
}
