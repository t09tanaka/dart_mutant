import 'dart:io';

import 'package:dart_mutant/src/commands/flutter_batch.dart';
import 'package:dart_mutant/src/driver.dart';

/// Prints what `suitesIn` says of the report at the path given: how many
/// wrappers, how many of them passed, and whether the run is done. A
/// process of its own, so that a test can give it less memory than the
/// report is long (test/commands/big_report_test.dart).
void main(List<String> arguments) {
  final (:suites, :done) = suitesIn(arguments.single);
  final passed = suites.values.where(
    (suite) => suite.outcome == Outcome.passed,
  );
  stdout.writeln('${suites.length} ${passed.length} $done');
}
