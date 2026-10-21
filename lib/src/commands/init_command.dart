import 'dart:io';

import 'package:args/command_runner.dart';

import '../changelog/locale_maps.dart';
import '../config/torchinlane_config.dart';
import '../project/flutter_project.dart';
import '../scaffold/fastlane_scaffolder.dart';
import '../setup/store_access.dart';
import '../shell/cli_prompt.dart';
import '../shell/logger.dart';
import '../shell/toolchain.dart';

class InitCommand extends Command<int> {
  InitCommand({Logger logger = const Logger()}) : _logger = logger {
    argParser
      ..addOption('config',
          help:
              'Prepared torchinlane.yaml; initialize without terminal prompts.')
      ..addFlag('force',
          help: 'Overwrite existing fastlane setup.', negatable: false)
      ..addFlag('skip-tools',
          help: 'Do not install/verify fastlane and CocoaPods.',
          negatable: false);
  }

  final Logger _logger;

  @override
  String get name => 'init';

  @override
  String get description =>
      'Scaffold fastlane + torchinlane.yaml for this Flutter project.';

  @override
  Future<int> run() async {
    final project = FlutterProject.findRoot();
    if (project == null) {
      _logger.error(
          'Not inside a Flutter project (need pubspec.yaml + ios/ + android/).');
      return 1;
    }

    final force = argResults!['force'] as bool;
    if (project.torchinlaneConfigFile.existsSync() && !force) {
      _logger
          .info('torchinlane.yaml already exists. Use --force to overwrite.');
      return 0;
    }

    final configPath = argResults!['config'] as String?;
    if (configPath != null) {
      final source = File(configPath);
      final content = source.readAsStringSync();
      final config = TorchinlaneConfig.load(source);
      if (!(argResults!['skip-tools'] as bool)) await _setupTools();
      FastlaneScaffolder(project).scaffold(
          appName: config.appName,
          ios: config.ios,
          android: config.android,
          sourceLocale: config.changelogs.sourceLocale,
          changelogsDir: config.changelogs.dir);
      project.torchinlaneConfigFile.writeAsStringSync(content);
      _logger.success(
          'Initialized from $configPath. Run credentials verify after importing keys.');
      return 0;
    }

    if (!(argResults!['skip-tools'] as bool)) {
      await _setupTools();
    }

    // Values Xcode/Gradle already know are offered as defaults (Enter keeps them).
    final appName = ask('App name', defaultValue: project.readAppName());

    _logger.info('\n--- iOS ---');
    final bundleId =
        ask('iOS bundle identifier', defaultValue: project.detectIosBundleId());
    final teamId =
        ask('Apple Developer Team ID', defaultValue: project.detectIosTeamId());
    final appleId = ask(
        'Apple ID email (optional; lets `credentials setup` create the API key for you)',
        defaultValue: '');
    final firebaseCrashlytics =
        askYesNo('Upload dSYMs to Firebase Crashlytics?');
    final iosFirebaseAppId = firebaseCrashlytics
        ? ask(
            'iOS Firebase App ID for symbol upload (e.g. 1:123:ios:abc, blank to skip)',
            defaultValue: '')
        : '';

    _logger.info('\n--- Android ---');
    final packageName = ask('Android package name',
        defaultValue: project.detectAndroidPackage());
    final androidFirebaseAppId = ask(
        'Android Firebase App ID for symbol upload (e.g. 1:123:android:abc, blank to skip)',
        defaultValue: '');

    _logger.info('\n--- Release notes ---');
    final sourceLocale = _askLanguages(
        'Language you write release notes in', 'en',
        single: true)[0];
    final locales = _askLanguages(
        'Release note languages, comma-separated (e.g. $sourceLocale,${sourceLocale == 'tr' ? 'en' : 'tr'},de)',
        sourceLocale);

    final ios = IosConfig(
      bundleId: bundleId,
      teamId: teamId,
      itcTeamId: '',
      appleId: appleId,
      ascKeyId: '',
      ascIssuerId: '',
      ascKeyPath: 'ios/fastlane/api_key.p8',
      firebaseCrashlytics: firebaseCrashlytics,
      firebaseAppId: iosFirebaseAppId,
    );
    final android = AndroidConfig(
      packageName: packageName,
      serviceAccountJson: 'android/fastlane/fastlane-service-account.json',
      firebaseAppId: androidFirebaseAppId,
    );

    FastlaneScaffolder(project).scaffold(
        appName: appName,
        ios: ios,
        android: android,
        sourceLocale: sourceLocale,
        locales: locales);

    _logger.success('\nFastlane scaffold created.');
    if (askYesNo(
        '\nSet up App Store Connect and Google Play access now? (creates the API key and service account)',
        defaultValue: true)) {
      await StoreAccessSetup(project, logger: _logger)
          .run(['ios', 'android'], const StoreAccessOptions());
    } else {
      _logger.info('Later: torchinlane credentials setup');
    }
    _logger.info('Next: torchinlane changelog new, then torchinlane deploy '
        '(or sh scripts/build.sh).');
    return 0;
  }

  List<String> _askLanguages(String question, String defaultValue,
      {bool single = false}) {
    while (true) {
      final languages = ask(question, defaultValue: defaultValue)
          .split(',')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toSet()
          .toList();
      final unsupported = unsupportedChangelogLanguages(languages);
      if (languages.isNotEmpty &&
          unsupported.isEmpty &&
          (!single || languages.length == 1)) {
        return languages;
      }
      _logger.error(unsupported.isEmpty
          ? 'Enter ${single ? 'one language code' : 'language codes'}.'
          : 'Unsupported: ${unsupported.join(', ')}. See `torchinlane store languages`.');
    }
  }

  /// Installs/repairs fastlane and CocoaPods at their latest versions.
  ///
  /// Never fatal: scaffolding is still useful on a machine that will not build
  /// (CI generating config, Linux without CocoaPods), so failures only warn.
  Future<void> _setupTools() async {
    _logger.info('--- Toolchain ---');
    final toolchain = Toolchain(logger: _logger);

    for (final gem in [RubyGem.fastlane, RubyGem.cocoapods]) {
      final report = await toolchain.ensure(gem);
      if (report.usable) {
        _logger.success('✓ ${report.summary}');
      } else {
        _logger.error('✗ ${report.summary}');
        _logger.info('  Fix later with: torchinlane doctor --fix');
      }
    }
  }
}

/// Exposed for testing without going through stdin prompts.
void writeScaffoldNonInteractive({
  required FlutterProject project,
  required String appName,
  required IosConfig ios,
  required AndroidConfig android,
  required String sourceLocale,
}) {
  FastlaneScaffolder(project).scaffold(
      appName: appName, ios: ios, android: android, sourceLocale: sourceLocale);
}
