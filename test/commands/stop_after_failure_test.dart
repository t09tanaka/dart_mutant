@Tags(['process'])
@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:dart_mutant/src/commands/flutter_batch.dart';
import 'package:dart_mutant/src/driver.dart';
import 'package:dart_mutant/src/flutter_batch.dart';
import 'package:dart_mutant/src/schemata.dart';
import 'package:test/test.dart';

/// What the test files of the mutants ([wrapperSource]) do under the real
/// test runner when a test has failed. `dart test` runs them here: it reads
/// a test file as `flutter test` does, and needs no Flutter SDK
/// (test/commands/flutter_hazards_test.dart is the same with `flutter
/// test`).
///
/// The tests of the fixture write down every hook and every test that runs,
/// and what goes wrong in them depends on the mutant.
void main() {
  late Directory dir;
  late Map<int, SuiteRun> suites;
  late bool? done;
  late Map<int, List<String>> ran;

  /// The mutant of each test file, in the order they are run.
  const plan = [
    noMutant,
    _failsFirst,
    _passes,
    _passesWhenTriedAgain,
    _failsWhenTriedAgain,
    _waits,
    _setUpAllFails,
    _setUpFails,
    _failsLast,
    _failsBeforeItWaits,
    _failsInAnInnerGroup,
    noMutant,
    _failsAndLeavesAFile,
    _findsTheFile,
    noMutant,
  ];
  int at(int id) => plan.indexOf(id);

  setUpAll(() {
    dir = Directory(
      Directory.systemTemp
          .createTempSync('dart_mutant_stop_')
          .resolveSymbolicLinksSync(),
    );
    void write(String path, String content) => File('${dir.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
    // A test file has the language version of its package: nothing in it may
    // need a later one than null safety does.
    write('pubspec.yaml', '''
name: fixture
publish_to: none
environment:
  sdk: '>=2.19.0 <4.0.0'
dev_dependencies:
  test: any
''');
    write('lib/a.dart', 'int $switchName = $noMutant;\n');
    final log = '${dir.path}/.dart_tool/log';
    write('test/log.dart', _log.replaceAll('LOG', log));
    write('test/a_test.dart', _tests);
    write('test/$testConfigName', _config);
    // The packages are in the cache: this package depends on `test` too.
    final pubGet = Process.runSync(Platform.resolvedExecutable, [
      'pub',
      'get',
      '--offline',
    ], workingDirectory: dir.path);
    expect(pubGet.exitCode, 0, reason: '${pubGet.stdout}${pubGet.stderr}');

    final state = '${dir.path}/$wrapperDirectory';
    for (final (position, id) in plan.indexed) {
      write(
        wrapperPathOf(position),
        wrapperSource(
          testLibrary: 'package:test/test.dart',
          target: 'package:fixture/a.dart',
          test: '../../test/a_test.dart',
          config: '../../test/$testConfigName',
          id: id,
          root: dir.path,
          state: state,
        ),
      );
    }
    Process.runSync(Platform.resolvedExecutable, [
      'test',
      '--concurrency=1',
      '--timeout',
      '2s',
      '--file-reporter',
      'json:$state/report.json',
      for (final (position, _) in plan.indexed) wrapperPathOf(position),
    ], workingDirectory: dir.path);
    (:suites, :done) = suitesIn('$state/report.json');
    // The test files are run one after the other, and each begins with the
    // line of its own.
    ran = {};
    var position = -1;
    for (final line in File(log).readAsLinesSync()) {
      if (line.startsWith('mutant ')) {
        position = plan.indexOf(int.parse(line.substring(7)), position + 1);
        ran[position] = [];
      } else {
        ran[position]!.add(line);
      }
    }
  });

  tearDownAll(() => dir.deleteSync(recursive: true));

  /// Everything there is to run, in its order.
  const everything = [
    'setUpAll',
    ...['setUp', 'first', 'tearDown'],
    ...['setUp', 'again', 'tearDown'],
    'group setUpAll',
    ...['setUp', 'group setUp', 'waits', 'group tearDown', 'tearDown'],
    ...['setUp', 'group setUp', 'after', 'group tearDown', 'tearDown'],
    'group tearDownAll',
    ...['setUp', 'inner', 'tearDown'],
    'outer tearDownAll',
    'later setUpAll',
    ...['setUp', 'last', 'tearDown'],
    'later tearDownAll',
    'tearDownAll',
  ];

  test('the report is that of a run that ended by itself', () {
    expect(done, isFalse);
    expect(suites.keys, [for (final (position, _) in plan.indexed) position]);
  });

  test('without a mutant every test is run, wherever it is in the plan', () {
    for (final (position, id) in plan.indexed) {
      if (id == noMutant) {
        expect(ran[position], everything, reason: '$position');
        expect(suites[position]!.outcome, Outcome.passed);
        expect(suites[position]!.tests, 6);
      }
    }
  });

  test('a mutant that no test notices has every test run, and passes', () {
    expect(ran[at(_passes)], everything);
    expect(suites[at(_passes)]!.outcome, Outcome.passed);
    expect(suites[at(_passes)]!.tests, 6);
  });

  test('after the first test that fails no other test is run, with its '
      'setUp and tearDown, and no setUpAll or tearDownAll of a group that '
      'comes later', () {
    expect(ran[at(_failsFirst)], [
      'setUpAll',
      ...['setUp', 'first', 'tearDown'],
      'tearDownAll',
    ]);
    expect(suites[at(_failsFirst)]!.outcome, Outcome.failed);
    // Those that were left out are not counted.
    expect(suites[at(_failsFirst)]!.tests, 1);
  });

  test('a test that would run out of time after it is not waited for', () {
    expect(ran[at(_failsBeforeItWaits)], [
      'setUpAll',
      ...['setUp', 'first', 'tearDown'],
      'tearDownAll',
    ]);
    expect(suites[at(_failsBeforeItWaits)]!.outcome, Outcome.failed);
  });

  test('a test that fails in a group of a group: the tearDownAll of both '
      'is run', () {
    expect(ran[at(_failsInAnInnerGroup)], [
      ...everything.take(everything.indexOf('outer tearDownAll') + 1),
      'tearDownAll',
    ]);
    expect(suites[at(_failsInAnInnerGroup)]!.outcome, Outcome.failed);
  });

  test('the last test may be the one that fails', () {
    expect(ran[at(_failsLast)], everything);
    expect(suites[at(_failsLast)]!.outcome, Outcome.failed);
  });

  test('a test that fails and passes when it is tried again has not '
      'failed', () {
    final again = [...everything]..insertAll(4, ['setUp', 'again', 'tearDown']);
    expect(ran[at(_passesWhenTriedAgain)], again);
    expect(suites[at(_passesWhenTriedAgain)]!.outcome, Outcome.passed);
  });

  test('a test that fails each time it is tried has', () {
    expect(ran[at(_failsWhenTriedAgain)], [
      'setUpAll',
      ...['setUp', 'first', 'tearDown'],
      ...['setUp', 'again', 'tearDown'],
      ...['setUp', 'again', 'tearDown'],
      'tearDownAll',
    ]);
    expect(suites[at(_failsWhenTriedAgain)]!.outcome, Outcome.failed);
  });

  test('a test that runs out of time ends it as well, with the tearDownAll '
      'of the group it is in, and is as unclear as before', () {
    expect(ran[at(_waits)], [
      'setUpAll',
      ...['setUp', 'first', 'tearDown'],
      ...['setUp', 'again', 'tearDown'],
      'group setUpAll',
      ...['setUp', 'group setUp', 'waits', 'group tearDown', 'tearDown'],
      'group tearDownAll',
      'tearDownAll',
    ]);
    expect(suites[at(_waits)]!.outcome, Outcome.undecided);
  });

  test('so does a setUpAll that fails', () {
    expect(ran[at(_setUpAllFails)], [
      'setUpAll',
      ...['setUp', 'first', 'tearDown'],
      ...['setUp', 'again', 'tearDown'],
      'group setUpAll',
      'group tearDownAll',
      'tearDownAll',
    ]);
    expect(suites[at(_setUpAllFails)]!.outcome, Outcome.undecided);
  });

  test('a setUp that fails is its test failing', () {
    expect(ran[at(_setUpFails)], [
      'setUpAll',
      ...['setUp', 'tearDown'],
      'tearDownAll',
    ]);
    expect(suites[at(_setUpFails)]!.outcome, Outcome.failed);
  });

  test('a file that the test that failed left is still found by the next '
      'mutant, which runs no test', () {
    expect(suites[at(_failsAndLeavesAFile)]!.outcome, Outcome.failed);
    expect(suites[at(_failsAndLeavesAFile)]!.dirty, isFalse);
    // As for any setUpAll that fails.
    expect(ran[at(_findsTheFile)], ['tearDownAll']);
    expect(suites[at(_findsTheFile)]!.outcome, Outcome.undecided);
    expect(suites[at(_findsTheFile)]!.dirty, isTrue);
    expect(suites[plan.length - 1]!.outcome, Outcome.passed);
  });
}

const _failsFirst = 1;
const _passes = 2;
const _passesWhenTriedAgain = 3;
const _failsWhenTriedAgain = 4;
const _waits = 5;
const _setUpAllFails = 6;
const _setUpFails = 7;
const _failsLast = 8;
const _failsAndLeavesAFile = 9;
const _findsTheFile = 10;
const _failsBeforeItWaits = 11;
const _failsInAnInnerGroup = 12;

const _log = '''
import 'dart:io';

void note(String what) =>
    File('LOG').writeAsStringSync('\$what\\n', mode: FileMode.append);
''';

/// The hook that is declared here is one of the tests as well.
const _config =
    '''
import 'package:fixture/a.dart';
import 'package:test/test.dart';

import 'log.dart';

Future<void> testExecutable(dynamic Function() testMain) async {
  setUp(() {
    note('setUp');
    expect($switchName, isNot($_setUpFails));
  });
  await testMain();
}
''';

const _tests =
    '''
import 'dart:async';
import 'dart:io';

import 'package:fixture/a.dart';
import 'package:test/test.dart';

import 'log.dart';

Future<void> main() async {
  await Future<void>.value();
  final id = $switchName;
  var tried = 0;
  note('mutant \$id');
  setUpAll(() => note('setUpAll'));
  tearDown(() => note('tearDown'));
  tearDownAll(() => note('tearDownAll'));

  test('first', () {
    note('first');
    if (id == $_failsAndLeavesAFile) {
      File('left').createSync();
    }
    expect(
      [$_failsFirst, $_failsAndLeavesAFile, $_failsBeforeItWaits],
      isNot(contains(id)),
    );
  });

  test('again', retry: 1, () {
    note('again');
    tried++;
    expect(id, isNot($_failsWhenTriedAgain));
    expect(id == $_passesWhenTriedAgain && tried == 1, isFalse);
  });

  group('group', () {
    setUpAll(() {
      note('group setUpAll');
      expect(id, isNot($_setUpAllFails));
    });
    setUp(() => note('group setUp'));
    tearDown(() => note('group tearDown'));
    tearDownAll(() => note('group tearDownAll'));
    test('waits', () async {
      note('waits');
      if (id == $_waits || id == $_failsBeforeItWaits) {
        await Completer<void>().future;
      }
    });
    test('after', () => note('after'));
  });

  group('outer', () {
    tearDownAll(() => note('outer tearDownAll'));
    group('group', () {
      test('inner', () {
        note('inner');
        expect(id, isNot($_failsInAnInnerGroup));
      });
    });
  });

  group('later', () {
    setUpAll(() => note('later setUpAll'));
    tearDownAll(() => note('later tearDownAll'));
    test('last', () {
      note('last');
      expect(id, isNot($_failsLast));
    });
  });
}
''';
