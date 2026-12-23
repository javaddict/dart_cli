Helpers for writing command-line scripts in Dart: running commands, handling
files through their paths, and simple terminal interaction.

```dart
import 'package:dart_cli/dart_cli.dart';

void main() async {
  'git status'.run();
  final r = await 'make 2>&1 | tail'.running(runInShell: true, saveMessages: true);
  'build/log.txt'.write(r.outputs.join('\n'), clearFirst: true);
}
```

With `runInShell: true`, commands are run by the shell in `$SHELL`, so stick to
syntax that all shells you use understand.

Some top-level names, such as `set`, `create` and `delete`, are common. If they
conflict with yours, import this library with `hide` or `as`.
