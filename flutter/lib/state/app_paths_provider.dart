import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/app_paths.dart';

final appPathsProvider = Provider<AppPaths>((ref) => AppEnv.paths);
