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
