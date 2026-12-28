/// 弹弹play 账号的编译期默认值。
///
/// 个人配置版通过 `--dart-define-from-file` 注入 `DANDANPLAY_ACCOUNT` 与
/// `DANDANPLAY_PASSWORD`；公开源码和公开构建不提供这些 define，默认为空。
class DandanDefaults {
  const DandanDefaults({this.account = '', this.password = ''});

  final String account;
  final String password;

  static const DandanDefaults fromEnvironment = DandanDefaults(
    account: String.fromEnvironment('DANDANPLAY_ACCOUNT'),
    password: String.fromEnvironment('DANDANPLAY_PASSWORD'),
  );
}
