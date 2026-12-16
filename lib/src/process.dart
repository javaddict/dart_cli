import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:process_run/process_run.dart';

bool defaultShowCommand = true;
bool defaultShowMessages = true;
bool defaultRunInShell = false;

// Lets [set] and [cd] apply to exactly the code they are given, including its
// asynchronous parts.
final _overridesKey = Object();
final _workingDirectoryKey = Object();

class _EnvironmentVariables {
  final Map<String, String> _inherited = Platform.environment;

  // A null value stands for an inherited variable that has been unset.
  final Map<String, String?> _rootOverrides = {};

  Map<String, String?> get _overrides =>
      Zone.current[_overridesKey] as Map<String, String?>? ?? _rootOverrides;

  String? operator [](String key) =>
      _overrides.containsKey(key) ? _overrides[key] : _inherited[key];

  void operator []=(String key, String value) {
    if (_inherited[key] != value) {
      _overrides[key] = value;
    } else {
      _overrides.remove(key);
    }
  }

  void unset(String key) {
    if (_inherited.containsKey(key)) {
      _overrides[key] = null;
    } else {
      _overrides.remove(key);
    }
  }

  final pathSeparator = Platform.isWindows ? ';' : ':';

  void prependToPATH(String path) {
    final current = env['PATH'];
    env['PATH'] = current == null ? path : '$path$pathSeparator$current';
  }

  // A map can't tell [Process] to remove an inherited variable.
  bool get _inheritable => !_overrides.containsValue(null);

  Map<String, String> _toMap() => {
    if (!_inheritable) ..._inherited,
    for (final MapEntry(:key, :value) in _overrides.entries) key: ?value,
  }..removeWhere((key, _) => env[key] == null);

  /// Looks [executable] up in an overridden PATH.
  ///
  /// Since Dart 3.14, [Process] on macOS uses the PATH of this process instead
  /// of the one given to the child.
  String _locate(String executable) {
    final path = _overrides['PATH'];
    if (Platform.isWindows || path == null || executable.contains('/')) {
      return executable;
    }
    for (final dir in path.split(pathSeparator)) {
      final candidate = p.absolute(dir, executable);
      final stat = FileStat.statSync(candidate);
      if (stat.type == FileSystemEntityType.file && stat.mode & 0x49 != 0) {
        return candidate;
      }
    }
    return executable;
  }
}

final env = _EnvironmentVariables();

/// Runs [toDo] with [overrides] added to [env].
///
/// Changes to [env] made by [toDo] are undone as well. If [toDo] is
/// asynchronous, they stay in effect for it until it completes, without
/// affecting the code outside.
T set<T>(Map<String, String> overrides, T Function() toDo) => runZoned(
  () {
    for (final MapEntry(:key, :value) in overrides.entries) {
      env[key] = value;
    }
    return toDo();
  },
  zoneValues: {
    _overridesKey: <String, String?>{...env._overrides},
  },
);

String? get _workingDirectory => Zone.current[_workingDirectoryKey] as String?;

/// Runs [toDo] with [path] as the default working directory of commands.
///
/// This doesn't affect file operations. [toDo] can be asynchronous, see [set].
T cd<T>(String path, T Function() toDo) =>
    runZoned(toDo, zoneValues: {_workingDirectoryKey: path});

final Stream<List<int>> _stdin = stdin.asBroadcastStream();

const _utf8 = Utf8Codec(allowMalformed: true);

String get _shell => env['SHELL'] ?? env['COMSPEC'] ?? '/bin/sh';

bool get _shellIsCmd => _shell.contains('cmd.exe');

// [Process.runSync] has a bug in its own [runInShell].
List<String> _inShell(String command) => [
  _shell,
  _shellIsCmd ? '/c' : '-c',
  command,
];

void _checkNotEmpty(List<String> command) {
  if (command.isEmpty) {
    throw ArgumentError('The command can not be empty.');
  }
}

ProcessResult _run(
  List<String> command, {
  required String? at,
  required bool showMessages,
  required Encoding encoding,
}) {
  _checkNotEmpty(command);
  final [executable, ...arguments] = command;
  final r = Process.runSync(
    env._locate(executable),
    arguments,
    workingDirectory: at ?? _workingDirectory,
    environment: env._toMap(),
    includeParentEnvironment: env._inheritable,
    stdoutEncoding: encoding,
    stderrEncoding: encoding,
  );
  if (showMessages && r.stdout != '') {
    stdout.writeln(r.stdout);
  }
  if (showMessages && r.stderr != '') {
    stderr.writeln(r.stderr);
  }
  return r;
}

Future<ProcessResult> _start(
  List<String> command, {
  required String? at,
  required bool showMessages,
  required bool saveMessages,
  required (StreamConsumer<String>?, StreamConsumer<String>?) redirectMessages,
  required List<String> input,
  required bool interactive,
  required Encoding encoding,
}) async {
  _checkNotEmpty(command);
  final [executable, ...arguments] = command;
  final process = await Process.start(
    env._locate(executable),
    arguments,
    workingDirectory: at ?? _workingDirectory,
    environment: env._toMap(),
    includeParentEnvironment: env._inheritable,
  );

  Future<void> consume(
    Stream<List<int>> source,
    IOSink console,
    StreamConsumer<String>? redirect,
    StringBuffer buffer,
  ) {
    final messages = source.transform(encoding.decoder).map((s) {
      if (showMessages) {
        console.write(s);
      }
      if (saveMessages) {
        buffer.write(s);
      }
      return s;
    });
    return redirect == null ? messages.drain() : messages.pipe(redirect);
  }

  final outBuf = StringBuffer();
  final errBuf = StringBuffer();
  final consumed = Future.wait([
    consume(process.stdout, stdout, redirectMessages.$1, outBuf),
    consume(process.stderr, stderr, redirectMessages.$2, errBuf),
  ]);
  // Errors are reported when this is awaited below.
  consumed.ignore();

  // It's not an error if the process exits without reading all its input.
  process.stdin.done.ignore();
  input.forEach(process.stdin.writeln);
  StreamSubscription<List<int>>? forwarding;
  if (interactive) {
    forwarding = _stdin.listen(
      process.stdin.add,
      onDone: () => process.stdin.close().ignore(),
    );
  } else {
    process.stdin.close().ignore();
  }

  final exitCode = await process.exitCode;
  await forwarding?.cancel();
  // The last messages can arrive after the exit code. Don't wait forever
  // because a background process may have inherited stdout or stderr.
  await consumed.timeout(
    const Duration(seconds: 2),
    onTimeout: () => const <void>[],
  );
  return ProcessResult(
    process.pid,
    exitCode,
    outBuf.toString(),
    errBuf.toString(),
  );
}

extension CommandParts on List<String> {
  ProcessResult run({
    String? at,
    bool? showCommand,
    bool? showMessages,
    bool? runInShell,
  }) {
    runInShell ??= defaultRunInShell;
    final command = _toCommand(runInShell);
    if (showCommand ?? defaultShowCommand) {
      stdout.writeln(concatenate());
    }
    return _run(
      command,
      at: at,
      showMessages: showMessages ?? defaultShowMessages,
      encoding: _encoding(runInShell),
    );
  }

  /// Standard input of the process is [input], followed by what this process
  /// receives if [interactive] is true.
  ///
  /// Use of [interactive] with true must explicitly terminate itself at the end
  /// of [main]. (https://github.com/dart-lang/sdk/issues/45098)
  Future<ProcessResult> running({
    String? at,
    bool? showCommand,
    bool? showMessages,
    bool saveMessages = false,
    (StreamConsumer<String>?, StreamConsumer<String>?) redirectMessages = (
      null,
      null,
    ),
    List<String> input = const [],
    bool interactive = false,
    bool? runInShell,
  }) async {
    runInShell ??= defaultRunInShell;
    final command = _toCommand(runInShell);
    if (showCommand ?? defaultShowCommand) {
      stdout.writeln(concatenate());
    }
    return _start(
      command,
      at: at,
      showMessages: showMessages ?? defaultShowMessages,
      saveMessages: saveMessages,
      redirectMessages: redirectMessages,
      input: input,
      interactive: interactive,
      encoding: _encoding(runInShell),
    );
  }

  String concatenate() => argumentsToString(this);

  List<String> _toCommand(bool runInShell) {
    _checkNotEmpty(this);
    if (!runInShell) {
      return this;
    }
    return _inShell(
      _shellIsCmd
          ? concatenate()
          : map((s) => "'${s.replaceAll("'", "'\"'\"'")}'").join(' '),
    );
  }

  Encoding _encoding(bool runInShell) =>
      runInShell && Platform.isWindows ? systemEncoding : _utf8;
}

extension Command on String {
  ProcessResult run({
    String? at,
    bool? showCommand,
    bool? showMessages,
    bool? runInShell,
  }) {
    if (showCommand ?? defaultShowCommand) {
      stdout.writeln(this);
    }
    return _run(
      _toCommand(runInShell ?? defaultRunInShell),
      at: at,
      showMessages: showMessages ?? defaultShowMessages,
      encoding: _utf8,
    );
  }

  /// See [CommandParts.running].
  Future<ProcessResult> running({
    String? at,
    bool? showCommand,
    bool? showMessages,
    bool saveMessages = false,
    (StreamConsumer<String>?, StreamConsumer<String>?) redirectMessages = (
      null,
      null,
    ),
    List<String> input = const [],
    bool interactive = false,
    bool? runInShell,
  }) async {
    if (showCommand ?? defaultShowCommand) {
      stdout.writeln(this);
    }
    return _start(
      _toCommand(runInShell ?? defaultRunInShell),
      at: at,
      showMessages: showMessages ?? defaultShowMessages,
      saveMessages: saveMessages,
      redirectMessages: redirectMessages,
      input: input,
      interactive: interactive,
      encoding: _utf8,
    );
  }

  List<String> separate() => stringToArguments(this);

  List<String> _toCommand(bool runInShell) =>
      runInShell ? _inShell(this) : separate();
}

final _lineTerminatorRegExp = RegExp(r'\r?\n');
final _lastLineTerminatorRegExp = RegExp(r'\r?\n$');

List<String> _toLines(Object? messages) {
  final s = (messages as String? ?? '').replaceFirst(
    _lastLineTerminatorRegExp,
    '',
  );
  return s.isEmpty ? [] : s.split(_lineTerminatorRegExp);
}

extension ProcessResultExt on ProcessResult {
  List<String> get outputs => _toLines(this.stdout);

  List<String> get errors => _toLines(this.stderr);

  /// The first line of [outputs].
  String get output => outputs.firstOrNull ?? '';

  /// The first line of [errors].
  String get error => errors.firstOrNull ?? '';

  bool get ok => this.exitCode == 0;
}
