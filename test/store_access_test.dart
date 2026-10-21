import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:torchinlane/src/setup/apple_api_key.dart';
import 'package:torchinlane/src/setup/google_play_setup.dart';

const _p8 = '-----BEGIN PRIVATE KEY-----\nMIGT\n-----END PRIVATE KEY-----\n';

void main() {
  group('Apple', () {
    test('Key ID comes from the download name', () {
      expect(keyIdFromFileName('/x/AuthKey_ABC123DEFG.p8'), 'ABC123DEFG');
      expect(keyIdFromFileName('/x/AuthKey_ABC123DEFG (1).p8'), isNull);
      expect(keyIdFromFileName('/x/api_key.p8'), isNull);
    });

    test('finds the newest key downloaded after the start time', () {
      final dir = Directory.systemTemp.createTempSync('torchinlane-dl-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final old = File('${dir.path}/AuthKey_OLDKEY1234.p8')
        ..writeAsStringSync(_p8)
        ..setLastModifiedSync(DateTime(2020));
      File('${dir.path}/notes.txt').writeAsStringSync('x');
      expect(newestAppleKeyDownload(dir)?.path, old.path);
      expect(newestAppleKeyDownload(dir, since: DateTime(2021)), isNull);
      final fresh = File('${dir.path}/AuthKey_NEWKEY1234.p8')
        ..writeAsStringSync(_p8);
      expect(
          newestAppleKeyDownload(dir, since: DateTime(2021))?.path, fresh.path);
    });

    test('lane output is validated; a missing Issuer ID is asked for', () {
      const issuer = '57246542-96fe-1a63-e053-0824d011072a';
      final key = readAppleKeyOutput(
          jsonEncode(
              {'key_id': 'ABC123DEFG', 'issuer_id': '', 'private_key': _p8}),
          () => issuer);
      expect(key.issuerId, issuer);
      expect(key.keyId, 'ABC123DEFG');
      expect(
          () => readAppleKeyOutput(
              jsonEncode({
                'key_id': 'ABC123DEFG',
                'issuer_id': issuer,
                'private_key': 'nope'
              }),
              () => issuer),
          throwsFormatException);
      expect(isIssuerId(issuer), isTrue);
      expect(isIssuerId('123456'), isFalse);
    });

    test('the key creation lane is valid Ruby', () async {
      final dir = Directory.systemTemp.createTempSync('torchinlane-lane-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/Fastfile')
        ..writeAsStringSync(appleKeyLane);
      final result = await Process.run('ruby', ['-c', file.path]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }, skip: Platform.isWindows ? 'Requires Ruby' : false);
  });

  group('Google', () {
    test('developer ID from a pasted ID or Play Console URL', () {
      expect(parseDeveloperId(' 1234567890123456789 '), '1234567890123456789');
      expect(
          parseDeveloperId(
              '"https://play.google.com/console/u/0/developers/1234567890123456789/app-list"'),
          '1234567890123456789');
      expect(parseDeveloperId('https://play.google.com/console/developers/12'),
          isNull);
      expect(parseDeveloperId('com.example.app'), isNull);
    });

    test('creates project, account, key and Play access with the user token',
        () async {
      final calls = <String>[];
      final key = jsonEncode({'type': 'service_account'});
      final client = GoogleCloudClient('TOKEN', retryDelay: Duration.zero,
          client: MockClient((request) async {
        expect(request.headers['Authorization'], 'Bearer TOKEN');
        final path = request.url.path;
        calls.add('${request.method} $path');
        http.Response json(Object body, [int status = 200]) =>
            http.Response(jsonEncode(body), status,
                headers: {'content-type': 'application/json'});
        if (path == '/v3/projects') {
          return json({'name': 'operations/cp.1', 'done': false});
        }
        if (path == '/v3/operations/cp.1') return json({'done': true});
        if (path.endsWith(':batchEnable')) {
          return json({'name': 'operations/acf.1', 'done': true});
        }
        if (request.method == 'GET' && path.contains('/serviceAccounts/')) {
          return json({
            'error': {'status': 'NOT_FOUND', 'message': 'missing'}
          }, 404);
        }
        if (path.endsWith('/serviceAccounts')) {
          expect(request.headers['x-goog-user-project'],
              startsWith('torchinlane-'));
          return json({});
        }
        if (path.endsWith('/keys')) {
          return json({'privateKeyData': base64Encode(utf8.encode(key))});
        }
        if (path.endsWith('/users')) {
          final body = jsonDecode(request.body) as Map;
          expect(body['grants'][0]['appLevelPermissions'], playAppPermissions);
          return json({
            'error': {'status': 'ALREADY_EXISTS', 'message': 'exists'}
          }, 409);
        }
        if (path.endsWith('/grants') && request.method == 'POST') {
          return json({
            'error': {'status': 'ALREADY_EXISTS', 'message': 'exists'}
          }, 409);
        }
        if (request.method == 'PATCH') {
          expect(
              request.url.queryParameters['updateMask'], 'appLevelPermissions');
          return json({});
        }
        return json({
          'error': {'message': 'unexpected $path'}
        }, 500);
      }));

      final project = await client.createProject('Torchinlane');
      expect(project, matches(RegExp(r'^torchinlane-[a-z0-9]{6}$')));
      await client.enableServices(project, ['androidpublisher.googleapis.com']);
      final email = await client.ensureServiceAccount(project, 'torchinlane');
      expect(email, 'torchinlane@$project.iam.gserviceaccount.com');
      expect(await client.createKey(project, email), key);
      await client.grantPlayAccess(
          developerId: '1234567890123456789',
          email: email,
          packageName: 'com.example.app',
          quotaProject: project);
      expect(calls.last,
          'PATCH /androidpublisher/v3/developers/1234567890123456789/users/$email/grants/com.example.app');
    });

    test('an organization policy that blocks keys gets a clear message',
        () async {
      final client = GoogleCloudClient('TOKEN',
          retryDelay: Duration.zero,
          client: MockClient((_) async => http.Response(
              jsonEncode({
                'error': {
                  'status': 'FAILED_PRECONDITION',
                  'message':
                      'Key creation is not allowed (constraints/iam.disableServiceAccountKeyCreation).'
                }
              }),
              400)));
      expect(
          () => client.createKey('p', 'a@p.iam.gserviceaccount.com'),
          throwsA(isA<StateError>()
              .having((e) => e.message, 'message', contains('keyless CI'))));
    });
  });
}
