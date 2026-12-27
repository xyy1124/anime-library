import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// 恢复 MPV 播放窗口的结果（替代旧版 `runtime/player-window.exe --show`）。
class MpvWindowResult {
  const MpvWindowResult({
    required this.ok,
    required this.shown,
    this.error,
    this.windowCount = 0,
  });

  final bool ok;

  /// 是否至少有一个可见且未最小化的 mpv 视频窗口。
  final bool shown;
  final String? error;
  final int windowCount;
}

final class _Rect extends Struct {
  @Int32()
  external int left;

  @Int32()
  external int top;

  @Int32()
  external int right;

  @Int32()
  external int bottom;
}

typedef _EnumWindowsNative =
    Int32 Function(
      Pointer<NativeFunction<Int32 Function(IntPtr, IntPtr)>>,
      IntPtr,
    );
typedef _EnumWindowsDart =
    int Function(
      Pointer<NativeFunction<Int32 Function(IntPtr, IntPtr)>>,
      int,
    );
typedef _GetWindowThreadProcessIdNative =
    Uint32 Function(IntPtr, Pointer<Uint32>);
typedef _GetWindowThreadProcessIdDart =
    int Function(int, Pointer<Uint32>);
typedef _GetClassNameWNative =
    Int32 Function(IntPtr, Pointer<Utf16>, Int32);
typedef _GetClassNameWDart = int Function(int, Pointer<Utf16>, int);
typedef _GetWindowRectNative = Int32 Function(IntPtr, Pointer<_Rect>);
typedef _GetWindowRectDart = int Function(int, Pointer<_Rect>);
typedef _WindowBoolNative = Int32 Function(IntPtr);
typedef _WindowBoolDart = int Function(int);
typedef _ShowWindowNative = Int32 Function(IntPtr, Int32);
typedef _ShowWindowDart = int Function(int, int);
typedef _SetWindowPosNative =
    Int32 Function(IntPtr, IntPtr, Int32, Int32, Int32, Int32, Uint32);
typedef _SetWindowPosDart =
    int Function(int, int, int, int, int, int, int);
typedef _MonitorFromRectNative = IntPtr Function(Pointer<_Rect>, Uint32);
typedef _MonitorFromRectDart = int Function(Pointer<_Rect>, int);
typedef _SystemParametersInfoWNative =
    Int32 Function(Uint32, Uint32, Pointer<Void>, Uint32);
typedef _SystemParametersInfoWDart =
    int Function(int, int, Pointer<Void>, int);
typedef _OpenProcessNative = IntPtr Function(Uint32, Int32, Uint32);
typedef _OpenProcessDart = int Function(int, int, int);
typedef _QueryFullProcessImageNameWNative =
    Int32 Function(IntPtr, Uint32, Pointer<Utf16>, Pointer<Uint32>);
typedef _QueryFullProcessImageNameWDart =
    int Function(int, int, Pointer<Utf16>, Pointer<Uint32>);
typedef _CloseHandleNative = Int32 Function(IntPtr);
typedef _CloseHandleDart = int Function(int);
typedef _SleepNative = Void Function(Uint32);
typedef _SleepDart = void Function(int);

class _User32 {
  static final DynamicLibrary _lib = DynamicLibrary.open('user32.dll');
  static final _EnumWindowsDart enumWindows = _lib
      .lookupFunction<_EnumWindowsNative, _EnumWindowsDart>('EnumWindows');
  static final _GetWindowThreadProcessIdDart getWindowThreadProcessId = _lib
      .lookupFunction<
        _GetWindowThreadProcessIdNative,
        _GetWindowThreadProcessIdDart
      >('GetWindowThreadProcessId');
  static final _GetClassNameWDart getClassNameW = _lib
      .lookupFunction<_GetClassNameWNative, _GetClassNameWDart>(
        'GetClassNameW',
      );
  static final _GetWindowRectDart getWindowRect = _lib
      .lookupFunction<_GetWindowRectNative, _GetWindowRectDart>(
        'GetWindowRect',
      );
  static final _WindowBoolDart isWindowVisible = _lib
      .lookupFunction<_WindowBoolNative, _WindowBoolDart>(
        'IsWindowVisible',
      );
  static final _WindowBoolDart isIconic = _lib
      .lookupFunction<_WindowBoolNative, _WindowBoolDart>('IsIconic');
  static final _ShowWindowDart showWindow = _lib
      .lookupFunction<_ShowWindowNative, _ShowWindowDart>('ShowWindow');
  static final _SetWindowPosDart setWindowPos = _lib
      .lookupFunction<_SetWindowPosNative, _SetWindowPosDart>(
        'SetWindowPos',
      );
  static final _WindowBoolDart setForegroundWindow = _lib
      .lookupFunction<_WindowBoolNative, _WindowBoolDart>(
        'SetForegroundWindow',
      );
  static final _MonitorFromRectDart monitorFromRect = _lib
      .lookupFunction<_MonitorFromRectNative, _MonitorFromRectDart>(
        'MonitorFromRect',
      );
  static final _SystemParametersInfoWDart systemParametersInfoW = _lib
      .lookupFunction<
        _SystemParametersInfoWNative,
        _SystemParametersInfoWDart
      >('SystemParametersInfoW');
}

class _Kernel32 {
  static final DynamicLibrary _lib = DynamicLibrary.open('kernel32.dll');
  static final _OpenProcessDart openProcess = _lib
      .lookupFunction<_OpenProcessNative, _OpenProcessDart>('OpenProcess');
  static final _QueryFullProcessImageNameWDart queryFullProcessImageNameW =
      _lib.lookupFunction<
        _QueryFullProcessImageNameWNative,
        _QueryFullProcessImageNameWDart
      >('QueryFullProcessImageNameW');
  static final _CloseHandleDart closeHandle = _lib
      .lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');
  static final _SleepDart sleep = _lib
      .lookupFunction<_SleepNative, _SleepDart>('Sleep');
}

/// 只接受真正的 mpv 进程，避免误操作其它窗口。
String? _verifyMpvProcess(int pid) {
  final handle = _Kernel32.openProcess(0x1000, 0, pid);
  if (handle == 0) return '无效的播放器进程';
  final buf = calloc<Uint16>(1024);
  final size = calloc<Uint32>();
  try {
    size.value = 1024;
    final ok = _Kernel32.queryFullProcessImageNameW(
      handle,
      0,
      buf.cast<Utf16>(),
      size,
    );
    if (ok == 0) return null;
    final exe = p.windows.basenameWithoutExtension(
      buf.cast<Utf16>().toDartString(),
    );
    if (exe.toLowerCase() != 'mpv') return '目标不是 MPV 播放器';
    return null;
  } finally {
    calloc.free(buf);
    calloc.free(size);
    _Kernel32.closeHandle(handle);
  }
}

/// 找出属于 [pid] 的视频窗口：类名必须是 mpv，且有正常尺寸或处于最小化
/// （mpv-smtc 的隐藏媒体控制窗口类名不同、也不是这个尺寸，会被跳过）。
List<int> findMpvWindowsSync(int pid) {
  if (!Platform.isWindows) return const [];
  final out = <int>[];
  final pidPtr = calloc<Uint32>();
  final rectPtr = calloc<_Rect>();
  final clsBuf = calloc<Uint16>(256);
  try {
    final callback = NativeCallable<Int32 Function(IntPtr, IntPtr)>.isolateLocal(
      (int hwnd, int lparam) {
        pidPtr.value = 0;
        _User32.getWindowThreadProcessId(hwnd, pidPtr);
        if (pidPtr.value != pid) return 1;
        _User32.getClassNameW(hwnd, clsBuf.cast<Utf16>(), 256);
        if (clsBuf.cast<Utf16>().toDartString().toLowerCase() != 'mpv') {
          return 1;
        }
        _User32.getWindowRect(hwnd, rectPtr);
        final r = rectPtr.ref;
        final hasSize = (r.right - r.left) >= 100 && (r.bottom - r.top) >= 80;
        if (hasSize || _User32.isIconic(hwnd) != 0) out.add(hwnd);
        return 1;
      },
      exceptionalReturn: 0,
    );
    try {
      _User32.enumWindows(callback.nativeFunction, 0);
    } finally {
      callback.close();
    }
  } finally {
    calloc.free(pidPtr);
    calloc.free(rectPtr);
    calloc.free(clsBuf);
  }
  return out;
}

/// 恢复 MPV 窗口（同步；阻塞重试最多约 1.5 秒）。对应旧版 `PlayerWindow --show`。
MpvWindowResult revealMpvWindowSync(
  int pid, {
  int retries = 15,
  int retryDelayMs = 100,
}) {
  if (!Platform.isWindows) {
    return const MpvWindowResult(ok: true, shown: true);
  }
  final verifyError = _verifyMpvProcess(pid);
  if (verifyError != null) {
    return MpvWindowResult(ok: false, shown: false, error: verifyError);
  }
  var windows = findMpvWindowsSync(pid);
  for (var i = 0; windows.isEmpty && i < retries; i++) {
    _Kernel32.sleep(retryDelayMs);
    windows = findMpvWindowsSync(pid);
  }
  final rect = calloc<_Rect>();
  final areaRect = calloc<_Rect>();
  try {
    for (final hwnd in windows) {
      final minimized = _User32.isIconic(hwnd) != 0;
      // SW_RESTORE 保留最大化/全屏状态；SW_SHOW 只显示不改变窗口状态。
      _User32.showWindow(hwnd, minimized ? 9 : 5);
      _User32.getWindowRect(hwnd, rect);
      final width0 = rect.ref.right - rect.ref.left;
      final height0 = rect.ref.bottom - rect.ref.top;
      if (_User32.monitorFromRect(rect, 0) == 0) {
        if (_User32.systemParametersInfoW(0x0030, 0, areaRect.cast(), 0) !=
            0) {
          final areaW = areaRect.ref.right - areaRect.ref.left;
          final areaH = areaRect.ref.bottom - areaRect.ref.top;
          var width = width0;
          if (width < 320) width = 320;
          if (width > areaW) width = areaW;
          var height = height0;
          if (height < 180) height = 180;
          if (height > areaH) height = areaH;
          final x = areaRect.ref.left + (areaW - width) ~/ 2;
          final y = areaRect.ref.top + (areaH - height) ~/ 2;
          _User32.setWindowPos(hwnd, 0, x, y, width, height, 0x0044);
        }
      }
      _User32.setWindowPos(hwnd, 0, 0, 0, 0, 0, 0x0053);
      _User32.setForegroundWindow(hwnd);
    }
    var shown = false;
    for (final hwnd in windows) {
      if (_User32.isWindowVisible(hwnd) != 0 && _User32.isIconic(hwnd) == 0) {
        shown = true;
      }
    }
    return MpvWindowResult(
      ok: true,
      shown: shown,
      windowCount: windows.length,
    );
  } finally {
    calloc.free(areaRect);
    calloc.free(rect);
  }
}

/// 在辅助 isolate 里恢复窗口（避免重试等待阻塞界面）。
Future<MpvWindowResult> revealMpvWindow(int pid) {
  if (!Platform.isWindows) {
    return Future.value(const MpvWindowResult(ok: true, shown: true));
  }
  return Isolate.run(() => revealMpvWindowSync(pid));
}
