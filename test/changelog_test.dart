import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:torchinlane/src/commands/changelog_command.dart';
import 'package:torchinlane/src/config/torchinlane_config.dart';
import 'package:torchinlane/src/project/flutter_project.dart';
import 'package:torchinlane/src/store/release_notes.dart';
import 'test_project.dart';

void main() {
  late FlutterProject project;
  late Directory changelogs;
  setUp(() {
    project = createTestProject();
    changelogs = Directory('${project.root.path}/changelogs');
  });
  tearDown(() => project.root.deleteSync(recursive: true));

  Future<int?> run(List<String> args) {
    final previous = Directory.current;
    Directory.current = project.root;
    return CommandRunner<int>('torchinlane', '')
        .also((r) => r.addCommand(ChangelogCommand()))
        .run(['changelog', ...args]).whenComplete(
            () => Directory.current = previous);
  }

  List<String> files() => changelogs.existsSync()
      ? (changelogs
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => p.relative(f.path, from: changelogs.path))
          .toList()
        ..sort())
      : [];

  test('init creates no changelog folders', () {
    expect(changelogs.existsSync(), isFalse);
    expect(
        TorchinlaneConfig.load(project.torchinlaneConfigFile)
            .changelogs
            .locales,
        ['en']);
  });

  test('notes are read for this version only; build bumps keep them', () {
    File('${changelogs.path}/en/1.2.0.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('Name');
    File('${changelogs.path}/en/release_notes.txt').writeAsStringSync('Old');
    File('${changelogs.path}/en/1.1.0.txt').writeAsStringSync('Older');
    expect(releaseNoteText(changelogs, 'en', '1.2.0+42'), 'Name');
    expect(releaseNoteText(changelogs, 'en', '1.2.0+43'), 'Name');
    File('${changelogs.path}/en/1.2.0+42.txt').writeAsStringSync('Exact');
    expect(releaseNoteText(changelogs, 'en', '1.2.0+42'), 'Exact');
    expect(releaseNoteText(changelogs, 'en', '1.3.0+44'), '');
    expect(releaseNoteText(changelogs, 'de', '1.2.0+42'), '');
  });

  test('`changelog new` creates files only for the chosen languages', () async {
    expect(await run(['languages', 'tr,de']), 0);
    expect(
        TorchinlaneConfig.load(project.torchinlaneConfigFile)
            .changelogs
            .locales,
        ['en', 'tr', 'de']);
    expect(await run(['new']), 0);
    expect(files(), ['de/1.2.0.txt', 'en/1.2.0.txt', 'tr/1.2.0.txt']);
    File('${changelogs.path}/tr/1.2.0.txt').writeAsStringSync('Yeni');
    expect(await run(['new']), 0);
    expect(File('${changelogs.path}/tr/1.2.0.txt').readAsStringSync(), 'Yeni',
        reason: 'existing notes are kept');
    expect(await run(['languages', 'klingon']), 1);
    expect(await run(['clear']), 0);
    expect(File('${changelogs.path}/tr/1.2.0.txt').readAsStringSync(), '');
  });

  test('createReleaseNoteFiles skips languages that already have notes', () {
    File('${changelogs.path}/en/1.2.0+42.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('Exact');
    final created =
        createReleaseNoteFiles(changelogs, ['en', 'fr'], '1.2.0+42');
    expect(created.map((f) => p.relative(f.path, from: changelogs.path)),
        ['fr/1.2.0.txt']);
  });
}

extension<T> on T {
  T also(void Function(T) action) {
    action(this);
    return this;
  }
}
