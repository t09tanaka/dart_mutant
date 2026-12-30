import 'dart:convert';
import 'dart:math';

import 'driver.dart';
import 'json.dart';
import 'mutation_run.dart';
import 'schemata.dart';

/// How many mutants of a file of a Flutter package there have to be to run
/// for them to be built into the file. With fewer, each gets a start of
/// `flutter test` of its own from the beginning: the one start for all of
/// them, with the tests without a mutant first and last, costs about as
/// much as three starts, and every mutant that is not killed there costs
/// its own start on top.
const mutantsToBatch = 8;

/// How many mutants a working copy has to have to do before another one is
/// used as well: in every copy the test runner is started once more, and
/// compiles the tests anew, which takes about as long as this many mutants.
const mutantsPerStart = 10;

/// In how many working copies the [mutants] that are built into a file of
/// a Flutter package are run, with [jobs] of them at hand: one for every
/// [mutantsPerStart] mutants, and no more than there are.
int startsFor({required int mutants, required int jobs}) =>
    min(jobs, (mutants / mutantsPerStart).ceil());

/// Where the wrappers of a file are written, with the report of the test
/// runner and what the wrappers write down: a directory of the tool in the
/// working copy, relative to it. A wrapper is the test file of one mutant:
/// it puts the mutant to work and calls the `main` of the test file.
///
/// Not next to the tests: code that lists the files of the package (a tool
/// that looks for test files, and its tests) would find more files there
/// than a start of the test runner of its own shows it.
const wrapperDirectory = '.dart_tool/dart_mutant_flutter';

/// The path of the wrapper of the position [position] of a plan
/// ([planOf]), relative to the working copy.
String wrapperPathOf(int position) =>
    '$wrapperDirectory/wrapper_${position}_test.dart';

final _wrapperPath = RegExp(r'[/\\]wrapper_(\d+)_test\.dart$');

/// The position of the wrapper at [path], as the test runner names it, or
/// `null` when it is none.
int? positionOf(String path) {
  final match = _wrapperPath.firstMatch(path);
  return match == null ? null : int.parse(match.group(1)!);
}

/// What may follow `flutter test` in a test command for the mutants of a
/// file to be run by one start of it: what says how the package is built,
/// and nothing that says which tests are run, how many at a time, or how
/// they are reported.
bool _kept(String option) =>
    option == '--no-pub' ||
    option == '--pub' ||
    option.startsWith('--dart-define=') ||
    option.startsWith('--dart-define-from-file=');

/// [command] when it runs the test files of a Flutter package and can run
/// the wrappers of many mutants in one start: `flutter test`, after any
/// prefix (`fvm flutter test`), followed by nothing but `--no-pub`, `--pub`
/// and `--dart-define`s. `null` for a command of another form (`dart test`,
/// `flutter test --platform chrome`): each mutant gets a start of its own.
List<String>? flutterOf(List<String> command) {
  final at = _flutterTestAt(command);
  return at != null && command.skip(at + 2).every(_kept) ? command : null;
}

/// Where `flutter` is followed by `test` in [command], or `null`.
int? _flutterTestAt(List<String> command) {
  for (final (index, word) in command.indexed.skip(1)) {
    final program = command[index - 1].split(RegExp(r'[/\\]')).last;
    if ((program == 'flutter' || program == 'flutter.bat') && word == 'test') {
      return index - 1;
    }
  }
  return null;
}

/// True when [command] is a `flutter test` of any form (`fvm flutter
/// test`, `flutter test --platform chrome`): what starts the tests of a
/// Flutter package, and no Dart program (`dartOf` would read `flutter` as
/// one when the command ends in `test`).
bool isFlutterTest(List<String> command) => _flutterTestAt(command) != null;

/// The one start of the test runner for the wrappers [wrappers]: one test
/// file at a time (two would share the files of the package), every test
/// of each (no `--fail-fast`: the first failing test of one mutant would
/// end the run for all of them; the wrapper of a mutant leaves out its own
/// tests after one that failed, see [wrapperSource]), a test with the time
/// it has in a start of its own ([perTestTimeoutSeconds]), and the report
/// of the test runner in the file [report] as well, which is the one that
/// is read: nothing a test prints gets into it.
List<String> batchCommand(
  List<String> command, {
  required String report,
  required List<String> wrappers,
}) => [
  ...command,
  '--concurrency=1',
  '--timeout',
  '${perTestTimeoutSeconds}s',
  '--reporter',
  'json',
  '--file-reporter',
  'json:$report',
  ...wrappers,
];

/// `package:flutter_test/flutter_test.dart` when the package with the
/// package configuration [packageConfig] has `flutter_test`, with which a
/// wrapper declares what it runs before the tests; else `null`.
String? flutterTestLibraryOf(String? packageConfig) {
  if (packageConfig == null) {
    return null;
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(packageConfig);
  } on FormatException {
    return null;
  }
  final packages = asObject(decoded)?['packages'];
  return packages is List &&
          packages.any(
            (package) => asObject(package)?['name'] == 'flutter_test',
          )
      ? 'package:flutter_test/flutter_test.dart'
      : null;
}

/// The name of the file with which a package says how its tests are
/// started: `flutter test` calls `testExecutable` of the one that is
/// nearest to a test file, from its directory up to the package.
const testConfigName = 'flutter_test_config.dart';

/// Which [testConfigName] a wrapper of the test file [test] (relative to
/// the package, with `/`) has to call, and why it cannot be run by wrappers
/// when that is so. [exists] says whether a file of the package is there.
///
/// A wrapper is in [wrapperDirectory], so `flutter test` finds no
/// [testConfigName] for it but the one at the top of the package. The one
/// nearest to the test file is the one a start of its own uses:
///
/// - none: nothing to call;
/// - the one at the top of the package: `flutter test` calls it for the
///   wrapper as well;
/// - one below the top, and none at the top: the wrapper calls it
///   ([config]), as `flutter test` does;
/// - one below the top, and one at the top: `flutter test` would call the
///   one at the top for the wrapper, and only the other for the test file.
///   That is an [obstacle].
({String? config, String? obstacle}) testConfigOf(
  String test, {
  required bool Function(String path) exists,
}) {
  // The directories of the test file below the top of the package, the
  // nearest first. A list of a length, not a loop that goes up: a mutant of
  // such a loop does not end.
  final directories = test.split('/')..removeLast();
  final nearest = [
    for (final (index, _) in directories.indexed)
      '${directories.take(directories.length - index).join('/')}/'
          '$testConfigName',
  ].where(exists).firstOrNull;
  if (nearest == null) {
    return (config: null, obstacle: null);
  }
  return exists(testConfigName)
      ? (
          config: null,
          obstacle:
              'has a test ($test) with a $testConfigName of its own '
              '($nearest) and one at the top of the package',
        )
      : (config: nearest, obstacle: null);
}

/// Why the test files [tests] (path → source) of a file of a Flutter
/// package cannot be run by wrappers, or `null` when they can.
///
/// - There has to be one test file: `flutter test` runs the test files of
///   one start at the same time, each in a process of its own, and the
///   wrappers are run one after the other.
/// - What [driverObstacle] says of it, but for a `main` that is `async`:
///   the test runner waits for the `main` of a wrapper, which returns what
///   the `main` of the test file returns.
/// - What [testConfigOf] says of it.
String? wrapperObstacle(
  Map<String, String> tests, {
  required bool Function(String path) exists,
}) {
  if (tests.length > 1) {
    return 'has more than one test file, which a start of the test runner '
        'runs at the same time';
  }
  if (tests.isEmpty) {
    return null;
  }
  final MapEntry(key: path, value: source) = tests.entries.single;
  final obstacle = driverObstacle(source, asyncMain: true);
  return obstacle != null
      ? 'has a test ($path) that $obstacle'
      : testConfigOf(path, exists: exists).obstacle;
}

/// The test file of the mutant [id] ([noMutant] for none) of [target] (as
/// the wrapper imports it): it puts the mutant to work and calls the `main`
/// of [test] (as the wrapper imports it), through `testExecutable` of
/// [config] when the test file has one (see [testConfigOf]). The test
/// runner runs it as it runs any test file: `flutter test` gives every test
/// file **a process of its own**, so the mutant is at work in the whole
/// process, from before the first line of the tests, and two mutants share
/// nothing that two starts of the test runner do not share.
///
/// **After the first test of a mutant that failed for good, its other tests
/// are left out**: that is all there is to know about the mutant, and a
/// start per mutant has `--fail-fast`. With a mutant that makes most tests
/// run out of time, the rest would take their number times
/// [perTestTimeoutSeconds]. The test runner still goes through them, so
/// each is left out where it would run: the declarer that `package:test_api`
/// has in the zone of `main`, with which `test`, `group`, `setUp` and the
/// others declare what they are given, is replaced by one that gives it the
/// same with a look at the test before in front. When that has failed, a
/// test does not run, nor its `setUp`s and `tearDown`s, nor the `setUpAll`
/// and `tearDownAll` of a group of which nothing has run. The `tearDownAll`
/// of a group of which something has run is run. A test that fails and is
/// tried again (`retry`) is the same test, and has not failed for good.
/// (What a [testConfigName] at the top of the package declares is not left
/// out: `flutter test` calls that one, around the `main` of the wrapper.)
///
/// A test that is left out says so ([leftOut]), so that the report is not
/// read as if it had passed ([suitesOf]). Without a mutant nothing is
/// left out: such a wrapper shows that the tests pass, and has none of
/// this. The declarer is no part of an API: with a version in which it is
/// gone the wrapper of a mutant does not compile, and the mutant gets a
/// start of its own.
///
/// What two mutants do share is the files of the package: the wrappers of a
/// file are run in one working copy, one after the other. A test that
/// failed can leave a file there, and so can a `tearDownAll` after it, which
/// a start per mutant does not run (it ends with the test). So before its
/// tests run (in a `setUpAll`, which runs before any other), a wrapper
/// compares what is in the working copy [root] with what was there when
/// the first wrapper ran (the file `tree` in [state], both absolute): the
/// names of its directories, and the names, the sizes and the times of its
/// files, without `.dart_tool` and `build`. When that is not the same, the wrapper
/// fails there, no test of it is run, and the mutant gets a start of its
/// own. The first wrapper, which has no mutant, compares it once more when
/// its tests have run: tests that pass and leave something are no tests to
/// run many mutants in a row with. (A later wrapper without a mutant runs
/// its tests whatever it finds: it shows that the tests still pass.)
///
/// [testLibrary] is what declares `setUpAll` in the package.
String wrapperSource({
  required String testLibrary,
  required String target,
  required String test,
  required int id,
  required String root,
  required String state,
  String? config,
}) {
  final mutant = id != noMutant;
  final start = config == null
      ? '(tests.main as dynamic)()'
      : 'config.testExecutable(tests.main)';
  return '''
// Written by dart_mutant for one run, and removed with it.
${mutant ? "import 'dart:async';\n" : ''}import 'dart:io';

import ${dartString(testLibrary)};
${mutant ? _declarerImports : ''}
import ${dartString(target)} as target;
import ${dartString(test)} as tests;
${config == null ? '' : 'import ${dartString(config)} as config;\n'}
const _root = ${dartString(root)};
const _state = ${dartString(state)};

String _tree() {
  final lines = <String>[];
  for (final entity in Directory(
    _root,
  ).listSync(recursive: true, followLinks: false)) {
    final path = entity.path.substring(_root.length);
    if (RegExp(r'^[/\\\\](\\.dart_tool|build)(\$|[/\\\\])').hasMatch(path)) {
      continue;
    }
    if (entity is File) {
      final stat = entity.statSync();
      lines.add('\$path \${stat.size} \${stat.modified.microsecondsSinceEpoch}');
    } else if (entity is Link) {
      lines.add('\$path -> \${entity.targetSync()}');
    } else {
      lines.add(path);
    }
  }
  return (lines..sort()).join('\\n');
}

var _first = false;

Object? main() {
  target.$switchName = $id;
  setUpAll(() {
    final first = File('\$_state/tree');
    if (!first.existsSync()) {
      first.writeAsStringSync(_tree(), flush: true);
      _first = true;
    }${!mutant ? '' : """ else if (first.readAsStringSync() != _tree()) {
      throw StateError('dart_mutant: $leftBefore');
    }"""}
  });
  tearDownAll(() {
    if (_first && File('\$_state/tree').readAsStringSync() != _tree()) {
      throw StateError('dart_mutant: $leftByTests');
    }
  });
  return ${mutant ? '''
runZoned<Object?>(
    () => $start,
    zoneValues: {#test.declarer: _StopsAfterFailure(Declarer.current!)},
  )''' : start};
}
${mutant ? _stopsAfterFailure : ''}''';
}

const _declarerImports = '''
import 'package:test_api/src/backend/declarer.dart';
import 'package:test_api/src/backend/invoker.dart';
import 'package:test_api/src/backend/live_test.dart';
''';

/// The part of the wrapper of a mutant that leaves out what comes after a
/// test that failed ([wrapperSource]).
///
/// The declarer is called through `noSuchMethod`, with the arguments it was
/// given: what `test` and the others take is not the same in every version
/// of `package:test_api`. Nothing in it needs a later version of the
/// language than null safety does: a wrapper has the version of the package,
/// and one that does not compile costs its mutant a start of its own.
///
/// `_after` asks at the start of whatever runs how the test or the hook
/// before it ended, and not a test how it went at its end: a test can still
/// fail in the `tearDown`s, and be tried again after them.
const _stopsAfterFailure =
    '''

/// The test, or the `setUpAll` or `tearDownAll`, that ran last: from the
/// first that failed on, that one.
LiveTest? _last;

/// Whether what runs now comes after a test that failed.
bool _after() {
  final now = Invoker.current!.liveTest;
  final last = _last;
  if (last != null && !identical(last, now) && last.state.result.isFailing) {
    return true;
  }
  _last = now;
  return false;
}

class _StopsAfterFailure implements Declarer {
  _StopsAfterFailure(this._declarer, [this._parent]);

  final Declarer _declarer;
  final _StopsAfterFailure? _parent;

  /// Whether a test or a hook of this group has run, or of one in it.
  var _begun = false;

  Object? _run(Function body) {
    for (_StopsAfterFailure? at = this; at != null; at = at._parent) {
      at._begun = true;
    }
    return body();
  }

  @override
  Object? noSuchMethod(Invocation call) {
    final name = call.memberName;
    if (name == #test) {
      return _declare(_declarer.test, call, _testOf);
    } else if (name == #group) {
      return _declare(_declarer.group, call, _groupOf);
    } else if (name == #setUp) {
      return _declare(_declarer.setUp, call, _unlessAfter);
    } else if (name == #tearDown) {
      return _declare(_declarer.tearDown, call, _unlessAfter);
    } else if (name == #setUpAll) {
      return _declare(_declarer.setUpAll, call, _unlessAfter);
    } else if (name == #tearDownAll) {
      return _declare(_declarer.tearDownAll, call, _unlessNotBegun);
    }
    return super.noSuchMethod(call);
  }

  /// What is declared is the last argument without a name.
  Object? _declare(
    Function declare,
    Invocation call,
    Object? Function() Function(Function body) wrap,
  ) {
    final arguments = call.positionalArguments.toList();
    arguments.add(wrap(arguments.removeLast() as Function));
    return Function.apply(declare, arguments, call.namedArguments);
  }

  Object? Function() _testOf(Function body) => () {
    if (_after()) {
      Invoker.current!.skip('$leftOut');
      return null;
    }
    return _run(body);
  };

  Object? Function() _groupOf(Function body) =>
      () => runZoned<Object?>(
        () => body(),
        zoneValues: {
          #test.declarer: _StopsAfterFailure(Declarer.current!, this),
        },
      );

  Object? Function() _unlessNotBegun(Function body) =>
      () => _after() && !_begun ? null : body();

  Object? Function() _unlessAfter(Function body) =>
      () => _after() ? null : _run(body);
}
''';

/// What a wrapper says when it does not run its tests.
const leftBefore =
    'the tests before these left or changed a file in the working copy';

/// What a test of the wrapper of a mutant says when it is left out.
const leftOut = 'dart_mutant: left out, a test before this one failed';

/// What a wrapper without a mutant says when its tests have run.
const leftByTests = 'the tests left or changed a file in the working copy';

/// What is known of one wrapper from the report of the test runner.
class SuiteRun {
  const SuiteRun({
    required this.outcome,
    required this.tests,
    required this.milliseconds,
    this.complete = true,
    this.dirty = false,
  });

  /// See [suitesOf].
  final Outcome outcome;

  /// How many tests of it ran to their end, without what the test runner
  /// adds (the loading of the file, `setUpAll`, `tearDownAll`) and without
  /// those that were left out ([leftOut]).
  final int tests;

  /// From the first event of the wrapper to the last.
  final int milliseconds;

  /// False for the wrapper the report ends with, when the report does not
  /// say that the run is done: nothing says that it ran to its end.
  final bool complete;

  /// True when the wrapper did not run its tests for what it found in the
  /// working copy ([leftBefore]).
  final bool dirty;
}

/// How many characters of what the tests of one wrapper printed and threw
/// are kept ([suitesOf]). A wrapper with more is unclear, and its mutant
/// gets a start of the test runner of its own.
const suiteTextLimit = 16 * 1024 * 1024;

/// The runner's own text for a test that ran out of time.
final _timedOut = RegExp(r'TimeoutException|Test timed out');

bool _isHook(String name) =>
    name.endsWith('(setUpAll)') || name.endsWith('(tearDownAll)');

/// What the report [report] of the test runner (`--file-reporter json`,
/// one event a line) says of every wrapper in it, by position
/// ([positionOf]), and whether it says that the run is done, and how
/// ([done] is `null` when it does not).
///
/// **A test failed** ([Outcome.failed]) when a test of the wrapper ended
/// with `failure` or `error`, and nothing about the wrapper is unclear.
/// **All tests passed** ([Outcome.passed]) when at least one test ended,
/// each with `success`, and nothing is unclear. Anything else is
/// [Outcome.undecided], and so is a wrapper about which something is
/// unclear:
///
/// - the file could not be loaded (it does not compile, its `main` threw);
/// - a `setUpAll` or `tearDownAll` did not end with `success` (one of them
///   is the wrapper's own check of the working copy);
/// - a test started and did not end;
/// - an error arrived for a test that had ended;
/// - an error is a test that ran out of time;
/// - a test was left out ([leftOut]) and none failed: the report gives such
///   a test the result `success`, and it is no test that passed;
/// - what the tests printed and threw has the form of a compiler error,
///   which a start of the test runner of its own is read as a mutant that
///   does not compile ([classifyRun]);
/// - what the tests printed and threw is longer than [suiteTextLimit], so
///   that the rest of it is not kept and not searched for that form.
///
/// A line that is no event (the report was cut off in the middle of one)
/// is left out, and so is an event of a suite that is no wrapper.
({Map<int, SuiteRun> suites, bool? done}) suitesOf(String report) =>
    suitesOfLines([
      for (final line in const LineSplitter().convert(report))
        (text: line, cut: false),
    ]);

/// How many bytes of a line of the report are read ([suitesOfLines]). An
/// event whose text is no longer than [suiteTextLimit] is never a longer
/// line, whatever its characters: a character is at most six bytes of
/// JSON (`\u0000`), and the rest of the event is far less than 4096.
const reportLineLimit = 6 * suiteTextLimit + 4096;

/// The test of a `print` or an `error` event, from the start of its line:
/// the test runner writes `testID` first, and `type` and `time` last.
final _testOfLine = RegExp(r'^\{"testID":(\d+),');

/// [suitesOf] for the lines of a report, which need not all be in memory
/// at a time: the report of a start with 190 wrappers can be several GB,
/// more than can be read as one text.
///
/// A line with `cut` is the start of a line that was too long to read
/// ([reportLineLimit]). It is not read as an event. Its text alone is
/// more than is kept of a wrapper, so the wrapper of its test is unclear,
/// as it would be had the line been read; when its start does not say
/// which test, every wrapper that has begun is. The time of the line,
/// which is at its end, is not known: such a line does not move the end
/// of its wrapper, and an error on it is not looked at.
({Map<int, SuiteRun> suites, bool? done}) suitesOfLines(
  Iterable<({String text, bool cut})> lines,
) {
  final position = <int, int>{};
  final suiteOf = <int, int>{};
  final names = <int, String>{};
  final real = <int, bool>{};
  final results = <int, String>{};
  final started = <int, int>{};
  final ended = <int, int>{};
  final unclear = <int>{};
  final dirty = <int>{};
  // The tests that were left out.
  final out = <int>{};
  // How many characters of each wrapper were searched for the form of
  // a compiler error, and in which it was found. The text itself is not
  // kept: 16 MB for each of 190 wrappers is more than there is.
  final searched = <int, int>{};
  final compile = <int>{};
  bool? done;
  int? last;

  for (final (text: line, :cut) in lines) {
    if (cut) {
      final test = _testOfLine.firstMatch(line)?[1];
      if (test == null) {
        unclear.addAll(started.keys);
      } else {
        // A number too long to be one is the test of no wrapper.
        final at = suiteOf[int.tryParse(test)];
        if (at != null) {
          unclear.add(at);
        }
      }
      continue;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      continue;
    }
    final event = asObject(decoded);
    final time = event?['time'];
    if (event == null || time is! int) {
      continue;
    }
    switch (event['type']) {
      case 'suite':
        final suite = asObject(event['suite']);
        final id = suite?['id'];
        final path = suite?['path'];
        final at = path is String ? positionOf(path) : null;
        if (id is int && at != null) {
          position[id] = at;
          started[at] = time;
          ended[at] = time;
          last = at;
        }
      case 'testStart':
        final test = asObject(event['test']);
        final id = test?['id'];
        final at = position[test?['suiteID']];
        final name = test?['name'];
        final groups = test?['groupIDs'];
        if (id is int && at != null && name is String) {
          suiteOf[id] = at;
          names[id] = name;
          // The loading of a file is a test of no group.
          real[id] = groups is List && groups.isNotEmpty && !_isHook(name);
          ended[at] = time;
        }
      case 'error' || 'print':
        final at = suiteOf[event['testID']];
        if (at != null) {
          ended[at] = time;
          // No more than the limit is searched: the tests of one wrapper
          // have given 4.9 GB. An event at a time finds what a search of
          // them all would: the form has no line break in it, and every
          // event ends with one.
          final before = searched[at] ?? 0;
          final more =
              '${event['error'] ?? event['message']}\n'
              '${event['stackTrace']}\n';
          if (before + more.length > suiteTextLimit) {
            unclear.add(at);
          } else {
            searched[at] = before + more.length;
            if (classifyRun(
                  // Of a start that failed, whatever its exit code.
                  exitCode: null,
                  output: more,
                  timedOut: false,
                ) ==
                compileError) {
              compile.add(at);
            }
          }
          if (event['type'] == 'error') {
            final error = '${event['error']}';
            if (results.containsKey(event['testID']) ||
                _timedOut.hasMatch(error)) {
              unclear.add(at);
            }
            if (error.contains(leftBefore)) {
              dirty.add(at);
            }
          } else if (event['messageType'] == 'skip' &&
              event['message'] == leftOut) {
            out.add(event['testID']! as int);
          }
        }
      case 'testDone':
        final id = event['testID'];
        final at = suiteOf[id];
        final result = event['result'];
        if (id is int && at != null && result is String) {
          results[id] = result;
          ended[at] = time;
        }
      case 'done':
        final success = event['success'];
        done = success is bool ? success : null;
    }
  }

  final suites = <int, SuiteRun>{};
  for (final at in started.keys) {
    final tests = [
      for (final MapEntry(key: id, value: suite) in suiteOf.entries)
        if (suite == at) id,
    ];
    final own = tests.where((id) => real[id]!).toList();
    final others = tests.where((id) => !real[id]!);
    final clear =
        !unclear.contains(at) &&
        tests.every(results.containsKey) &&
        others.every((id) => results[id] == 'success') &&
        own.isNotEmpty &&
        !compile.contains(at);
    final passed = own.every((id) => results[id] == 'success');
    suites[at] = SuiteRun(
      outcome: !clear || passed && own.any(out.contains)
          ? Outcome.undecided
          : passed
          ? Outcome.passed
          : Outcome.failed,
      tests: own
          .where((id) => results.containsKey(id) && !out.contains(id))
          .length,
      milliseconds: ended[at]! - started[at]!,
      complete: done != null || at != last,
      dirty: dirty.contains(at),
    );
  }
  return (suites: suites, done: done);
}

/// Whether a start of the test runner that ended by itself with [exitCode]
/// ended the way its report [done] and [suites] say ([suitesOf]) for
/// [wrappers] wrappers: the report says that the run is done, every wrapper
/// is in it, it ended with 0 when it says that all passed and with 1 when
/// not, and no test of a wrapper failed where it says that all passed. When
/// that is not so, nothing of the start is used.
bool attributable({
  required int exitCode,
  required bool? done,
  required Map<int, SuiteRun> suites,
  required int wrappers,
}) =>
    done != null &&
    suites.length == wrappers &&
    exitCode == (done ? 0 : 1) &&
    (done
        ? suites.values.every((suite) => suite.outcome != Outcome.failed)
        : suites.values.any((suite) => suite.outcome != Outcome.passed));

/// Whether nothing of a start can be used any more, as soon as its first
/// wrapper has ended, which has no mutant: `null` as long as the report
/// does not say that it ran to its end ([first] is what [suitesOf] says of
/// it, [SuiteRun.complete] once the next wrapper has begun); then true when
/// its tests did not pass (a test failed, or something about it is unclear,
/// as when its tests left or changed a file in the working copy). Such a
/// start is ended at once: the mutants after it would be run for nothing.
bool? hopeless(SuiteRun? first) =>
    first == null || !first.complete ? null : first.outcome != Outcome.passed;

/// What a line of the standard output of the test runner tells while it
/// runs (`--reporter json`), for how long it may go on only: `null` for a
/// line that is no event of a wrapper beginning (`suite`), of a test
/// starting or ending, or of the run being done; else the time of the event
/// (milliseconds since the start) and which it is. Nothing else is read
/// there: what is known of a mutant is read from the report in the file.
({int time, String type})? progressOf(String line) {
  if (!line.startsWith('{')) {
    return null;
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(line);
  } on FormatException {
    return null;
  }
  final event = asObject(decoded);
  final time = event?['time'];
  final type = event?['type'];
  return time is int &&
          type is String &&
          const {'suite', 'testStart', 'testDone', 'done'}.contains(type)
      ? (time: time, type: type)
      : null;
}

/// How long a start may go on without a test starting or ending, and from
/// when: fed with what [progressOf] says of every line, it is `null` until
/// the second wrapper begins, and then [limitOf] of what the tests of the
/// first one took (it has no mutant), plus what loading the first one took,
/// which is more than loading a later one takes.
class Quiet {
  Quiet(this.limitOf);

  final Duration Function(Duration tests) limitOf;

  var _suites = 0;
  int? _loaded;

  /// See [Quiet].
  Duration? limit;

  /// Takes the next event. Returns true when [limit] is known from now on.
  bool add(({int time, String type}) event) {
    if (event.type == 'suite') {
      _suites++;
      if (_suites == 2) {
        final loaded = _loaded ?? event.time;
        limit =
            limitOf(Duration(milliseconds: event.time - loaded)) +
            Duration(milliseconds: loaded);
        return true;
      }
    } else if (event.type == 'testDone') {
      // The first test of a wrapper is the loading of its file.
      _loaded ??= event.time;
    }
    return false;
  }
}
