import 'dart:io';

import 'package:path/path.dart' as p;

import '../changelog/locale_maps.dart';
import 'content.dart';

/// `1.2.0+42` → `1.2.0`: notes written for a version survive build-only bumps.
String versionName(String version) => version.split('+').first;

/// This version's notes file: `<locale>/<version>.txt`, else
/// `<locale>/<version name>.txt`; the same lookup as `ChangelogHelper.note_file`.
/// Notes of other versions (and the old `release_notes.txt`) are never used.
File? releaseNoteFile(Directory changelogs, String locale, String version) {
  for (final name in {version, versionName(version)}) {
    final file = File(p.join(changelogs.path, locale, '$name.txt'));
    if (file.existsSync()) return file;
  }
  return null;
}

String releaseNoteText(Directory changelogs, String locale, String version) =>
    releaseNoteFile(changelogs, locale, version)?.readAsStringSync().trim() ??
    '';

/// Creates an empty `<language>/<version name>.txt` for each language that has
/// no notes file for [version] yet. Only these languages get a folder.
List<File> createReleaseNoteFiles(
    Directory changelogs, Iterable<String> languages, String version) {
  final created = <File>[];
  for (final language in languages.toSet()) {
    if (releaseNoteFile(changelogs, language, version) != null) continue;
    final file =
        File(p.join(changelogs.path, language, '${versionName(version)}.txt'));
    file.createSync(recursive: true);
    created.add(file);
  }
  return created;
}

/// Mirrors `ChangelogHelper.read_notes`, which reads every folder of the
/// changelogs dir. Run before a build so a bad folder cannot fail the upload.
List<String> releaseNoteErrors(
    Directory changelogs, String version, List<String> platforms) {
  if (!changelogs.existsSync()) return [];
  final folders = changelogs
      .listSync()
      .whereType<Directory>()
      .map((d) => p.basename(d.path))
      .toList()
    ..sort();
  final errors = <String>[];
  for (final platform in platforms) {
    final max = storeFields[platform]!['release_notes']!;
    final sources = <String, String>{};
    for (final folder in folders) {
      final text = releaseNoteText(changelogs, folder, version);
      final locale = storeLocale(platform, folder);
      if (text.isEmpty || locale == null) continue;
      if (text.runes.length > max) {
        errors.add(
            'changelogs/$folder: ${text.runes.length}/$max characters for $platform');
      }
      final other = sources[locale];
      if (other != null) {
        errors.add(
            'changelogs/$other and changelogs/$folder both give the $platform $locale notes; remove one folder');
      }
      sources[locale] = folder;
    }
  }
  return errors;
}

/// This version's notes per listing language, read by `store generate`.
/// Null when the source language has no notes file for the version: the notes
/// are then not kept in changelogs and store JSON notes stay as they are.
Map<String, String>? listingReleaseNotes(Directory changelogs,
    String sourceLocale, String version, Iterable<String> languages) {
  if (releaseNoteFile(changelogs, sourceLocale, version) == null) return null;
  return {
    for (final language in languages)
      if (releaseNoteFile(changelogs, language, version) case final file?)
        language: file.readAsStringSync().trim()
  };
}
