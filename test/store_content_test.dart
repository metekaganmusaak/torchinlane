import 'dart:io';
import 'package:test/test.dart';
import 'package:image/image.dart' as img;
import 'package:torchinlane/src/project/flutter_project.dart';
import 'package:torchinlane/src/store/content.dart';
import 'package:torchinlane/src/store/listing.dart';
import 'package:torchinlane/src/store/release_notes.dart';
import 'package:torchinlane/src/store/service.dart';
import 'test_project.dart';

void main() {
  late FlutterProject project;
  late StoreContent content;
  setUp(() {
    project = createTestProject();
    content = StoreContent(project);
  });
  tearDown(() => project.root.deleteSync(recursive: true));
  test(
      'initialization separates native store locales and preserves authored text',
      () {
    content.initialize(['ios', 'android'], ['en', 'tr', 'fa', 'tl', 'pt-PT']);
    expect(content.locales('ios'), containsAll(['en-US', 'tr', 'pt-PT']));
    expect(content.locales('ios'), isNot(contains('fil')));
    expect(content.locales('android'),
        containsAll(['en-US', 'tr-TR', 'fil', 'fa']));
    content.write('ios', 'tr', {'name': 'Uygulama'});
    content.initialize(['ios'], ['tr']);
    expect(content.read('ios', 'tr')['name'], 'Uygulama');
  });
  test(
      'over-limit fields fail rather than silently truncate; Unicode counts code points',
      () {
    content.write('android', 'en-US', {'release_notes': '🔥' * 500});
    expect(content.validate(['android']), isEmpty);
    content.write('android', 'en-US', {'release_notes': '🔥' * 501});
    expect(content.validate(['android']).single, contains('501/500'));
    expect(
        () => content
            .exportTo(Directory('${project.root.path}/output'), ['android']),
        throwsStateError);
  });
  test('Apple keywords enforce UTF-8 byte limits', () {
    content.write('ios', 'en-US', {'keywords': 'ş' * 60});
    expect(content.validate(['ios']).single, contains('120/100 UTF-8 bytes'));
  });
  test('export skips blanks and separates notes from listing text', () {
    content.write('android', 'en-US', {
      'title': 'New app',
      'full_description': '',
      'release_notes': 'Fixed a bug.'
    });
    final out = Directory('${project.root.path}/export');
    content.exportTo(out, ['android'], versionCode: '42');
    expect(
        File('${out.path}/android/metadata/en-US/title.txt').readAsStringSync(),
        'New app');
    expect(
        File('${out.path}/android/metadata/en-US/full_description.txt')
            .existsSync(),
        isFalse);
    expect(
        File('${out.path}/android/metadata/en-US/changelogs/42.txt')
            .readAsStringSync(),
        'Fixed a bug.');
  });
  test('scoped uploads validate/export only selected content', () {
    content.write(
        'android', 'en-US', {'title': 'x' * 40, 'release_notes': 'Short note'});
    expect(content.validate(['android'], scope: 'notes'), isEmpty);
    final out = Directory('${project.root.path}/notes');
    content.exportTo(out, ['android'], scope: 'notes', versionCode: '42');
    expect(File('${out.path}/android/metadata/en-US/title.txt').existsSync(),
        isFalse);
  });
  test(
      'image validation rejects wrong dimensions/transparency and preserves upload order',
      () {
    final dir = content.images('android', 'en-US', 'featureGraphic')
      ..createSync(recursive: true);
    final wrong = File('${dir.path}/wrong.png')
      ..writeAsBytesSync(img.encodePng(img.Image(width: 512, height: 512)));
    expect(content.validate(['android']).single, contains('1024x500'));
    wrong.deleteSync();
    final valid = img.Image(width: 1024, height: 500);
    File('${dir.path}/01.png').writeAsBytesSync(img.encodePng(valid));
    expect(content.validate(['android']), isEmpty);
    final out = Directory('${project.root.path}/images');
    content.exportTo(out, ['android'], scope: 'images');
    expect(
        File('${out.path}/android/metadata/en-US/images/featureGraphic.png')
            .existsSync(),
        isTrue);
    final transparent = img.Image(width: 1024, height: 500, numChannels: 4);
    expect(
        StoreContent.validateImage(
            File('${dir.path}/alpha.png')
              ..writeAsBytesSync(img.encodePng(transparent)),
            'android',
            'featureGraphic'),
        contains('transparent'));
  });
  test(
      'explicit skip notes ignores over-limit notes while exporting other content',
      () {
    content.write(
        'android', 'en-US', {'title': 'App', 'release_notes': 'x' * 501});
    expect(content.validate(['android'], skipNotes: true), isEmpty);
    final out = Directory('${project.root.path}/skipped-notes');
    content.exportTo(out, ['android'], skipNotes: true);
    expect(File('${out.path}/android/metadata/en-US/title.txt').existsSync(),
        isTrue);
    expect(
        File('${out.path}/android/metadata/en-US/changelogs/default.txt')
            .existsSync(),
        isFalse);
  });
  test('path traversal and symlink assets cannot access credentials', () {
    expect(() => content.safeAsset('../torchinlane.yaml'), throwsArgumentError);
    expect(() => content.file('ios', '../../key'), throwsArgumentError);
    final dir = content.images('android', 'en-US', 'phoneScreenshots')
      ..createSync(recursive: true);
    if (!Platform.isWindows) {
      Link('${dir.path}/secret.png')
          .createSync(project.torchinlaneConfigFile.path);
      expect(
          () => content
              .safeAsset('android/images/en-US/phoneScreenshots/secret.png'),
          throwsArgumentError);
    }
  });
  test(
      'dry-run validates without spawning Fastlane; Google notes need explicit version',
      () async {
    content.write('android', 'en-US', {'release_notes': 'Fixes'});
    final logs = <String>[];
    final service = StoreService(project, log: logs.add);
    await expectLater(
        service.push(['android'], dryRun: true), throwsArgumentError);
    expect(await service.push(['android'], dryRun: true, versionCode: '42'), 0);
    expect(logs.last, contains('no store request'));
  });

  test('listing fans one text per language out to every store locale', () {
    final listing = StoreListing(content);
    listing.directory.createSync(recursive: true);
    File('${listing.directory.path}/en.json').writeAsStringSync(
        '{"name": "App", "description": "Notes.", "keywords": "notes,lock", "privacy_url": "https://example.com/p", "screenshots": ["One"]}');
    File('${listing.directory.path}/zh-Hant.json')
        .writeAsStringSync('{"name": "應用", "description": "筆記。"}');
    content.write('android', 'zh-TW', {'release_notes': 'Kept'});
    final counts = listing.generate(['ios', 'android']);
    expect(counts, {'ios': 5, 'android': 9});
    expect(content.read('ios', 'en-GB')['keywords'], 'notes,lock');
    expect(content.read('android', 'en-IN')['full_description'], 'Notes.');
    expect(
        content.read('ios', 'zh-Hant')['privacy_url'], 'https://example.com/p');
    expect(content.read('android', 'zh-HK')['title'], '應用');
    expect(content.read('android', 'zh-TW')['release_notes'], 'Kept');
    expect(content.locales('ios'), isNot(contains('de-DE')));
    File('${listing.directory.path}/fr.json')
        .writeAsStringSync('{"screenshots": ["Un"]}');
    listing.generate(['ios']);
    expect(content.locales('ios'), isNot(contains('fr-FR')),
        reason: 'shared URLs alone do not create a locale');
    File('${listing.directory.path}/de.json')
        .writeAsStringSync('{"name": "${'x' * 31}"}');
    expect(() => listing.generate(['ios']), throwsStateError);
    expect(content.locales('ios'), isNot(contains('de-DE')));
  });
  test('generate gives every locale its language notes and drops stale ones',
      () {
    final listing = StoreListing(content);
    listing.directory.createSync(recursive: true);
    for (final language in ['en', 'de']) {
      File('${listing.directory.path}/$language.json')
          .writeAsStringSync('{"name": "App", "description": "Notes."}');
    }
    final changelogs = Directory('${project.root.path}/changelogs');
    File('${changelogs.path}/en/1.2.0+42.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('- ✨ New\n- 🛡️ Safe\n');
    expect(listingReleaseNotes(changelogs, 'de', '1.2.0+42', ['en']), isNull);
    content.write('ios', 'de-DE', {'release_notes': 'Old'});
    final notes =
        listingReleaseNotes(changelogs, 'en', '1.2.0+42', listing.languages())!;
    expect(notes, {'en': '- ✨ New\n- 🛡️ Safe'});
    listing.generate(['ios', 'android'], releaseNotes: notes);
    expect(content.read('ios', 'en-GB')['release_notes'], '- New\n- Safe',
        reason: 'Apple rejects emoji in What\'s New');
    expect(content.read('android', 'en-IN')['release_notes'],
        '- ✨ New\n- 🛡️ Safe');
    expect(content.validate(['ios'], scope: 'notes'), isEmpty);
    // Emoji typed into Apple notes are dropped on upload, not rejected.
    content.write('ios', 'en-US', {'release_notes': '- 🌍 Hi'});
    expect(content.validate(['ios'], scope: 'notes'), isEmpty);
    final staged = Directory.systemTemp.createTempSync('torchinlane-notes-');
    addTearDown(() => staged.deleteSync(recursive: true));
    content.exportTo(staged, ['ios'], scope: 'notes');
    expect(
        File('${staged.path}/ios/metadata/en-US/release_notes.txt')
            .readAsStringSync(),
        '- Hi');
    expect(content.read('ios', 'de-DE').containsKey('release_notes'), isFalse);
    expect(() => listing.generate(['android'], releaseNotes: {'en': 'x' * 501}),
        throwsStateError);
  });
  test('release note check catches folders sharing a store locale', () {
    final changelogs = Directory('${project.root.path}/notes');
    void note(String folder, String file, String text) =>
        File('${changelogs.path}/$folder/$file')
          ..createSync(recursive: true)
          ..writeAsStringSync(text);
    note('pt-BR', '1.2.0+42.txt', '- Novo');
    note('fil', '1.2.0+42.txt', '- Bago');
    expect(
        releaseNoteErrors(changelogs, '1.2.0+42', ['ios', 'android']), isEmpty);
    note('es', 'release_notes.txt', 'Ignored: not this version');
    note('pt', '1.2.0.txt', 'Antigo');
    note('tl', '1.2.0.txt', 'x' * 501);
    final errors =
        releaseNoteErrors(changelogs, '1.2.0+42', ['ios', 'android']);
    expect(errors, contains(contains('changelogs/pt and changelogs/pt-BR')));
    expect(errors, contains(contains('changelogs/fil and changelogs/tl')));
    expect(errors, contains('changelogs/tl: 501/500 characters for android'));
  });
  test('rendered screenshots serve every locale of their language', () {
    final rendered =
        Directory('${content.directory.path}/screenshots/es/iphone')
          ..createSync(recursive: true);
    File('${rendered.path}/01.jpg')
        .writeAsBytesSync(img.encodeJpg(img.Image(width: 1320, height: 2868)));
    File('${rendered.path}/.DS_Store').writeAsStringSync('');
    expect(content.imageLocales('ios'), ['es-ES', 'es-MX']);
    expect(content.imageFiles('ios', 'es-MX', 'iphone'), hasLength(1));
    expect(content.validate(['ios'], scope: 'images'), isEmpty);
    final own = content.images('ios', 'es-ES', 'iphone')
      ..createSync(recursive: true);
    expect(content.imageFiles('ios', 'es-ES', 'iphone'), isEmpty,
        reason: 'an own folder overrides rendered images');
    own.deleteSync();
    final out = Directory('${project.root.path}/rendered');
    content.exportTo(out, ['ios'], scope: 'images');
    expect(
        File('${out.path}/ios/screenshots/es-MX/000_iphone_01.jpg')
            .existsSync(),
        isTrue);
    File('${rendered.path}/02.jpg')
        .writeAsBytesSync(img.encodeJpg(img.Image(width: 1080, height: 1920)));
    expect(content.validate(['ios'], scope: 'images'), hasLength(2));
  });
}
