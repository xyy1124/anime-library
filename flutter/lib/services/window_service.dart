import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Color, Rect, Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nativeapi_flutter/nativeapi_flutter.dart'
    show DisplayManager, RectangleToRect;
import 'package:tray_manager/tray_manager.dart' as tray;
import 'package:window_manager/window_manager.dart';

import '../core/ui_prefs.dart';

final windowServiceProvider = Provider<WindowService>(
  (ref) => throw UnimplementedError('WindowService 由 main 注入'),
);

/// 主窗口与托盘：自定义标题栏（无边框标题）、记忆窗口位置、关闭即退出或最小化到托盘。
class WindowService {
  Window? _window;
  ListenerId? _windowListenerId;
  void Function(WindowBounds bounds, bool maximized)? _onSaveGeometry;
  bool Function()? _closeToTray;
  void Function()? _onBeforeExit;

  WindowBounds? _normalBounds;
  Timer? _saveTimer;
  bool _exiting = false;

  final ValueNotifier<bool> isMaximized = ValueNotifier(false);

  tray.TrayIcon? _trayIcon;
  tray.Menu? _trayMenu;
  ListenerId? _trayIconListenerId;
  final List<(tray.MenuItem, tray.ListenerId)> _trayItemListeners = [];

  static const String _trayIconAsset = 'assets/brand/app_icon.ico';
  static const double _minWidth = 1080;
  static const double _minHeight = 700;
  static const double _defaultWidth = 1440;
  static const double _defaultHeight = 900;
  static const double _screenMargin = 24;

  Future<void> init({
    required UiPrefs prefs,
    required void Function(WindowBounds bounds, bool maximized) onSaveGeometry,
    required bool Function() closeToTray,
  }) async {
    _onSaveGeometry = onSaveGeometry;
    _closeToTray = closeToTray;
    _normalBounds = prefs.windowBounds;

    final window = await _waitForWindow();
    if (window == null) {
      debugPrint('[window] 未能取得主窗口句柄，跳过窗口配置');
      return;
    }
    _window = window;

    window.title = '番剧库';
    window.titleBarStyle = TitleBarStyle.hidden;
    window.backgroundColor = const Color(0xFF08070B).toNative();

    final workAreas = _allWorkAreas();
    final minSize = _minimumFor(workAreas);
    window.minimumSize = minSize.toNative();

    final saved = prefs.windowBounds;
    final restored = saved == null ? null : _fitToWorkArea(saved, workAreas);
    if (restored != null) {
      window.bounds = restored.toNative();
    } else {
      final target = _defaultRect(workAreas);
      if (workAreas.isEmpty) {
        window.setSize(target.size.toNative(), false);
        window.center();
      } else {
        window.bounds = target.toNative();
      }
    }
    if (prefs.windowMaximized) window.maximize();

    isMaximized.value = window.isMaximized;
    _windowListenerId = window.addListener(_onWindowEvent);

    if (prefs.closeToTray) await _enableTray();
  }

  Future<Window?> _waitForWindow() async {
    for (var i = 0; i < 80; i++) {
      final window = _resolveWindow();
      if (window != null) return window;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    return null;
  }

  Window? _resolveWindow() {
    try {
      final manager = WindowManager.instance;
      final current = manager.getCurrent();
      if (current != null) return current;
      final all = manager.getAll();
      return all.isEmpty ? null : all.first;
    } catch (_) {
      return null;
    }
  }

  bool _looksValid(WindowBounds b) {
    if (b.width < 800 || b.height < 500) return false;
    if (b.width > 12000 || b.height > 12000) return false;
    if (b.x.abs() > 10000 || b.y.abs() > 10000) return false;
    return true;
  }

  List<Rect> _allWorkAreas() {
    try {
      return DisplayManager.instance
          .getAll()
          .map((d) => d.workArea.toRect())
          .where((r) => r.width > 0 && r.height > 0)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Rect? _primaryWorkArea() {
    try {
      final primary = DisplayManager.instance.getPrimary();
      final rect = primary?.workArea.toRect();
      if (rect != null && rect.width > 0 && rect.height > 0) return rect;
    } catch (_) {
      // 取不到主屏信息时退回第一块屏。
    }
    return null;
  }

  Size _minimumFor(List<Rect> areas) {
    if (areas.isEmpty) return const Size(_minWidth, _minHeight);
    final wa = _primaryWorkArea() ?? areas.first;
    return Size(math.min(_minWidth, wa.width), math.min(_minHeight, wa.height));
  }

  /// 默认窗口尺寸不超过屏幕工作区，避免高分屏缩放后窗口被任务栏或屏幕边缘裁掉。
  Rect _defaultRect(List<Rect> areas) {
    const fallback = Rect.fromLTWH(0, 0, _defaultWidth, _defaultHeight);
    if (areas.isEmpty) return fallback;
    final wa = _primaryWorkArea() ?? areas.first;
    final minW = math.min(_minWidth, wa.width);
    final minH = math.min(_minHeight, wa.height);
    final w = math.max(
      minW,
      math.min(_defaultWidth, wa.width - _screenMargin * 2),
    );
    final h = math.max(
      minH,
      math.min(_defaultHeight, wa.height - _screenMargin * 2),
    );
    return Rect.fromLTWH(
      wa.left + (wa.width - w) / 2,
      wa.top + (wa.height - h) / 2,
      w,
      h,
    );
  }

  /// 把记住的窗口矩形收进某块屏幕的工作区；完全不在任何屏幕内时返回 null。
  Rect? _fitToWorkArea(WindowBounds b, List<Rect> areas) {
    if (areas.isEmpty) {
      return _looksValid(b) ? Rect.fromLTWH(b.x, b.y, b.width, b.height) : null;
    }
    Rect? best;
    var bestOverlap = 0.0;
    for (final a in areas) {
      final visibleW = math.min(b.x + b.width, a.right) - math.max(b.x, a.left);
      final visibleH =
          math.min(b.y + b.height, a.bottom) - math.max(b.y, a.top);
      final visible = visibleW > 0 && visibleH > 0 ? visibleW * visibleH : 0.0;
      // 至少露出一块能按住标题栏的区域，才认为这个位置仍然可用。
      if (visibleW >= 200 && visibleH >= 80 && visible > bestOverlap) {
        bestOverlap = visible;
        best = a;
      }
    }
    if (best == null) return null;
    final w = math.min(
      math.max(b.width, math.min(_minWidth, best.width)),
      best.width,
    );
    final h = math.min(
      math.max(b.height, math.min(_minHeight, best.height)),
      best.height,
    );
    final x = _clamp(b.x, best.left, math.max(best.left, best.right - w));
    final y = _clamp(b.y, best.top, math.max(best.top, best.bottom - h));
    return Rect.fromLTWH(x, y, w, h);
  }

  double _clamp(double value, double low, double high) =>
      value < low ? low : (value > high ? high : value);

  // ---------------------------------------------------------------------------
  // 窗口操作（标题栏按钮）
  // ---------------------------------------------------------------------------

  void minimize() => _window?.minimize();

  /// 退出前收尾（例如内嵌播放器同步写入进度）。
  void setBeforeExit(void Function()? callback) {
    _onBeforeExit = callback;
  }

  void _runBeforeExit() {
    try {
      _onBeforeExit?.call();
    } catch (_) {}
  }

  bool get isFullScreen => _window?.isFullScreen ?? false;

  void setFullScreen(bool fullScreen) {
    final window = _window;
    if (window == null) return;
    try {
      window.isFullScreen = fullScreen;
    } catch (_) {}
  }

  void toggleMaximize() {
    final window = _window;
    if (window == null) return;
    if (window.isMaximized) {
      window.unmaximize();
    } else {
      window.maximize();
    }
  }

  /// 与系统关闭按钮一致：按设置决定最小化到托盘还是退出。
  void requestClose() {
    final window = _window;
    if (window == null) {
      exit(0);
    }
    window.close();
  }

  Future<void> showWindow() async {
    final window = _window;
    if (window == null) return;
    if (window.isMinimized) window.restore();
    window.show();
    window.focus();
  }

  Future<void> exitApp() async {
    if (_exiting) return;
    _exiting = true;
    _saveTimer?.cancel();
    _saveBoundsNow();
    _runBeforeExit();
    await _disableTray();
    final window = _window;
    if (window == null) {
      exit(0);
    }
    // 兜底：即使窗口关闭事件没能及时结束进程（例如窗口已隐藏），
    // 从托盘菜单选择退出时也要确保应用真正退出。
    final fallback = Timer(const Duration(milliseconds: 1500), () {
      exit(0);
    });
    try {
      if (!window.close()) {
        fallback.cancel();
        exit(0);
      }
    } catch (_) {
      fallback.cancel();
      exit(0);
    }
  }

  // ---------------------------------------------------------------------------
  // 事件
  // ---------------------------------------------------------------------------

  void _onWindowEvent(WindowEvent event) {
    switch (event) {
      case WindowCloseRequestedEvent(:final request):
        if (_exiting) return;
        final toTray = _closeToTray?.call() ?? false;
        if (!toTray) {
          // 放行关闭，只做收尾。
          _exiting = true;
          _saveTimer?.cancel();
          _saveBoundsNow();
          _runBeforeExit();
          unawaited(_disableTray());
          return;
        }
        request.cancel();
        unawaited(_hideToTray());
      case WindowMaximizedEvent():
        isMaximized.value = true;
        _scheduleSaveGeometry();
      case WindowRestoredEvent():
        isMaximized.value = _window?.isMaximized ?? false;
        _scheduleSaveGeometry();
      case WindowMovedEvent():
      case WindowResizedEvent():
        _scheduleSaveGeometry();
      default:
        break;
    }
  }

  Future<void> _hideToTray() async {
    final window = _window;
    if (window == null) return;
    if (!(_closeToTray?.call() ?? false)) {
      unawaited(exitApp());
      return;
    }
    await _enableTray();
    window.hide();
  }

  void _scheduleSaveGeometry() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 450), _saveBoundsNow);
  }

  void _saveBoundsNow() {
    final window = _window;
    if (window == null) return;
    final maximized = window.isMaximized;
    isMaximized.value = maximized;
    if (!window.isMinimized) {
      final r = window.bounds.toRect();
      if (r.width >= 400 && r.height >= 300) {
        _normalBounds = WindowBounds(
          x: r.left,
          y: r.top,
          width: r.width,
          height: r.height,
        );
      }
    }
    final bounds = _normalBounds;
    if (bounds == null) return;
    _onSaveGeometry?.call(bounds, maximized);
  }

  // ---------------------------------------------------------------------------
  // 托盘
  // ---------------------------------------------------------------------------

  Future<void> updateCloseToTray(bool enabled) async {
    if (enabled) {
      await _enableTray();
    } else {
      await _disableTray();
    }
  }

  Future<void> _enableTray() async {
    if (_trayIcon != null) return;
    if (!tray.TrayManager.instance.isSupported()) return;

    final icon = tray.TrayIcon.create();
    if (icon == null) return;
    _trayIcon = icon;

    final image = tray.ImageAsset.fromAsset(_trayIconAsset);
    if (image != null) icon.icon = image;
    icon.setTooltip('番剧库');

    final menu = tray.Menu.create();
    _trayMenu = menu;
    if (menu != null) {
      final showItem = tray.MenuItem.createWithLabelAndType(
        '显示主窗口',
        tray.MenuItemType.normal,
      );
      final exitItem = tray.MenuItem.createWithLabelAndType(
        '退出番剧库',
        tray.MenuItemType.normal,
      );
      if (showItem != null) {
        final id = showItem.addListener((event) {
          if (event is tray.MenuItemClickedEvent) unawaited(showWindow());
        });
        _trayItemListeners.add((showItem, id));
        menu.addItem(showItem);
      }
      menu.addSeparator();
      if (exitItem != null) {
        final id = exitItem.addListener((event) {
          if (event is tray.MenuItemClickedEvent) unawaited(exitApp());
        });
        _trayItemListeners.add((exitItem, id));
        menu.addItem(exitItem);
      }
      icon.setContextMenu(menu);
      // tray_manager 默认不绑定右键触发（ContextMenuTrigger.none），
      // 必须显式设置，否则右键托盘图标不会弹出菜单。
      icon.setContextMenuTrigger(tray.ContextMenuTrigger.rightClicked);
    }

    _trayIconListenerId = icon.addListener((event) {
      switch (event) {
        case tray.TrayIconClickedEvent():
        case tray.TrayIconDoubleClickedEvent():
          unawaited(showWindow());
        default:
          break;
      }
    });
    icon.setVisible(true);
  }

  Future<void> _disableTray() async {
    final icon = _trayIcon;
    if (icon == null) return;
    _trayIcon = null;

    final iconListener = _trayIconListenerId;
    _trayIconListenerId = null;
    if (iconListener != null) icon.removeListener(iconListener);
    for (final (item, id) in _trayItemListeners) {
      item.removeListener(id);
    }
    _trayItemListeners.clear();
    icon.setContextMenuTrigger(tray.ContextMenuTrigger.none);
    icon.setVisible(false);
    icon.setContextMenu(null);
    final menu = _trayMenu;
    _trayMenu = null;
    // 点击菜单回调仍在原生调用栈上时不能立即释放，推迟到下一轮事件循环。
    Timer.run(() {
      icon.dispose();
      menu?.dispose();
    });
  }

  void dispose() {
    _saveTimer?.cancel();
    final window = _window;
    final listener = _windowListenerId;
    if (window != null && listener != null) window.removeListener(listener);
    unawaited(_disableTray());
  }
}
