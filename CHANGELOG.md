## 2.0.0

Breaking changes

- Require Dart 3.14.
- `evaluate()` expands only `~`, `$NAME` and `${NAME}`, and no longer runs
  commands in the string.
- `moveTo()` fails instead of merging into a directory that is not empty.
- Relative paths given to `cd()` and `at` are relative to the surrounding `cd()`.
- `copyTo()` replaces links in the destination directory instead of writing
  through them.
- `ask()` applies `check` to `options` too, and tells when an answer is invalid.
- `pwd` and `home` are no longer cached.

Fixes

- `copyTo()` with `keepLinks: false` ends for cyclic links, and refuses to copy
  a directory into itself through a link.
- `copyTo()` keeps links to the copied directory itself, and those that leave
  the directory and come back.
- `async`: an error that has been handled no longer ends the program.
- `run()` no longer shows an additional empty line.
- `running()` waits for slow consumers, and accepts the same one for stdout and
  stderr.
- `AnsiSpinner` writes nothing without a terminal or if it is not started.
- On Windows, names of environment variables are case-insensitive, and the
  system encoding is used exactly for commands run by `cmd.exe`.

## 1.0.0

- Initial version.
