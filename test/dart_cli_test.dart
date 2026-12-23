import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_cli/dart_cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late String dir;
  String at(String path) => p.join(dir, path);

  setUp(() {
    defaultShowCommand = false;
    defaultShowMessages = false;
    dir = Directory.systemTemp
        .createTempSync('dart_cli_test')
        .resolveSymbolicLinksSync();
  });
  tearDown(() => Directory(dir).deleteSync(recursive: true));

  group('run', () {
    test('splits output into lines', () {
      expect(['printf', r'a\nb\n'].run().outputs, ['a', 'b']);
      expect(['printf', r'a\r\nb\r\n'].run().outputs, ['a', 'b']);
      expect(['true'].run().outputs, isEmpty);
    });

    test('quotes arguments for the shell', () {
      const tricky = r'''it's "$HOME" *''';
      expect(['printf', '%s', tricky].run(runInShell: true).output, tricky);
    });

    test('accepts output that is not UTF-8', () {
      expect(['printf', r'a\377b'].run().stdout, 'a�b');
    });

    test('rejects an empty command', () {
      expect(() => <String>[].run(), throwsArgumentError);
      expect(() => <String>[].run(runInShell: true), throwsArgumentError);
      expect(() => ''.run(), throwsArgumentError);
    });
  });

  group('running', () {
    test('closes stdin after the input', () async {
      final r = await 'cat'.running(input: ['a', 'b'], saveMessages: true);
      expect(r.outputs, ['a', 'b']);
    }, timeout: const Timeout(Duration(seconds: 10)));

    test('survives a process that does not read its input', () async {
      final input = List.filled(5000, 'x' * 100);
      expect((await 'false'.running(input: input)).exitCode, 1);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });

    test('returns only after all output has arrived', () async {
      for (var i = 0; i < 200; i++) {
        final r = await ['printf', 'abc'].running(saveMessages: true);
        expect(r.stdout, 'abc', reason: 'iteration $i');
      }
    });

    test('accepts output that is not UTF-8', () async {
      final r = await ['printf', r'a\377b'].running(saveMessages: true);
      expect(r.stdout, 'a�b');
    });

    test('redirects and saves at the same time', () async {
      final out = File(at('out')).openWrite();
      final r = await 'echo hi'.running(
        saveMessages: true,
        redirectMessages: (_Lines(out), null),
      );
      expect(r.output, 'hi');
      expect(File(at('out')).readAsStringSync(), 'hi\n');
    });

    test('waits for a slow consumer', () async {
      final consumer = _Slow(const Duration(milliseconds: 2500));
      await 'echo hi'.running(redirectMessages: (consumer, null));
      expect(consumer.received.toString(), 'hi\n');
    });

    test('redirects stdout and stderr to the same consumer', () async {
      final out = _Lines(File(at('out')).openWrite());
      final r = await 'echo a; echo b >&2'.running(
        runInShell: true,
        saveMessages: true,
        redirectMessages: (out, out),
      );
      expect(at('out').readLines(), unorderedEquals(['a', 'b']));
      expect((r.output, r.error), ('a', 'b'));
    });

    test('reports an error of the consumer', () async {
      await expectLater(
        'echo a'.running(redirectMessages: (_Failing(), null)),
        throwsStateError,
      );
      // An unhandled error would fail this test.
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });

    test('does not wait for a background process', () async {
      final watch = Stopwatch()..start();
      final r = await 'sleep 8 & echo hi'.running(
        runInShell: true,
        saveMessages: true,
      );
      expect(r.output, 'hi');
      expect(watch.elapsed, lessThan(const Duration(seconds: 6)));
    });
  });

  group('environment', () {
    test('set is undone, also after an exception', () {
      String? child() => ['printenv', 'DART_CLI_X'].run().output;
      set({'DART_CLI_X': '1'}, () => expect(child(), '1'));
      expect(child(), '');
      expect(
        () => set({'DART_CLI_X': '1'}, () => throw StateError('')),
        throwsStateError,
      );
      expect(env['DART_CLI_X'], isNull);
    });

    test('unset hides an inherited variable', () {
      set({}, () {
        env.unset('HOME');
        expect(env['HOME'], isNull);
        expect(['printenv', 'HOME'].run().ok, isFalse);
        expect(['printenv', 'PATH'].run().ok, isTrue);
      });
      expect(env['HOME'], isNotNull);
    });

    test('prependToPATH is used to find the executable', () async {
      final tool = at('bin/dart_cli_tool')..write('#!/bin/sh\necho found\n');
      ['chmod', '+x', tool].run();
      await set({}, () async {
        env.prependToPATH(at('bin'));
        expect('dart_cli_tool'.run().output, 'found');
        final r = await 'dart_cli_tool'.running(saveMessages: true);
        expect(r.output, 'found');
      });
    });
  });

  group('cd', () {
    test('is undone, also after an exception', () {
      final before = 'pwd'.run().output;
      cd(dir, () => expect('pwd'.run().output, dir));
      expect(() => cd(dir, () => throw StateError('')), throwsStateError);
      expect('pwd'.run().output, before);
    });

    test('combines relative paths', () {
      at('a/b').createDir();
      cd(at('a'), () {
        expect(cd('b', () => 'pwd'.run().output), at('a/b'));
        expect('pwd'.run(at: 'b').output, at('a/b'));
        expect('pwd'.run(at: dir).output, dir);
      });
    });

    test('stays in effect for an asynchronous body only', () async {
      final before = 'pwd'.run().output;
      final inside = cd(dir, () async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return 'pwd'.run().output;
      });
      expect('pwd'.run().output, before);
      expect(await inside, dir);
    });
  });

  group('files', () {
    test('write recreates a parent deleted in the meantime', () {
      at('o/x').write('1');
      at('o').delete();
      at('o/x').write('2');
      expect(at('o/x').readLines(), ['2']);
    });

    test('write appends, clearFirst replaces', () {
      at('f')
        ..write('a')
        ..write('b');
      expect(at('f').readLines(), ['ab']);
      at('f').write('c', clearFirst: true);
      expect(at('f').readLines(), ['c']);
      at('f').clear();
      expect(at('f').readLines(), isEmpty);
    });

    test('write goes through a link', () {
      at('real').write('a');
      Link(at('link')).createSync(at('real'));
      at('link').write('b');
      expect(at('link').isLink(), isTrue);
      expect(at('real').readLines(), ['ab']);
    });

    test('async reopens a closed sink', () async {
      for (final s in ['a', 'b']) {
        final sink = at('d/f').async;
        expect(at('d/f').async, same(sink));
        sink.write(s);
        await sink.close();
      }
      expect(at('d/f').readLines(), ['ab']);
      expect(() => dir.async, throwsA(isA<FileSystemException>()));
    });

    test('async reports an error only once', () async {
      at('f').create();
      ['chmod', '000', at('f')].run();
      final sink = at('f').async..write('a');
      // An unhandled error would fail this test.
      await expectLater(sink.close(), throwsA(isA<FileSystemException>()));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });

    test('delete removes links but not their targets', () {
      at('t/f').write('x');
      Link(at('dir')).createSync(at('t'));
      Link(at('broken')).createSync(at('nope'));
      at('dir').delete();
      at('broken').delete();
      at('missing').delete();
      expect(at('dir').isLink(), isFalse);
      expect(at('broken').isLink(), isFalse);
      expect(at('t/f').isFile(), isTrue);
    });

    test('copyTo creates the parent and rejects bad arguments', () {
      at('f').write('x');
      at('f').copyTo(at('new/g'));
      expect(at('new/g').readLines(), ['x']);
      final fails = throwsA(isA<FileSystemException>());
      expect(() => at('f').copyTo(at('f')), fails);
      expect(() => at('f').copyTo(at('new')), fails);
      expect(() => at('missing').copyTo(at('x/y')), fails);
      expect(at('x').exists(), isFalse);
      expect(at('f').readLines(), ['x']);
    });

    test('moveTo moves files, directories and broken links', () {
      at('f').write('x');
      at('f').moveTo(at('new/g'));
      expect(at('f').exists(), isFalse);
      at('new').moveTo(at('a/b'));
      expect(at('a/b/g').readLines(), ['x']);
      Link(at('broken')).createSync('nope');
      at('broken').moveTo(at('c/broken'));
      expect(Link(at('c/broken')).targetSync(), 'nope');
      expect(at('broken').isLink(), isFalse);
    });

    test('moveTo does not merge directories', () {
      at('a/f').write('new');
      at('b/f').write('old');
      final fails = throwsA(isA<FileSystemException>());
      expect(() => at('a').moveTo(at('b')), fails);
      expect(() => at('a').moveTo(at('a/in/it')), fails);
      expect(at('a').find('**'), [at('a/f')]);
      expect(at('b/f').readLines(), ['old']);
    });

    test('find matches relative paths', () {
      at('a/x.log').write('');
      at('a/b/y.log').write('');
      expect(dir.find('*/*.log'), [at('a/x.log')]);
      expect(dir.find('**.log'), hasLength(2));
    });

    test('touch', () {
      expect(at('t').touch(), isTrue);
      expect(at('t').isFile(), isTrue);
      expect(at('no/t').touch(), isFalse);
    });

    test('evaluate', () {
      expect('~/a b'.evaluate(), '$home/a b');
      expect('~'.evaluate(), home);
      expect(r'$HOME/a'.evaluate(), '$home/a');
      expect(''.evaluate(), '');
      expect(r'${HOME}x/$DART_CLI_X.'.evaluate(), '${home}x/.');
      for (final s in [
        r'$(echo x)',
        '`echo x`',
        'a"; echo x; "',
        r'a\tb',
        '-n',
      ]) {
        expect(s.evaluate(), s);
      }
      set({'HOME': '/x'}, () => expect('~/a'.evaluate(), '/x/a'));
      expect(home, isNot('/x'));
    });
  });

  group('copying a directory', () {
    test('keeps links, also broken and cyclic ones', () {
      at('a/f').write('x');
      Link(at('a/rel')).createSync('f');
      Link(at('a/sub/abs')).createSync(at('a/f'), recursive: true);
      Link(at('a/broken')).createSync('nope');
      Link(at('a/self')).createSync('.');
      at('a').copyTo(at('b'));
      at('a').copyTo(at('b')); // over an existing copy
      expect(Link(at('b/rel')).targetSync(), 'f');
      expect(Link(at('b/sub/abs')).targetSync(), at('b/f'));
      expect(Link(at('b/broken')).targetSync(), 'nope');
      expect(Link(at('b/self')).targetSync(), '.');
    });

    test('with keepLinks: false copies what is outside', () {
      at('ext/g').write('y');
      at('a/f').write('x');
      Link(at('a/in')).createSync('f');
      Link(at('a/self')).createSync('.');
      Link(at('a/file')).createSync(at('ext/g'));
      Link(at('a/dir')).createSync(at('ext'));
      Directory(at('a')).copyTo(Directory(at('b')), keepLinks: false);
      expect(at('b/in').isLink(), isTrue);
      expect(at('b/self').isLink(), isTrue);
      expect(at('b/file').isLink(), isFalse);
      expect(at('b/dir').isLink(), isFalse);
      expect(at('b/dir/g').readLines(), ['y']);
    });

    test('keeps relative links to the outside working', () {
      at('ext/g').write('y');
      Link(at('a/l')).createSync('../ext/g', recursive: true);
      at('a').copyTo(at('x/y/b'));
      expect(at('x/y/b/l').isLink(), isTrue);
      expect(at('x/y/b/l').readLines(), ['y']);
      at('a').copyTo(at('c'), keepLinks: false);
      expect(at('c/l').isLink(), isFalse);
      expect(at('c/l').readLines(), ['y']);
    });

    test('keeps links to the root and those that leave and return', () {
      at('a/f').write('x');
      Link(at('a/root')).createSync(at('a'));
      Link(at('a/s/back')).createSync('../../a/f', recursive: true);
      at('a').copyTo(at('x/b'));
      expect(Link(at('x/b/root')).targetSync(), at('x/b'));
      expect(Link(at('x/b/s/back')).targetSync(), '../f');
    });

    test('replaces links in the destination', () {
      at('ext/f').write('old');
      at('a/f').write('new');
      at('a/d/f').write('new');
      Link(at('b/f')).createSync(at('ext/f'), recursive: true);
      Link(at('b/d')).createSync(at('ext'));
      at('a').copyTo(at('b'));
      expect(at('ext/f').readLines(), ['old']);
      expect(at('b/f').readLines(), ['new']);
      expect(at('b/d').isLink(), isFalse);
      expect(at('b/d/f').readLines(), ['new']);
    });

    test('with keepLinks: false ends for cycles outside', () {
      at('ext/sub/g').write('y');
      Link(at('ext/self')).createSync('.');
      Link(at('ext/sub/up')).createSync('..');
      Link(at('a/dir')).createSync(at('ext'), recursive: true);
      at('a').copyTo(at('b'), keepLinks: false);
      expect(at('b/dir').isLink(), isFalse);
      expect(Link(at('b/dir/self')).targetSync(), '.');
      expect(Link(at('b/dir/sub/up')).targetSync(), '..');
      expect(at('b/dir/sub/g').readLines(), ['y']);
      // The destination is in a directory to be copied.
      expect(
        () => at('a').copyTo(at('ext/b'), keepLinks: false),
        throwsA(isA<FileSystemException>()),
      );
      expect(at('ext/b/dir').exists(), isFalse);
    });

    test('rejects a file or itself as the destination', () {
      at('a/f').write('x');
      at('file').write('x');
      final fails = throwsA(isA<FileSystemException>());
      expect(() => at('a').copyTo(at('file')), fails);
      expect(() => at('a').copyTo(at('a')), fails);
      expect(() => at('a').copyTo(at('a/in/it')), fails);
      expect(at('a/in').exists(), isFalse);
      at('a').copyTo(at('ab')); // only shares a prefix
      expect(at('ab/f').isFile(), isTrue);
    });
  });

  test('createTempFile', () {
    final files = [
      createTempFile(),
      createTempFile(suffix: ''),
      createTempFile(suffix: 'txt'),
      createTempFile(suffix: '.txt'),
    ];
    expect(files.map(p.extension), ['', '', '.txt', '.txt']);
    expect(files.every((f) => f.isFile()), isTrue);
    deleteTempFiles();
    expect(files.any((f) => f.exists()), isFalse);
  });

  group('script', () {
    Future<ProcessResult> dart(String name, String body, String input) async {
      final script = at(
        name,
      )..write("import 'package:dart_cli/dart_cli.dart';\nvoid main() {$body}");
      final process = await Process.start(Platform.resolvedExecutable, [
        '--packages=${p.absolute('.dart_tool/package_config.json')}',
        script,
      ]);
      process.stdin.write(input);
      unawaited(process.stdin.close());
      final out = process.stdout.transform(utf8.decoder).join();
      final err = process.stderr.transform(utf8.decoder).join();
      final code = await process.exitCode.timeout(
        const Duration(seconds: 20),
        onTimeout: () {
          process.kill(.sigkill);
          return -1;
        },
      );
      return ProcessResult(process.pid, code, await out, await err);
    }

    test('scriptPath is decoded', () async {
      final r = await dart('a b 中.dart', 'print(scriptPath);', '');
      expect(r.output, at('a b 中.dart'));
    });

    const question = r"print('=${ask('q', options: ['y', 'n'])}');";

    test('ask returns the option as it was given', () async {
      final r = await dart('ask.dart', question, 'x\nY \n');
      expect(r.stdout, contains('=y'));
    });

    test('ask applies check to options', () async {
      const body =
          r"print('=${ask('q', options: ['y', 'n'], check: (s) => s == 'n')}');";
      final r = await dart('ask.dart', body, 'Y\nN\n');
      expect(r.stdout, contains('Invalid answer: Y'));
      expect(r.stdout, contains('=n'));
    });

    test('run shows messages as they are', () async {
      const body = "'echo hi'.run(showCommand: false);";
      expect((await dart('run.dart', body, '')).stdout, 'hi\n');
    });

    test('home does not keep a temporary value', () async {
      const body = "set({'HOME': '/x'}, () => print(home)); print(home);";
      final r = await dart('home.dart', body, '');
      expect(r.outputs, ['/x', home]);
    });

    test('the spinner writes nothing if there is no terminal', () async {
      const body = 'AnsiSpinner()..stop()..start()..stop();';
      expect((await dart('spinner.dart', body, '')).stdout, '');
    });

    test('interactive forwards stdin until it ends', () async {
      final r = await dart(
        'cat.dart',
        "'cat'.running(showCommand: false, interactive: true, input: ['a']);",
        'b\n',
      );
      expect(r.exitCode, 0);
      expect(r.outputs, ['a', 'b']);
    });

    test('ask fails when stdin ends', () async {
      final r = await dart('ask.dart', question, '');
      expect(r.exitCode, 255);
      expect(r.stderr, contains('StdinException'));
    });
  });
}

/// Takes [_delay] for every string.
class _Slow(final Duration _delay) implements StreamConsumer<String> {
  final received = StringBuffer();

  @override
  Future<void> addStream(Stream<String> stream) async {
    await for (final s in stream) {
      await Future<void>.delayed(_delay);
      received.write(s);
    }
  }

  @override
  Future<void> close() async {}
}

class _Failing implements StreamConsumer<String> {
  @override
  Future<void> addStream(Stream<String> stream) async {
    await stream.first;
    throw StateError('');
  }

  @override
  Future<void> close() async {}
}

/// Lets a file sink consume strings.
class _Lines(final IOSink _sink) implements StreamConsumer<String> {
  @override
  Future<void> addStream(Stream<String> stream) =>
      _sink.addStream(stream.transform(utf8.encoder));

  @override
  Future<void> close() => _sink.close();
}
