import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;
import 'package:yaml_edit/yaml_edit.dart';

import '../changelog/translator.dart';
import '../changelog/locale_maps.dart';
import '../store/release_notes.dart';
import '../store/service.dart';
import '../config/torchinlane_config.dart';
import '../project/flutter_project.dart';
import '../shell/logger.dart';

class ChangelogCommand extends Command<int> {
  ChangelogCommand({Logger logger = const Logger()}) {
    addSubcommand(_NewCommand(logger: logger));
    addSubcommand(_LanguagesCommand(logger: logger));
    addSubcommand(_TranslateCommand(logger: logger));
    addSubcommand(_PushCommand(logger: logger));
    addSubcommand(_ClearCommand(logger: logger));
  }

  @override
  String get name => 'changelog';

  @override
  String get description =>
      'Release notes per version: create, choose languages, translate, publish.';
}

/// Project, config and changelogs dir shared by the subcommands.
(FlutterProject, TorchinlaneConfig, Directory)? _load(Logger logger) {
  final project = FlutterProject.findRoot();
  if (project == null) {
    logger.error('Not inside a Flutter project.');
    return null;
  }
  if (!project.torchinlaneConfigFile.existsSync()) {
    logger.error('No torchinlane.yaml found. Run `torchinlane init` first.');
    return null;
  }
  final config = TorchinlaneConfig.load(project.torchinlaneConfigFile);
  return (
    project,
    config,
    Directory(p.join(project.root.path, config.changelogs.dir))
  );
}

class _NewCommand extends Command<int> {
  _NewCommand({Logger logger = const Logger()}) : _logger = logger;

  final Logger _logger;

  @override
  String get name => 'new';

  @override
  String get description =>
      'Create empty notes files for the pubspec version in the configured languages.';

  @override
  Future<int> run() async {
    final loaded = _load(_logger);
    if (loaded == null) return 1;
    final (project, config, changelogs) = loaded;
    final version = project.readVersionString();
    final languages = {
      config.changelogs.sourceLocale,
      ...config.changelogs.locales
    };
    createReleaseNoteFiles(changelogs, languages, version);
    _logger.info('Release notes for $version:');
    for (final language in languages) {
      final file = releaseNoteFile(changelogs, language, version)!;
      final state = file.readAsStringSync().trim().isEmpty ? 'empty' : 'filled';
      _logger
          .info('  ${p.relative(file.path, from: project.root.path)} ($state)');
    }
    _logger.info(
        'Languages come from torchinlane.yaml; change them with `torchinlane changelog languages`.');
    return 0;
  }
}

class _LanguagesCommand extends Command<int> {
  _LanguagesCommand({Logger logger = const Logger()}) : _logger = logger;

  final Logger _logger;

  @override
  String get name => 'languages';

  @override
  String get invocation => 'torchinlane changelog languages [en,tr,de]';

  @override
  String get description =>
      'Show or set the release note languages (changelogs.locales).';

  @override
  Future<int> run() async {
    final loaded = _load(_logger);
    if (loaded == null) return 1;
    final (project, config, _) = loaded;
    final rest = argResults!.rest;
    if (rest.isEmpty) {
      _logger.info(config.changelogs.locales.join(','));
      return 0;
    }
    final languages = {
      config.changelogs.sourceLocale,
      ...rest
          .expand((a) => a.split(','))
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
    }.toList();
    final unsupported = unsupportedChangelogLanguages(languages);
    if (unsupported.isNotEmpty) {
      _logger.error(
          'Unsupported language: ${unsupported.join(', ')}. See `torchinlane store languages`.');
      return 1;
    }
    final file = project.torchinlaneConfigFile;
    final editor = YamlEditor(file.readAsStringSync());
    if (editor.parseAt(['changelogs'],
            orElse: () => wrapAsYamlNode(null)).value ==
        null) {
      editor.update(['changelogs'], {'locales': languages});
    } else {
      editor.update(['changelogs', 'locales'], languages);
    }
    file.writeAsStringSync(editor.toString());
    _logger.success('Release note languages: ${languages.join(',')}');
    return 0;
  }
}

class _TranslateCommand extends Command<int> {
  _TranslateCommand({Logger logger = const Logger()}) : _logger = logger {
    argParser
      ..addOption('from', help: 'Source language.')
      ..addOption('text', help: 'Source text (overrides reading from file).')
      ..addFlag('overwrite',
          help: 'Overwrite existing non-empty notes.', negatable: false);
  }

  final Logger _logger;

  @override
  String get name => 'translate';

  @override
  String get description =>
      'Translate this version\'s source notes into the configured languages via Claude API.';

  @override
  Future<int> run() async {
    final loaded = _load(_logger);
    if (loaded == null) return 1;
    final (project, config, changelogs) = loaded;
    final version = project.readVersionString();
    final sourceLocale =
        (argResults!['from'] as String?) ?? config.changelogs.sourceLocale;
    final overwrite = argResults!['overwrite'] as bool;

    File target(String language) =>
        releaseNoteFile(changelogs, language, version) ??
        File(p.join(changelogs.path, language, '${versionName(version)}.txt'));

    final sourceText = (argResults!['text'] as String?)?.trim() ??
        releaseNoteText(changelogs, sourceLocale, version);
    if (sourceText.isEmpty) {
      _logger.error(
          'No $sourceLocale notes for $version: fill ${p.relative(target(sourceLocale).path, from: project.root.path)} or pass --text.');
      return 1;
    }

    final targets = config.changelogs.locales
        .where((l) => l != sourceLocale)
        .where(
            (l) => overwrite || releaseNoteText(changelogs, l, version).isEmpty)
        .toList();
    if (targets.isEmpty) {
      _logger.success('Every configured language already has notes.');
      return 0;
    }

    _logger.info(
        'Translating $version notes from "$sourceLocale" into ${targets.join(', ')} via Claude API...');
    final translator = ChangelogTranslator();
    try {
      final translations = await translator.translate(
        sourceText: sourceText,
        sourceLocale: sourceLocale,
        targetLocales: targets,
      );
      for (final entry in translations.entries) {
        target(entry.key)
          ..createSync(recursive: true)
          ..writeAsStringSync('${entry.value.trim()}\n');
      }
      target(sourceLocale)
        ..createSync(recursive: true)
        ..writeAsStringSync('$sourceText\n');
      _logger.success('Wrote ${translations.length} notes files.');
      return 0;
    } catch (e) {
      _logger.error(e.toString());
      return 1;
    } finally {
      translator.close();
    }
  }
}

class _PushCommand extends Command<int> {
  _PushCommand({Logger logger = const Logger()}) : _logger = logger {
    argParser
      ..addOption('platform',
          help: 'ios, android, or ios,android', defaultsTo: 'ios,android')
      ..addOption('track',
          allowed: ['internal', 'alpha', 'beta', 'production'],
          defaultsTo: 'internal')
      ..addOption('version-code',
          help: 'Existing Google Play version code (required for Android).')
      ..addOption('app-version', help: 'Editable App Store version.')
      ..addFlag('dry-run', negatable: false);
  }

  final Logger _logger;

  @override
  String get name => 'push';

  @override
  String get description =>
      'Push release notes to the stores without building/uploading a binary.';

  @override
  Future<int> run() async {
    final project = FlutterProject.findRoot();
    if (project == null) {
      _logger.error('Not inside a Flutter project.');
      return 1;
    }

    final platforms = parsePlatforms(argResults!['platform'] as String);
    final code = argResults!['version-code'] as String?;
    if (platforms.contains('android') &&
        (code == null || !RegExp(r'^[1-9][0-9]*$').hasMatch(code))) {
      throw ArgumentError('Android note updates require --version-code.');
    }
    if (argResults!['dry-run'] as bool) {
      _logger.info(
          'Would update notes on ${platforms.join(',')} track=${argResults!['track']} version=$code');
      return 0;
    }
    var failed = false;
    final service = StoreService(project, log: _logger.info);
    for (final platform in platforms) {
      try {
        final result =
            await service.lane(platform, 'update_release_notes', env: {
          'TORCHINLANE_TRACK': argResults!['track'] as String,
          if (code != null) 'TORCHINLANE_VERSION_CODE': code,
          if (argResults!['app-version'] != null)
            'TORCHINLANE_APP_VERSION': argResults!['app-version'] as String,
        });
        failed |= result != 0;
      } catch (e) {
        failed = true;
        _logger.error('$platform: $e');
      }
    }
    if (failed) return 1;

    _logger.success('Release notes pushed.');
    return 0;
  }
}

class _ClearCommand extends Command<int> {
  _ClearCommand({Logger logger = const Logger()}) : _logger = logger;

  final Logger _logger;

  @override
  String get name => 'clear';

  @override
  String get description =>
      'Empty this version\'s notes files in every language (post-release cleanup).';

  @override
  Future<int> run() async {
    final loaded = _load(_logger);
    if (loaded == null) return 1;
    final (project, _, changelogs) = loaded;
    if (!changelogs.existsSync()) {
      _logger.error('No changelogs directory found.');
      return 1;
    }
    final version = project.readVersionString();
    var cleared = 0;
    for (final entity in changelogs.listSync().whereType<Directory>()) {
      final file =
          releaseNoteFile(changelogs, p.basename(entity.path), version);
      if (file == null) continue;
      file.writeAsStringSync('');
      cleared++;
    }

    _logger.success('Cleared $cleared notes files for $version.');
    return 0;
  }
}
