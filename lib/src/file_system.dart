import 'dart:io';

import 'package:glob/glob.dart';
import 'package:path/path.dart';

import 'misc.dart';
import 'process.dart';

UnsupportedError _unsupported(FileSystemEntityType type) =>
    UnsupportedError('Unsupported file system entity type: $type');

extension Path on String {
  bool isDirectory() => FileSystemEntity.isDirectorySync(this);

  bool isFile() => FileSystemEntity.isFileSync(this);

  bool isLink() => FileSystemEntity.isLinkSync(this);

  /// Whether this exists. A link exists if its target does.
  bool exists() =>
      FileSystemEntity.typeSync(this) != FileSystemEntityType.notFound;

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
  void copyTo(String path) {
    final type = FileSystemEntity.typeSync(this);
    switch (type) {
      case FileSystemEntityType.file:
        File(this).copyTo(File(path), checked: true);
      case FileSystemEntityType.directory:
        Directory(this).copyTo(Directory(path), checked: true);
      case FileSystemEntityType.notFound:
        throw FileSystemException('File or directory not found', this);
      default:
        throw _unsupported(type);
    }
  }

  /// Moves a file, a directory or a link (but not its target).
  void moveTo(String path) {
    final type = FileSystemEntity.typeSync(this, followLinks: false);
    switch (type) {
      case FileSystemEntityType.file:
        try {
          File(this).renameSync(path);
        } on FileSystemException {
          copyTo(path);
          delete();
        }
      case FileSystemEntityType.link:
        try {
          Link(this).renameSync(path);
        } on FileSystemException {
          Link(path).createSync(Link(this).targetSync(), recursive: true);
          delete();
        }
      case FileSystemEntityType.directory:
        try {
          Directory(this).renameSync(path);
        } on FileSystemException {
          Directory(this).copyTo(Directory(path));
          delete();
        }
      case FileSystemEntityType.notFound:
        throw FileSystemException('File or directory not found', this);
      default:
        throw _unsupported(type);
    }
  }

  void clear() {
    final type = FileSystemEntity.typeSync(this);
    switch (type) {
      case FileSystemEntityType.file:
      case FileSystemEntityType.notFound:
        File(this).clear();
      case FileSystemEntityType.directory:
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

  /// Lets the shell expand variables and a leading `~`.
  String evaluate() {
    final path = this == '~' || startsWith('~/')
        ? '\$HOME${substring(1)}'
        : this;
    return '${inMsys2 ? 'cygpath -w' : 'echo'} "$path"'
        .run(showCommand: false, showMessages: false, runInShell: true)
        .output;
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
          mode: clearFirst ? FileMode.write : FileMode.append,
          flush: flush,
        ),
      );

  void copyTo(File file, {bool checked = false}) {
    if (!checked) {
      final type = FileSystemEntity.typeSync(path);
      switch (type) {
        case FileSystemEntityType.file:
          break;
        case FileSystemEntityType.notFound:
          throw FileSystemException('File not found', path);
        case FileSystemEntityType.directory:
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

  void writeln(
    String s, {
    bool clearFirst = false,
    bool flush = false,
  }) => _write(
    '$s${inMsys2 ? '\n' : Platform.lineTerminator}', // I guess we will want to use '\n' in MSYS2
    clearFirst: clearFirst,
    flush: flush,
  );

  void flush() => _write('', flush: true);

  /// A sink appending to this file, shared until it is closed.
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
    final sink = _sinks[key] = openWrite(mode: FileMode.append);
    sink.done.whenComplete(() => _sinks.remove(key));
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
  /// Links are copied as links, and absolute ones to something in this
  /// directory are changed to point to its copy. If [keepLinks] is false, links
  /// to something outside this directory are replaced by what they point to.
  void copyTo(
    Directory directory, {
    bool keepLinks = true,
    bool checked = false,
  }) {
    if (!checked) {
      final type = FileSystemEntity.typeSync(path);
      switch (type) {
        case FileSystemEntityType.directory:
          break;
        case FileSystemEntityType.notFound:
          throw FileSystemException('Directory not found', path);
        case FileSystemEntityType.file:
          throw FileSystemException('Is a file', path);
        default:
          throw _unsupported(type);
      }
    }
    if (directory.path.exists() && !directory.path.isDirectory()) {
      throw FileSystemException('Is not a directory', directory.path);
    }
    final root = resolveSymbolicLinksSync();
    bool isInside(String path) => path == root || isWithin(root, path);
    if (isInside(_resolve(directory.path))) {
      throw FileSystemException(
        'Cannot copy a directory into itself',
        directory.path,
      );
    }

    void copyLink(Link link, String newPath) {
      var target = link.targetSync();
      if (isAbsolute(target) && isWithin(path, target)) {
        target = absolute(directory.path, relative(target, from: path));
      }
      if (newPath.isLink() || newPath.isFile()) {
        newPath.delete();
      }
      Link(newPath).createSync(target);
    }

    void copy(Directory from, Directory to) {
      to.createSync(recursive: true);
      // By default, links are listed as what they point to.
      for (final entity in from.listSync(followLinks: false)) {
        final newPath = join(to.path, basename(entity.path));
        switch (entity) {
          case Directory():
            copy(entity, Directory(newPath));
          case Link()
              when !keepLinks &&
                  entity.path.exists() &&
                  !isInside(entity.resolveSymbolicLinksSync()):
            if (entity.path.isDirectory()) {
              copy(Directory(entity.path), Directory(newPath));
            } else {
              File(entity.path).copySync(newPath);
            }
          case Link():
            copyLink(entity, newPath);
          case File():
            entity.copySync(newPath);
        }
      }
    }

    copy(this, directory);
  }

  void clear() {
    for (final entity in listSync(followLinks: false)) {
      // [deleteSync] works on all [FileSystemEntity] types when [recursive] is true.
      entity.deleteSync(recursive: true);
    }
  }

  List<FileSystemEntity> find(String glob) {
    final type = FileSystemEntity.typeSync(path);
    if (type == FileSystemEntityType.notFound) {
      throw FileSystemException('Directory not found', path);
    } else if (type != FileSystemEntityType.directory) {
      throw FileSystemException('Is not a directory', path);
    }
    final g = Glob(glob);
    return [
      for (final e in listSync(recursive: true))
        if (g.matches(relative(e.path, from: path))) e,
    ];
  }
}
