import 'dart:async';
import 'dart:io';

import 'package:dart_console/dart_console.dart';

class AnsiSpinner {
  final _console = Console();
  int _ticks = 0;
  Timer? _timer;
  final List<String> _animation;

  AnsiSpinner()
    : _animation = Platform.isWindows
          ? <String>[r'-', r'\', r'|', r'/']
          : <String>['⣾', '⣽', '⣻', '⢿', '⡿', '⣟', '⣯', '⣷'];

  /// Does nothing if stdout is not a terminal.
  void start() {
    if (_timer != null || !stdout.hasTerminal) {
      return;
    }
    _console.hideCursor();
    stdout.write(' ');
    _timer = Timer.periodic(const Duration(milliseconds: 100), _advance);
    _advance(_timer!);
  }

  void print() {
    stdout.write('\x1b[38;5;1m${_animation[_ticks]}\x1b[0m');
  }

  void _advance(Timer timer) {
    _console.cursorLeft();
    print();
    _ticks = (_ticks + 1) % _animation.length;
  }

  void stop() {
    if (_timer == null) {
      return;
    }
    _timer?.cancel();
    _timer = null;
    _console.cursorLeft();
    _console.eraseCursorToEnd(); // Erase from the cursor position to the end of the line.
    _console.showCursor();
  }
}

/// Asks until the answer is valid.
///
/// [options] are matched case-insensitively and returned as they were given.
/// [check] applies to every answer but [defaultAnswer].
String ask(
  String question, {
  List<String> options = const [],
  List<String> descriptions = const [],
  String? defaultAnswer,
  bool Function(String)? check,
}) {
  assert(descriptions.isEmpty || descriptions.length == options.length);
  assert(
    options.isEmpty || defaultAnswer == null || options.contains(defaultAnswer),
  );
  while (true) {
    final detailedOptions = <String>[];
    if (options.isNotEmpty) {
      for (var i = 0; i < options.length; i++) {
        detailedOptions.add(
          '(\u001B[1m${options[i]}\u001B[0m)${i < descriptions.length ? descriptions[i] : ''}',
        );
      }
    }
    stdout.write(
      '$question '
      '${options.isNotEmpty ? '[${detailedOptions.join('/')}] ' : ''}'
      '${defaultAnswer != null ? '($defaultAnswer) ' : ''}',
    );
    final line = stdin.readLineSync();
    final answer = line?.trim() ?? '';
    if (answer.isEmpty) {
      if (defaultAnswer != null) {
        return defaultAnswer;
      }
      if (line == null) {
        throw StdinException('No more input to answer "$question"');
      }
    } else {
      final accepted = options.isEmpty || options.contains(answer)
          ? answer
          : options
                .where((o) => o.toLowerCase() == answer.toLowerCase())
                .firstOrNull;
      if (accepted != null && (check == null || check(accepted))) {
        return accepted;
      }
      stdout.writeln('Invalid answer: $answer');
    }
  }
}
