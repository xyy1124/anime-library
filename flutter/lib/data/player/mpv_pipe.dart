import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

/// mpv JSON IPC 调用失败（命令本身返回 error，或连接/超时）。
class MpvPipeException implements Exception {
  MpvPipeException(this.message, {this.code = 0, this.notConnected = false});

  final String message;
  final int code;

  /// true 表示管道不存在 / 未连接（对应旧版 ENOENT / ECONNREFUSED / 'MPV 未连接'）。
  final bool notConnected;

  @override
  String toString() => message;
}

/// 一条 JSON IPC 命令的响应。
class MpvIpcReply {
  const MpvIpcReply({required this.ok, this.data, this.error});

  final bool ok;
  final Object? data;
  final String? error;
}

typedef _CreateFileWNative =
    IntPtr Function(
      Pointer<Utf16>,
      Uint32,
      Uint32,
      Pointer<Void>,
      Uint32,
      Uint32,
      IntPtr,
    );
typedef _CreateFileWDart =
    int Function(
      Pointer<Utf16>,
      int,
      int,
      Pointer<Void>,
      int,
      int,
      int,
    );
typedef _WriteFileNative =
    Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Void>);
typedef _WriteFileDart =
    int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>);
typedef _ReadFileNative =
    Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Void>);
typedef _ReadFileDart =
    int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>);
typedef _PeekNamedPipeNative =
    Int32 Function(
      IntPtr,
      Pointer<Void>,
      Uint32,
      Pointer<Uint32>,
      Pointer<Uint32>,
      Pointer<Uint32>,
    );
typedef _PeekNamedPipeDart =
    int Function(
      int,
      Pointer<Void>,
      int,
      Pointer<Uint32>,
      Pointer<Uint32>,
      Pointer<Uint32>,
    );
typedef _CloseHandleNative = Int32 Function(IntPtr);
typedef _CloseHandleDart = int Function(int);
typedef _SleepNative = Void Function(Uint32);
typedef _SleepDart = void Function(int);
typedef _GetLastErrorNative = Uint32 Function();
typedef _GetLastErrorDart = int Function();

class _K32 {
  static final DynamicLibrary _lib = DynamicLibrary.open('kernel32.dll');
  static final _CreateFileWDart createFileW = _lib
      .lookupFunction<_CreateFileWNative, _CreateFileWDart>('CreateFileW');
  static final _WriteFileDart writeFile = _lib
      .lookupFunction<_WriteFileNative, _WriteFileDart>('WriteFile');
  static final _ReadFileDart readFile = _lib
      .lookupFunction<_ReadFileNative, _ReadFileDart>('ReadFile');
  static final _PeekNamedPipeDart peekNamedPipe = _lib
      .lookupFunction<_PeekNamedPipeNative, _PeekNamedPipeDart>(
        'PeekNamedPipe',
      );
  static final _CloseHandleDart closeHandle = _lib
      .lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');
  static final _SleepDart sleep = _lib
      .lookupFunction<_SleepNative, _SleepDart>('Sleep');
  static final _GetLastErrorDart getLastError = _lib
      .lookupFunction<_GetLastErrorNative, _GetLastErrorDart>(
        'GetLastError',
      );
}

const int _genericRead = 0x80000000;
const int _genericWrite = 0x40000000;
const int _openExisting = 3;
const int _fileAttributeNormal = 0x80;
const int _errorPipeBusy = 231;

int _nowMs() => DateTime.now().millisecondsSinceEpoch;

int _openPipe(Pointer<Utf16> name, int deadline) {
  while (true) {
    final handle = _K32.createFileW(
      name,
      _genericRead | _genericWrite,
      0,
      nullptr,
      _openExisting,
      _fileAttributeNormal,
      0,
    );
    if (handle != -1 && handle != 0) return handle;
    final err = _K32.getLastError();
    if (err == _errorPipeBusy && _nowMs() < deadline) {
      _K32.sleep(5);
      continue;
    }
    throw MpvPipeException('MPV 未连接', code: err, notConnected: true);
  }
}

/// 同步版本：在当前 isolate 里用阻塞/轮询方式完成一组 IPC 命令。
///
/// 调用方应通过 [mpvPipeRun] 在辅助 isolate 中执行，避免 `Sleep` 阻塞界面。
/// 与旧版 `player.js` 的 `command()` 等价：每批命令打开一次管道、按序发送、
/// 只匹配 `request_id == 1` 的响应行，忽略其它事件行。
List<MpvIpcReply> mpvPipeRunSync(
  String pipe,
  List<List<dynamic>> commands, {
  int timeoutMs = 700,
}) {
  if (!Platform.isWindows) {
    throw MpvPipeException('MPV 命名管道仅支持 Windows', notConnected: true);
  }
  final deadline = _nowMs() + timeoutMs;
  final namePtr = pipe.toNativeUtf16();
  final int handle;
  try {
    handle = _openPipe(namePtr, deadline);
  } finally {
    calloc.free(namePtr);
  }
  const bufferSize = 8192;
  final written = calloc<Uint32>();
  final avail = calloc<Uint32>();
  final bytesRead = calloc<Uint32>();
  final readBuf = calloc<Uint8>(bufferSize);
  const decoder = Utf8Decoder(allowMalformed: true);
  try {
    final replies = <MpvIpcReply>[];
    var pending = '';
    for (final command in commands) {
      final payload = utf8.encode(
        '${jsonEncode({'command': command, 'request_id': 1})}\n',
      );
      final writePtr = calloc<Uint8>(payload.length);
      try {
        writePtr.asTypedList(payload.length).setAll(0, payload);
        final ok = _K32.writeFile(
          handle,
          writePtr,
          payload.length,
          written,
          nullptr,
        );
        if (ok == 0) {
          throw MpvPipeException(
            'MPV 连接已断开',
            code: _K32.getLastError(),
            notConnected: true,
          );
        }
      } finally {
        calloc.free(writePtr);
      }
      Map<String, dynamic>? matched;
      while (matched == null) {
        if (_nowMs() > deadline) {
          throw MpvPipeException('MPV 未连接', notConnected: true);
        }
        final peekOk = _K32.peekNamedPipe(
          handle,
          nullptr,
          0,
          nullptr,
          avail,
          nullptr,
        );
        if (peekOk == 0) {
          throw MpvPipeException(
            'MPV 连接已断开',
            code: _K32.getLastError(),
            notConnected: true,
          );
        }
        final n = avail.value;
        if (n == 0) {
          _K32.sleep(5);
          continue;
        }
        final toRead = n > bufferSize ? bufferSize : n;
        final readOk = _K32.readFile(
          handle,
          readBuf,
          toRead,
          bytesRead,
          nullptr,
        );
        if (readOk == 0) {
          throw MpvPipeException(
            'MPV 连接已断开',
            code: _K32.getLastError(),
            notConnected: true,
          );
        }
        final count = bytesRead.value;
        if (count == 0) {
          _K32.sleep(5);
          continue;
        }
        pending += decoder.convert(readBuf.asTypedList(count));
        while (true) {
          final idx = pending.indexOf('\n');
          if (idx < 0) break;
          final line = pending.substring(0, idx).trim();
          pending = pending.substring(idx + 1);
          if (line.isEmpty) continue;
          Object? msg;
          try {
            msg = jsonDecode(line);
          } catch (_) {
            continue;
          }
          if (msg is Map && msg['request_id'] == 1) {
            matched = Map<String, dynamic>.from(msg);
            break;
          }
        }
      }
      final err = matched['error'];
      if (err == null || err == 'success') {
        replies.add(MpvIpcReply(ok: true, data: matched['data']));
      } else {
        replies.add(
          MpvIpcReply(ok: false, error: err is String ? err : '$err'),
        );
      }
    }
    return replies;
  } finally {
    _K32.closeHandle(handle);
    calloc.free(written);
    calloc.free(avail);
    calloc.free(bytesRead);
    calloc.free(readBuf);
  }
}

/// 在辅助 isolate 里执行一组 IPC 命令。
Future<List<MpvIpcReply>> mpvPipeRun(
  String pipe,
  List<List<dynamic>> commands, {
  int timeoutMs = 700,
}) {
  if (!Platform.isWindows) {
    return Future.error(
      MpvPipeException('MPV 命名管道仅支持 Windows', notConnected: true),
    );
  }
  return Isolate.run(
    () => mpvPipeRunSync(pipe, commands, timeoutMs: timeoutMs),
  );
}
