import 'package:test/test.dart';
import 'package:torchinlane/src/changelog/locale_maps.dart';
import 'package:torchinlane/src/store/service.dart';

void main() {
  test('changelog languages accept listing codes and native store locales', () {
    expect(unsupportedChangelogLanguages(['en', 'pt-BR', 'zh-Hans', 'en-GB']),
        isEmpty);
    expect(unsupportedChangelogLanguages(['tr', 'klingon', '../x']),
        ['klingon', '../x']);
  });
  test('old fastlane is stopped only when newer Apple locales are uploaded',
      () {
    expect(fastlaneLocaleError('2.230.0', ['en-US', 'de-DE']), isNull);
    expect(fastlaneLocaleError('2.230.0', ['en-US', 'kn-IN', 'bn-BD']),
        contains('cannot upload Apple locales bn-BD, kn-IN'));
    expect(fastlaneLocaleError('2.234.0', ['kn-IN']), isNull);
    expect(fastlaneLocaleError('3.0.0', ['kn-IN']), isNull);
  });
}
