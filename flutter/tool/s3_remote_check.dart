// 只读检查 S3 同步前缀下的对象概况（不输出任何凭据）。
// 用法：dart run tool/s3_remote_check.dart <data/sync.json 路径>
import 'dart:io';

import 'package:anime_library/core/sync_config.dart';
import 'package:anime_library/services/sync/s3_client.dart';

Future<void> main(List<String> args) async {
  final path = args.isNotEmpty ? args[0] : 'data/sync.json';
  final cfg = SyncConfigStore(path).load();
  if (!cfg.isConfigured) {
    stderr.writeln('S3 未配置');
    exitCode = 1;
    return;
  }
  final client = S3Client(config: cfg);
  try {
    final prefix = '${cfg.normalizedPrefix}/';
    final objects = await client.listObjects(prefix);
    var totalBytes = 0;
    final groups = <String, int>{};
    final sizes = <String, int>{};
    String? latest;
    final metaKeys = <String>[];
    for (final o in objects) {
      totalBytes += o.size;
      final rest = o.key.substring(prefix.length);
      final slash = rest.indexOf('/');
      final group = slash < 0 ? rest : rest.substring(0, slash);
      groups[group] = (groups[group] ?? 0) + 1;
      sizes[group] = (sizes[group] ?? 0) + o.size;
      if (slash < 0) {
        metaKeys.add('${o.key}  (${o.size} B, ${o.lastModified})');
      }
      if (latest == null || o.lastModified.compareTo(latest) > 0) {
        latest = o.lastModified;
      }
    }
    stdout.writeln('prefix=$prefix objects=${objects.length} bytes=$totalBytes');
    final names = groups.keys.toList()..sort();
    for (final name in names) {
      stdout.writeln('  $name: ${groups[name]} 个, ${sizes[name]} B');
    }
    stdout.writeln('latest lastModified: $latest');
    for (final k in metaKeys) {
      stdout.writeln('  meta: $k');
    }
  } finally {
    client.close();
  }
}
