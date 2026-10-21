import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:torchinlane/src/project/flutter_project.dart';
import 'test_project.dart';

void main() {
  late FlutterProject project;
  setUp(() => project = createTestProject());
  tearDown(() => project.root.deleteSync(recursive: true));
  test('Appfiles load when evaluated without a filename like Fastlane',
      () async {
    for (final platform in ['ios', 'android']) {
      final result = await Process.run('ruby', [
        '-e',
        r'''require 'json'
values = {}
receiver = Object.new
[:app_identifier, :apple_id, :itc_team_id, :team_id, :json_key_file, :package_name].each do |name|
  receiver.define_singleton_method(name) { |value| values[name] = value }
end
file = File.expand_path(ARGV[0])
Dir.chdir(File.dirname(file)) { receiver.instance_eval(File.read(file)) }
puts JSON.generate(values)
''',
        '${project.root.path}/$platform/fastlane/Appfile'
      ], environment: {
        'GOOGLE_APPLICATION_CREDENTIALS': ''
      });
      expect(result.exitCode, 0, reason: '$platform: ${result.stderr}');
      final values = jsonDecode(result.stdout as String);
      if (platform == 'ios') {
        expect(values['app_identifier'], 'com.example.test');
        expect(values['team_id'], 'TEAM123');
      } else {
        expect(values['package_name'], 'com.example.test');
      }
    }
  }, skip: Platform.isWindows ? 'Requires Ruby' : false);
  test('generated Fastfiles/helpers and build wrapper have valid syntax',
      () async {
    for (final path in [
      'ios/fastlane/Fastfile',
      'ios/fastlane/Appfile',
      'android/fastlane/Fastfile',
      'android/fastlane/Appfile',
      'fastlane/ChangelogHelper.rb',
      'fastlane/StoreHelper.rb'
    ]) {
      final res =
          await Process.run('ruby', ['-c', '${project.root.path}/$path']);
      expect(res.exitCode, 0, reason: '$path: ${res.stderr}');
    }
    final shell = await Process.run(
        'sh', ['-n', '${project.root.path}/scripts/build.sh']);
    expect(shell.exitCode, 0, reason: shell.stderr.toString());
  }, skip: Platform.isWindows ? 'Requires Ruby and POSIX sh' : false);
  test(
      'Ruby registry skips unsupported Apple locales, uses correct paths and fails on long notes',
      () async {
    void note(String locale, String text) {
      final f = File('${project.root.path}/custom-notes/$locale/1.2.0.txt');
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(text);
    }

    note('bn', 'Bangla');
    note('tl', 'Filipino');
    note('fa', 'Persian');
    note('en-GB', 'British');
    final result = await Process.run('ruby', [
      '-e',
      r'''require ARGV[0]; puts JSON.generate(ChangelogHelper.app_store_release_notes(ARGV[1]))''',
      '${project.root.path}/fastlane/ChangelogHelper.rb',
      '${project.root.path}/custom-notes'
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    expect(jsonDecode(result.stdout as String),
        {'bn-BD': 'Bangla', 'en-GB': 'British'});
    note('en', 'x' * 501);
    final long = await Process.run('ruby', [
      '-e',
      r'''require ARGV[0]; ChangelogHelper.google_play_release_notes(ARGV[1])''',
      '${project.root.path}/fastlane/ChangelogHelper.rb',
      '${project.root.path}/custom-notes'
    ]);
    expect(long.exitCode, isNot(0));
    expect(long.stderr, contains('exceed 500'));
  }, skip: Platform.isWindows ? 'Requires Ruby' : false);
  test('reads notes for the pubspec version from <locale>/<version>.txt',
      () async {
    final pubspec = File('${project.root.path}/pubspec.yaml');
    final original = pubspec.readAsStringSync();
    pubspec.writeAsStringSync(original.replaceFirst(
        RegExp(r'^version:.*$', multiLine: true), 'version: 2.0.2+24'));
    addTearDown(() => pubspec.writeAsStringSync(original));
    final dir = Directory('${project.root.path}/versioned-notes')..createSync();
    File('${dir.path}/en/2.0.2+24.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('- New\n- Fix\n');
    File('${dir.path}/tr/2.0.2+24.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('- Yeni\n');
    File('${dir.path}/fr/2.0.2.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('Nouveau');
    // Other versions and the old release_notes.txt are never shipped.
    File('${dir.path}/de/release_notes.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('Alt');
    File('${dir.path}/es/2.0.1.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('Viejo');
    final result = await Process.run('ruby', [
      '-e',
      r'''require ARGV[0]; puts JSON.generate(ChangelogHelper.app_store_release_notes(ARGV[1]))''',
      '${project.root.path}/fastlane/ChangelogHelper.rb',
      dir.path
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    expect(jsonDecode(result.stdout as String),
        {'en-US': '- New\n- Fix', 'fr-FR': 'Nouveau', 'tr': '- Yeni'});
  }, skip: Platform.isWindows ? 'Requires Ruby' : false);
  test(
      'iOS release uploads notes as metadata; TestFlight waits for localized build info',
      () async {
    final note = File('${project.root.path}/changelogs/en/1.2.0+42.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('Fixed a bug');
    final script = File('${project.root.path}/test_lanes.rb')
      ..writeAsStringSync(r'''
require 'json'
$lanes = {}
def default_platform(*); end
def platform(*); yield; end
def desc(*); end
def lane(name, &block); $lanes[name] = block; end
def private_lane(name, &block); $lanes[name] = block; end
def app_store_connect_api_key(options); options; end
def deliver(options); puts JSON.generate({ skip_metadata: options[:skip_metadata], release_notes: options[:release_notes] }); end
def upload_to_testflight(options); puts JSON.generate({ localized: options[:localized_build_info], wait: !options[:skip_waiting_for_build_processing] }); end
load ARGV[0]
def StoreHelper.app_store_notes_allowed?; ENV['TORCHINLANE_TEST_FIRST'] != '1'; end
module UI; def self.important(*); end; end
$lanes[:release].call
$lanes[:beta].call
''');
    final result = await Process.run(
        'ruby', [script.path, '${project.root.path}/ios/fastlane/Fastfile']);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    final lines =
        (result.stdout as String).trim().split('\n').map(jsonDecode).toList();
    expect(lines[0]['skip_metadata'], false);
    expect(lines[0]['release_notes'], {'en-US': 'Fixed a bug'});
    expect(lines[1]['localized']['en-US']['whats_new'], 'Fixed a bug');
    expect(lines[1]['wait'], true);
    expect(note.readAsStringSync(), 'Fixed a bug');
    final first = await Process.run(
        'ruby', [script.path, '${project.root.path}/ios/fastlane/Fastfile'],
        environment: {'TORCHINLANE_TEST_FIRST': '1'});
    expect(first.exitCode, 0, reason: first.stderr.toString());
    final firstLines =
        (first.stdout as String).trim().split('\n').map(jsonDecode).toList();
    expect(firstLines.first['skip_metadata'], true);
    expect(firstLines.first['release_notes'], isNull);
    expect(firstLines.last['localized']['en-US']['whats_new'], 'Fixed a bug');
  }, skip: Platform.isWindows ? 'Requires Ruby' : false);
  test('Apple notes drop emoji', () async {
    File('${project.root.path}/changelogs/en/1.2.0.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('- ✨ New look\n- 🛡️ Safer');
    final result = await Process.run('ruby', [
      '-e',
      r'''require ARGV[0]; puts JSON.generate(ChangelogHelper.app_store_release_notes(ARGV[1])); puts ChangelogHelper.testflight_changelog(ARGV[1], 'en')''',
      '${project.root.path}/fastlane/ChangelogHelper.rb',
      '${project.root.path}/changelogs'
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    final lines = (result.stdout as String).trim().split('\n');
    expect(jsonDecode(lines.first)['en-US'], '- New look\n- Safer');
    expect(lines.sublist(1).join('\n'), '- New look\n- Safer');
  }, skip: Platform.isWindows ? 'Requires Ruby' : false);
  test('store JSON notes override changelog notes only when explicitly enabled',
      () async {
    File('${project.root.path}/changelogs/en/1.2.0.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('Changelog');
    final file = File('${project.root.path}/store/ios/en-US.json');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('{"release_notes":"Studio notes"}');
    final script =
        r'''require ARGV[0]; puts JSON.generate(ChangelogHelper.app_store_release_notes(ARGV[1])); puts ChangelogHelper.testflight_changelog(ARGV[1], 'en')''';
    final result = await Process.run('ruby', [
      '-e',
      script,
      '${project.root.path}/fastlane/ChangelogHelper.rb',
      '${project.root.path}/changelogs'
    ], environment: {
      'TORCHINLANE_USE_STORE_NOTES': '1'
    });
    expect(result.exitCode, 0, reason: result.stderr.toString());
    final lines = (result.stdout as String).trim().split('\n');
    expect(jsonDecode(lines.first), {'en-US': 'Studio notes'});
    expect(lines.last, 'Studio notes');
  }, skip: Platform.isWindows ? 'Requires Ruby' : false);
  test(
      'Google note-only helper merges omitted locales and preserves all release properties',
      () async {
    final metadata = Directory('${project.root.path}/staging/en-US/changelogs')
      ..createSync(recursive: true);
    File('${metadata.path}/42.txt').writeAsStringSync('New English');
    final mockDir = Directory('${project.root.path}/mock')..createSync();
    File('${mockDir.path}/supply.rb').writeAsStringSync(r'''
require 'ostruct'
module AndroidPublisher
  class LocalizedText < OpenStruct; end
end
module FastlaneCore
  class Configuration
    def self.create(_, values); values; end
  end
end
module Supply
  class << self; attr_accessor :config; end
  module Options; def self.available_options; []; end; end

  class FakeClient
    attr_accessor :current_edit
    def begin_edit(**); @current_edit = true; end
    def tracks(name)
      @release = OpenStruct.new(version_codes: ['42'], status: 'completed', user_fraction: nil,
        release_notes: [AndroidPublisher::LocalizedText.new(language: 'en-US', text: 'Old'), AndroidPublisher::LocalizedText.new(language: 'tr-TR', text: 'Türkçe')])
      @other = OpenStruct.new(version_codes: ['41'], status: 'completed', release_notes: [])
      [OpenStruct.new(track: name, releases: [@release, @other])]
    end
    def update_track(name, track)
      raise 'lost releases' unless track.releases.length == 2
      raise 'changed status' unless @release.status == 'completed'
      raise 'changed versions' unless @release.version_codes == ['42']
      puts JSON.generate(@release.release_notes.to_h { |n| [n.language, n.text] })
    end
    def commit_current_edit!; @current_edit = nil; end
    def abort_current_edit; @current_edit = nil; end
  end
  class Uploader
    def client; @client ||= FakeClient.new; end
  end
end
''');
    final result = await Process.run('ruby', [
      '-I',
      mockDir.path,
      '-e',
      r'''require ARGV[0]; StoreHelper.google_upload(metadata_path: ARGV[1], scope: 'notes', track_name: 'production', version_code: '42')''',
      '${project.root.path}/fastlane/StoreHelper.rb',
      '${project.root.path}/staging'
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    expect(jsonDecode(result.stdout as String),
        {'en-US': 'New English', 'tr-TR': 'Türkçe'});
  }, skip: Platform.isWindows ? 'Requires Ruby' : false);
  test('Google images upload in short edits so none expires', () async {
    for (var i = 0; i < 10; i++) {
      Directory('${project.root.path}/staging/l$i').createSync(recursive: true);
    }
    final mockDir = Directory('${project.root.path}/mock')..createSync();
    File('${mockDir.path}/supply.rb').writeAsStringSync(r'''
module FastlaneCore
  class Configuration
    def self.create(_, values); values; end
  end
end
module Supply
  class << self; attr_accessor :config; end
  module Options; def self.available_options; []; end; end
  class FakeClient
    attr_accessor :current_edit
    def begin_edit(**); @current_edit = []; end
    def listing_for_language(locale); locale; end
    def commit_current_edit!; puts @current_edit.join(','); @current_edit = nil; end
    def abort_current_edit; @current_edit = nil; end
  end
  class Uploader
    def client; @client ||= FakeClient.new; end
    def upload_metadata(locale, _); client.current_edit << "m:#{locale}"; end
    def upload_images(locale); client.current_edit << "i:#{locale}"; end
    def upload_screenshots(_); end
  end
end
''');
    final result = await Process.run('ruby', [
      '-I',
      mockDir.path,
      '-e',
      r'''require ARGV[0]; StoreHelper.google_upload(metadata_path: ARGV[1], scope: 'all', track_name: 'production')''',
      '${project.root.path}/fastlane/StoreHelper.rb',
      '${project.root.path}/staging'
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    final edits = (result.stdout as String).trim().split('\n');
    expect(edits, hasLength(3));
    expect(edits[0].split(','), hasLength(10));
    expect(edits[0], startsWith('m:l0'));
    expect(edits[1].split(','), hasLength(8));
    expect(edits[2], 'i:l8,i:l9');
  }, skip: Platform.isWindows ? 'Requires Ruby' : false);
  test('App Store helpers explain bad version names and guard screenshot sync',
      () async {
    final mockDir = Directory('${project.root.path}/mock')..createSync();
    File('${mockDir.path}/spaceship_stub.rb').writeAsStringSync(r'''
module FastlaneCore; module UI; def self.user_error!(m); raise m; end; end; end
class Fake
  def initialize(**attrs); @attrs = attrs; end
  def method_missing(name, *_args, **_opts); @attrs.fetch(name) { super }; end
  def respond_to_missing?(name, all = false); @attrs.key?(name) || super; end
end
module Spaceship; module ConnectAPI; class App
  def self.find(_)
    shots = ->(n) { [Fake.new(app_screenshots: Array.new(n))] }
    locs = [Fake.new(locale: 'en-US', get_app_screenshot_sets: shots[3]),
            Fake.new(locale: 'de-DE', get_app_screenshot_sets: shots[ENV['DE_SHOTS'].to_i])]
    Fake.new(get_edit_app_store_version: Fake.new(get_app_store_version_localizations: locs))
  end
end; end; end
''');
    final shots = Directory('${project.root.path}/shots/en-US')
      ..createSync(recursive: true);
    Future<String> run(String code, {String deShots = '0'}) async {
      final result = await Process.run('ruby', [
        '-I',
        mockDir.path,
        '-e',
        'require "spaceship_stub"; require ARGV[0]; $code',
        '${project.root.path}/fastlane/StoreHelper.rb',
        shots.parent.path
      ], environment: {
        'DE_SHOTS': deShots
      });
      return '${result.stdout}${result.stderr}';
    }

    expect(
        await run(
            'StoreHelper.with_version_hint { raise ArgumentError, "Malformed version number string 2.0.0 + 13" }'),
        contains("named '2.0.0 + 13'. Rename it"));
    expect(await run('p StoreHelper.screenshot_sync_safe?(ARGV[1])'), 'true\n',
        reason: 'de-DE has no screenshots to lose');
    expect(
        await run('p StoreHelper.screenshot_sync_safe?(ARGV[1])', deShots: '2'),
        'false\n',
        reason: 'sync would delete de-DE screenshots that have no local copy');
  }, skip: Platform.isWindows ? 'Requires Ruby' : false);
}
