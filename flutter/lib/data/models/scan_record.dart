// 扫描缓存指纹相关结构，与 library.json 里的 `scan` 字段一一对应。

class ScanFileRef {
  const ScanFileRef({required this.name, required this.size});

  final String name;
  final int size;

  factory ScanFileRef.fromJson(Map<String, dynamic> json) => ScanFileRef(
    name: json['name'] is String ? json['name'] as String : '',
    size: json['size'] is num ? (json['size'] as num).toInt() : 0,
  );

  Map<String, dynamic> toJson() => {'name': name, 'size': size};

  @override
  bool operator ==(Object other) =>
      other is ScanFileRef && other.name == name && other.size == size;

  @override
  int get hashCode => Object.hash(name, size);
}

class ScanSubdirRef {
  const ScanSubdirRef({required this.name, this.mtimeMs = 0});

  final String name;
  final num mtimeMs;

  factory ScanSubdirRef.fromJson(Map<String, dynamic> json) => ScanSubdirRef(
    name: json['name'] is String ? json['name'] as String : '',
    mtimeMs: json['mtimeMs'] is num ? json['mtimeMs'] as num : 0,
  );

  Map<String, dynamic> toJson() => {'name': name, 'mtimeMs': mtimeMs};
}

class ScanPathRef {
  const ScanPathRef({required this.path, required this.size});

  final String path;
  final int size;

  factory ScanPathRef.fromJson(Map<String, dynamic> json) => ScanPathRef(
    path: json['path'] is String ? json['path'] as String : '',
    size: json['size'] is num ? (json['size'] as num).toInt() : 0,
  );

  Map<String, dynamic> toJson() => {'path': path, 'size': size};
}

class ScanRecord {
  const ScanRecord({
    required this.dir,
    required this.depth,
    required this.at,
    this.verifiedAt,
    this.flatFiles = const [],
    this.subdirs = const [],
    this.deepFiles = const [],
    this.children,
  });

  final String dir;
  final int depth;
  final int at;
  final int? verifiedAt;
  final List<ScanFileRef> flatFiles;
  final List<ScanSubdirRef> subdirs;
  final List<ScanPathRef> deepFiles;

  /// 仅合并了单文件目录的根条目会有：各子目录各自独立的扫描记录。
  final List<ScanRecord>? children;

  factory ScanRecord.fromJson(Map<String, dynamic> json) {
    List<T> list<T>(String key, T Function(Map<String, dynamic>) parse) {
      final raw = json[key];
      if (raw is! List) return <T>[];
      return raw
          .whereType<Map>()
          .map((e) => parse(Map<String, dynamic>.from(e)))
          .toList();
    }

    final rawChildren = json['children'];
    return ScanRecord(
      dir: json['dir'] is String ? json['dir'] as String : '',
      depth: json['depth'] is num ? (json['depth'] as num).toInt() : 0,
      at: json['at'] is num ? (json['at'] as num).toInt() : 0,
      verifiedAt: json['verifiedAt'] is num
          ? (json['verifiedAt'] as num).toInt()
          : null,
      flatFiles: list('flatFiles', ScanFileRef.fromJson),
      subdirs: list('subdirs', ScanSubdirRef.fromJson),
      deepFiles: list('deepFiles', ScanPathRef.fromJson),
      children: rawChildren is List
          ? rawChildren
                .whereType<Map>()
                .map((e) => ScanRecord.fromJson(Map<String, dynamic>.from(e)))
                .toList()
          : null,
    );
  }

  ScanRecord copyWith({int? at, int? verifiedAt}) => ScanRecord(
    dir: dir,
    depth: depth,
    at: at ?? this.at,
    verifiedAt: verifiedAt ?? this.verifiedAt,
    flatFiles: flatFiles,
    subdirs: subdirs,
    deepFiles: deepFiles,
    children: children,
  );

  Map<String, dynamic> toJson() => {
    'dir': dir,
    'depth': depth,
    'at': at,
    if (verifiedAt != null) 'verifiedAt': verifiedAt,
    'flatFiles': [for (final f in flatFiles) f.toJson()],
    'subdirs': [for (final s in subdirs) s.toJson()],
    'deepFiles': [for (final f in deepFiles) f.toJson()],
    if (children != null) 'children': [for (final c in children!) c.toJson()],
  };
}
