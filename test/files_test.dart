import 'dart:io';

import 'package:dart_mutant/src/io/files.dart';
import 'package:test/test.dart';

import 'support/package_fixture.dart';

void main() {
  late PackageFixture package;

  setUp(() => package = PackageFixture());

  tearDown(() => package.delete());

  test('existsExact compares the spelling, also where the file system does '
      'not', () {
    package.write('lib/pricing/Discount.dart', '');
    expect(existsExact(package.path, 'lib/pricing/Discount.dart'), isTrue);
    expect(existsExact(package.path, 'lib/pricing/discount.dart'), isFalse);
    expect(existsExact(package.path, 'lib/Pricing/Discount.dart'), isFalse);
    expect(existsExact(package.path, 'lib/pricing'), isFalse);
    expect(existsExact(package.path, 'lib/none/a.dart'), isFalse);
  });

  test('readText keeps a byte order mark and survives bytes that are not '
      'UTF-8', () {
    package.file('a.txt').writeAsBytesSync([0xEF, 0xBB, 0xBF, 0x61]);
    package.file('b.txt').writeAsBytesSync([0x61, 0xFF]);
    expect(readText('${package.path}/a.txt'), '\uFEFFa');
    expect(readText('${package.path}/b.txt'), 'a\uFFFD');
    expect(hasByteOrderMark([0xEF, 0xBB]), isFalse);
  });

  test('dartFilesMatching: Dart files that are no tests, outside the '
      'directories of the tools', () {
    for (final path in [
      'lib/a.dart',
      'lib/a_test.dart',
      'lib/src/b.dart',
      'lib/src/notes.txt',
      'lib/.hidden/c.dart',
      'build/lib/d.dart',
      'test/a_test.dart',
      'bin/tool.dart',
    ]) {
      package.write(path, '');
    }
    expect(dartFilesMatching(package.path, 'lib/**.dart'), [
      'lib/a.dart',
      'lib/src/b.dart',
    ]);
    expect(dartFilesMatching(package.path, 'lib/*.dart'), ['lib/a.dart']);
    expect(dartFilesMatching(package.path, '**.dart'), [
      'bin/tool.dart',
      'lib/a.dart',
      'lib/src/b.dart',
    ]);
    expect(dartFilesMatching(package.path, '{bin,lib/src}/*.dart'), [
      'bin/tool.dart',
      'lib/src/b.dart',
    ]);
    expect(dartFilesMatching(package.path, 'lib/x*.dart'), isEmpty);
    expect(
      dartFilesMatching('${package.path}${Platform.pathSeparator}none', '**'),
      isEmpty,
    );
  });

  group('linesOf', () {
    List<({String text, bool cut})> read(
      List<int> bytes, {
      int most = 100,
      int chunk = 4,
    }) {
      package.file('report').writeAsBytesSync(bytes);
      return linesOf(
        '${package.path}/report',
        most: most,
        chunk: chunk,
      ).toList();
    }

    test('every line of the file, whole, wherever a read of it ends', () {
      for (var chunk = 1; chunk <= 12; chunk++) {
        expect(read('one\n\nthree 3\nlast'.codeUnits, chunk: chunk), [
          (text: 'one', cut: false),
          (text: '', cut: false),
          (text: 'three 3', cut: false),
          (text: 'last', cut: false),
        ], reason: '$chunk');
      }
    });

    test('a file that ends with a line break has no line after it', () {
      expect(read('one\n'.codeUnits), [(text: 'one', cut: false)]);
      expect(read('one\n\n'.codeUnits), [
        (text: 'one', cut: false),
        (text: '', cut: false),
      ]);
      expect(read(const []), isEmpty);
    });

    test('of a line of more bytes than the most, the first of them are '
        'kept, and it says so', () {
      for (var chunk = 1; chunk <= 12; chunk++) {
        expect(
          read(
            '12345\n123456\n1234567890123\nab'.codeUnits,
            most: 5,
            chunk: chunk,
          ),
          [
            (text: '12345', cut: false),
            (text: '12345', cut: true),
            (text: '12345', cut: true),
            (text: 'ab', cut: false),
          ],
          reason: '$chunk',
        );
      }
      // Also the last line, which no line break ends.
      expect(read('ab\n123456'.codeUnits, most: 5), [
        (text: 'ab', cut: false),
        (text: '12345', cut: true),
      ]);
    });

    test('bytes that are not UTF-8, and a character the cut goes '
        'through, are no error', () {
      expect(read([0x61, 0xFF, 0x0A, 0x62]), [
        (text: 'a\uFFFD', cut: false),
        (text: 'b', cut: false),
      ]);
      // "é" is two bytes.
      expect(read([0x61, 0xC3, 0xA9, 0x0A], chunk: 2), [
        (text: 'aé', cut: false),
      ]);
      expect(read([0x61, 0xC3, 0xA9, 0x0A], most: 2), [
        (text: 'a\uFFFD', cut: true),
      ]);
    });

    test('a file that is not there has no lines; one that is there and '
        'cannot be opened is an error', () {
      expect(linesOf('${package.path}/none', most: 5), isEmpty);
      // A directory is there, and is no file to open.
      expect(
        () => linesOf(package.path, most: 5).toList(),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('nothing of the file is read before the first line is asked '
        'for', () {
      final file = package.file('report')..writeAsStringSync('one\ntwo\n');
      final lines = linesOf(file.path, most: 5, chunk: 4).iterator;
      file.writeAsStringSync('uno\ndos\n');
      expect(lines.moveNext(), isTrue);
      expect(lines.current.text, 'uno');
      // To the end, which closes the file.
      expect(lines.moveNext(), isTrue);
      expect(lines.moveNext(), isFalse);
    });
  });
}
