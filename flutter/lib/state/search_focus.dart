import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 全局快捷键请求首页搜索框聚焦（`/` 或 `Ctrl+K`）。
class SearchFocusRequest extends ChangeNotifier {
  bool _pending = false;

  void request() {
    _pending = true;
    notifyListeners();
  }

  /// 首页取出并消费挂起的聚焦请求。
  bool consume() {
    if (!_pending) return false;
    _pending = false;
    return true;
  }
}

final searchFocusRequestProvider = Provider<SearchFocusRequest>((ref) {
  final request = SearchFocusRequest();
  ref.onDispose(request.dispose);
  return request;
});
