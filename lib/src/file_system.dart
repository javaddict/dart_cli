import 'dart:io';

import 'package:glob/glob.dart';
import 'package:path/path.dart';

import 'misc.dart';
import 'process.dart';

UnsupportedError _unsupported(FileSystemEntityType type) =>
    UnsupportedError('Unsupported file system entity type: $type');

/// The error of renaming to another file system: ERROR_NOT_SAME_DEVICE or EXDEV.
final _crossDeviceError = Platform.isWindows ? 17 : 18;

final _variableRegExp = RegExp(r'\$(?:([A-Za-z_]\w*)|\{([A-Za-z_]\w*)\})');

String _expandVariables(String s) =>
    s.replaceAllMapped(_variableRegExp, (m) => env[m[1] ?? m[2]!] ?? '');

extension Path on String {
  bool isDirectory() => FileSystemEntity.isDirectorySync(this);

  bool isFile() => FileSystemEntity.isFileSync(this);

  bool isLink() => FileSystemEntity.isLinkSync(this);

  /// Whether this exists. A link exists if its target does.
  bool exists() => FileSystemEntity.typeSync(this) != .notFound;

  /// Deletes a file, a directory or a link (but not its target), if any.
  void delete() {
    // deleteSync() throws an exception if the file does not exist.
    if (exists() || isLink()) {
      // [deleteSync] works on all [FileSystemEntity] types when [recursive] is true.
      File(this).deleteSync(recursive: true);
    }
  }

  List<String> readLines() => File(this).readAsLinesSync();

  /// Copies a file or a directory. If this is a link, copies its target.
  ///
  /// See [DirectoryExt.copyTo] for [keepLinks].
  void copyTo(String path, {bool keepLinks = true}) {
    final type = FileSystemEntity.typeSync(this);
    switch (type) {
      case .file:
        File(this).copyTo(File(path), checked: true);
      case .directory:
        Directory(this)
            .copyTo(Directory(path), keepLinks: keepLinks, checked: true);
      case .notFound:
        throw FileSystemException('File or directory not found', this);
      default:
        throw _unsupported(type);
    }
  }

  /// Moves a file, a directory or a link (but not its target).
  ///
  /// Creates the parent directory if needed. An existing file is replaced, but
  /// a directory that is not empty is not.
  void moveTo(String path) {
    final type = FileSystemEntity.typeSync(this, followLinks: false);
    final void Function() rename;
    final void Function() copy;
    switch (type) {
      case .file:
        rename = () => File(this).renameSync(path);
        copy = () => copyTo(path);
      case .link:
        rename = () => Link(this).renameSync(path);
        copy = () => Link(path).createSync(Link(this).targetSync());
      case .directory:
        if (isWithin(
          Directory(this).resolveSymbolicLinksSync(),
          _resolve(path),
        )) {
          throw FileSystemException(
            'Cannot move a directory into itself',
            path,
          );
        }
        rename = () => Directory(this).renameSync(path);
        copy = () => copyTo(path);
      case .notFound:
        throw FileSystemException('File or directory not found', this);
      default:
        throw _unsupported(type);
    }
    try {
      File(path)._creatingParent(rename);
    } on FileSystemException catch (e) {
      if (e.osError?.errorCode != _crossDeviceError) {
        rethrow;
      }
      // Treat an existing destination like renaming does.
      if (type == .directory) {
        if (path.isLink() ||
            path.isFile() ||
            path.isDirectory() &&
                Directory(path).listSync(followLinks: false).isNotEmpty) {
          throw FileSystemException('Destination already exists', path);
        }
      } else if (path.isLink() || type == .link && path.isFile()) {
        path.delete();
      }
      copy();
      delete();
    }
  }

  void clear() {
    final type = FileSystemEntity.typeSync(this);
    switch (type) {
      case .file:
      case .notFound:
        File(this).clear();
      case .directory:
        Directory(this).clear();
      default:
        throw _unsupported(type);
    }
  }

  void write(String s, {bool clearFirst = false, bool flush = false}) =>
      File(this).write(s, clearFirst: clearFirst, flush: flush);

  void writeln(String s, {bool clearFirst = false, bool flush = false}) =>
      File(this).writeln(s, clearFirst: clearFirst, flush: flush);

  void flush() => File(this).flush();

  List<String> find(String glob) =>
      Directory(this).find(glob).map((e) => e.path).toList();

  IOSink get async => File(this).async;

  bool touch() {
    if (Platform.isWindows) {
      final file = File(this);
      try {
        if (file.existsSync()) {
          final now = DateTime.timestamp();
          file.setLastAccessedSync(now);
          file.setLastModifiedSync(now);
        } else {
          file.createSync();
        }
      } catch (e) {
        stderr.writeln(e);
        return false;
      }
      return true;
    } else {
      return [
        'touch',
        '--',
        this,
      ].run(showCommand: false, showMessages: false, runInShell: false).ok;
    }
  }

  DateTime get lastModified => File(this).lastModifiedSync();

  bool isNewerThan(String other) => lastModified.isAfter(other.lastModified);

  bool isOlderThan(String other) => lastModified.isBefore(other.lastModified);

  void create() {
    File(this).createSync(recursive: true);
  }

  void createDir() {
    Directory(this).createSync(recursive: true);
  }

  String get parent => dirname(this);

  /// Expands `$NAME`, `${NAME}` and a leading `~` using [env].
  ///
  /// Unset variables become empty. Nothing else is special, in particular no
  /// command is substituted. In MSYS2, the result is a Windows path.
  String evaluate() {
    final expanded = this == '~' || startsWith('~/')
        ? home + _expandVariables(substring(1))
        : _expandVariables(this);
    if (!inMsys2 || expanded.isEmpty) {
      return expanded;
    }
    return [
      'cygpath',
      '-w',
      '--',
      expanded,
    ].run(showCommand: false, showMessages: false, runInShell: false).output;
  }
}

// Also good for tear-off
void create(String path) {
  path.create();
}

// Also good for tear-off
void createDir(String path) {
  path.createDir();
}

// Also good for tear-off
void delete(String path) {
  path.delete();
}

// Also good for tear-off
bool touch(String path) {
  return path.touch();
}

/// Opened by [FileExt.async] and not closed yet, by absolute path.
final Map<String, IOSink> _sinks = {};

extension FileExt on File {
  /// Performs [action], which writes to this file, and creates the parent
  /// directory only if it turns out to be missing.
  void _creatingParent(void Function() action) {
    try {
      action();
    } on PathNotFoundException {
      parent.createSync(recursive: true);
      action();
    }
  }

  void _write(String s, {bool clearFirst = false, bool flush = false}) =>
      _creatingParent(
        () => writeAsStringSync(
          s,
          mode: clearFirst ? .write : .append,
          flush: flush,
        ),
      );

  void copyTo(File file, {bool checked = false}) {
    if (!checked) {
      final type = FileSystemEntity.typeSync(path);
      switch (type) {
        case .file:
          break;
        case .notFound:
          throw FileSystemException('File not found', path);
        case .directory:
          throw FileSystemException('Is a directory', path);
        default:
          throw _unsupported(type);
      }
    }
    if (file.existsSync() && FileSystemEntity.identicalSync(path, file.path)) {
      // Some platforms would truncate the file.
      throw FileSystemException('Cannot copy a file to itself', path);
    }
    file._creatingParent(() => copySync(file.path));
  }

  void clear() => _write('', clearFirst: true, flush: true);

  void write(String s, {bool clearFirst = false, bool flush = false}) =>
      _write(s, clearFirst: clearFirst, flush: flush);

  void writeln(String s, {bool clearFirst = false, bool flush = false}) =>
      _write(
        '$s${inMsys2 ? '\n' : Platform.lineTerminator}', // I guess we will want to use '\n' in MSYS2
        clearFirst: clearFirst,
        flush: flush,
      );

  void flush() => _write('', flush: true);

  /// A sink appending to this file, shared until it is closed.
  ///
  /// Errors are reported only by [IOSink.close], [IOSink.flush] and
  /// [IOSink.done], so await one of them.
  IOSink get async {
    final key = normalize(absolute(path));
    final opened = _sinks[key];
    if (opened != null) {
      return opened;
    }
    if (FileSystemEntity.isDirectorySync(path)) {
      throw FileSystemException('Is a directory', path);
    }
    parent.createSync(recursive: true);
    final sink = _sinks[key] = openWrite(mode: .append);
    // This future is another one than [sink.done], and would report its error
    // again.
    sink.done.whenComplete(() => _sinks.remove(key)).ignore();
    return sink;
  }
}

/// Resolves links in the part of [path] that exists.
String _resolve(String path) {
  final full = normalize(absolute(path));
  final parent = dirname(full);
  return full == parent || full.exists()
      ? Directory(full).resolveSymbolicLinksSync()
      : join(_resolve(parent), basename(full));
}

extension DirectoryExt on Directory {
  /// Copies the content of this directory into [directory].
  ///
  /// Links are copied as links. Those to something in this directory point to
  /// its copy, and relative ones to something outside become absolute. If
  /// [keepLinks] is false, links to something outside this directory are
  /// replaced by what they point to, except that a link to a directory being
  /// copied becomes a link to its copy.
  ///
  /// Links existing in [directory] are replaced instead of followed.
  void copyTo(
    Directory directory, {
    bool keepLinks = true,
    bool checked = false,
  }) {
    if (!checked) {
      final type = FileSystemEntity.typeSync(path);
      switch (type) {
        case .directory:
          break;
        case .notFound:
          throw FileSystemException('Directory not found', path);
        case .file:
          throw FileSystemException('Is a file', path);
        default:
          throw _unsupported(type);
      }
    }
    if (directory.path.exists() && !directory.path.isDirectory()) {
      throw FileSystemException('Is not a directory', directory.path);
    }
    bool contains(String dir, String path) =>
        path == dir || isWithin(dir, path);
    final root = resolveSymbolicLinksSync();
    final destination = _resolve(directory.path);

    String targetOfCopy(Link link) {
      final target = link.targetSync();
      String inCopy(String path, String from) =>
          normalize(absolute(directory.path, relative(path, from: from)));

      if (isAbsolute(target)) {
        for (final from in [normalize(absolute(path)), root]) {
          if (contains(from, target)) {
            return inCopy(target, from);
          }
        }
        return target;
      }

      final resolved = link.path.exists()
          ? link.resolveSymbolicLinksSync()
          : null;
      if (resolved != null && !contains(root, resolved)) {
        return resolved;
      }
      final parent = link.parent.resolveSymbolicLinksSync();
      if (!contains(root, parent)) {
        // Found by following a link to the outside.
        return resolved == null ? target : inCopy(resolved, root);
      }
      // A target such as "../../root/file" leaves this directory and comes
      // back, which doesn't work in the copy.
      final ups = split(normalize(target)).takeWhile((s) => s == '..').length;
      final depth = parent == root
          ? 0
          : split(relative(parent, from: root)).length;
      if (ups > depth) {
        final inside = resolved ?? normalize(join(parent, target));
        if (contains(root, inside)) {
          return relative(inside, from: parent);
        }
      }
      return target;
    }

    void createLink(String path, String target) {
      if (path.isLink() || path.isFile()) {
        path.delete();
      }
      Link(path).createSync(target);
    }

    void copyFile(String from, String to) {
      // Otherwise the target of the link would be overwritten.
      if (to.isLink()) {
        to.delete();
      }
      File(from).copySync(to);
    }

    // [copying] maps the directories being copied to their copies.
    void copy(Directory from, String to, Map<String, String> copying) {
      final source = from.resolveSymbolicLinksSync();
      final existing = copying[source];
      if (existing != null) {
        createLink(to, relative(existing, from: dirname(to)));
        return;
      }
      if (contains(source, destination)) {
        throw FileSystemException(
          'Cannot copy a directory into itself',
          directory.path,
        );
      }
      if (copying.isNotEmpty && to.isLink()) {
        to.delete();
      }
      Directory(to).createSync(recursive: true);
      final nowCopying = {...copying, source: to};
      // By default, links are listed as what they point to.
      for (final entity in from.listSync(followLinks: false)) {
        final newPath = join(to, basename(entity.path));
        switch (entity) {
          case Directory():
            copy(entity, newPath, nowCopying);
          case Link()
              when !keepLinks &&
                  entity.path.exists() &&
                  !contains(root, entity.resolveSymbolicLinksSync()):
            if (entity.path.isDirectory()) {
              copy(Directory(entity.path), newPath, nowCopying);
            } else {
              copyFile(entity.path, newPath);
            }
          case Link():
            createLink(newPath, targetOfCopy(entity));
          case File():
            copyFile(entity.path, newPath);
        }
      }
    }

    copy(this, directory.path, {});
  }

  void clear() {
    for (final entity in listSync(followLinks: false)) {
      // [deleteSync] works on all [FileSystemEntity] types when [recursive] is true.
      entity.deleteSync(recursive: true);
    }
  }

  List<FileSystemEntity> find(String glob) {
    final type = FileSystemEntity.typeSync(path);
    if (type == .notFound) {
      throw FileSystemException('Directory not found', path);
    } else if (type != .directory) {
      throw FileSystemException('Is not a directory', path);
    }
    final g = Glob(glob);
    return [
      for (final e in listSync(recursive: true))
        if (g.matches(relative(e.path, from: path))) e,
    ];
  }
}
