import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// 单实例：Windows 命名互斥体 + 唤起已有窗口。
class SingleInstance {
  SingleInstance._();

  static Pointer<Void>? _mutex;

  /// 互斥体是否已持有（保持句柄存活直至进程退出）。
  static bool get isAcquired => _mutex != null;

  static const int _errorAlreadyExists = 183;
  static const int _swShow = 5;
  static const int _swRestore = 9;

  /// 返回 false 表示已有实例在运行（此时已尝试唤起旧窗口）。
  static bool acquire({
    String name = r'Local\AnimeLibrary.Flutter.SingleInstance',
  }) {
    if (!Platform.isWindows) return true;

    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final createMutex = kernel32
        .lookupFunction<
          IntPtr Function(Pointer<Void>, Int32, Pointer<Utf16>),
          int Function(Pointer<Void>, int, Pointer<Utf16>)
        >('CreateMutexW');
    final getLastError = kernel32
        .lookupFunction<Uint32 Function(), int Function()>('GetLastError');

    final namePtr = name.toNativeUtf16();
    final handle = createMutex(nullptr, 0, namePtr);
    // GetLastError 必须在 CreateMutexW 之后立刻读取：中间任何 Win32 调用都可能覆盖它。
    final lastError = getLastError();
    malloc.free(namePtr);
    if (handle == 0) return true;

    if (lastError == _errorAlreadyExists) {
      final closeHandle = kernel32
          .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
            'CloseHandle',
          );
      closeHandle(handle);
      return false;
    }
    _mutex = Pointer<Void>.fromAddress(handle);
    return true;
  }

  static void focusExisting({String title = '番剧库'}) {
    if (!Platform.isWindows) return;

    final user32 = DynamicLibrary.open('user32.dll');
    final findWindow = user32
        .lookupFunction<
          IntPtr Function(Pointer<Utf16>, Pointer<Utf16>),
          int Function(Pointer<Utf16>, Pointer<Utf16>)
        >('FindWindowW');
    final isIconic = user32
        .lookupFunction<Int32 Function(IntPtr), int Function(int)>('IsIconic');
    final showWindow = user32
        .lookupFunction<Int32 Function(IntPtr, Int32), int Function(int, int)>(
          'ShowWindow',
        );
    final setForegroundWindow = user32
        .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
          'SetForegroundWindow',
        );

    final titlePtr = title.toNativeUtf16();
    final hwnd = findWindow(nullptr, titlePtr);
    calloc.free(titlePtr);
    if (hwnd == 0) return;

    if (isIconic(hwnd) != 0) showWindow(hwnd, _swRestore);
    showWindow(hwnd, _swShow);
    setForegroundWindow(hwnd);
  }
}
