import 'package:flutter_test/flutter_test.dart';
import 'package:my_mobile_app/OfflineSync/offline_sync_bootstrap.dart';

void main() {
  // Bentuk sesi = `data` dari POST /v1/auth/login.
  final session = <String, dynamic>{
    'access_token': 'tok',
    'refresh_token': 'ref',
    'user': {'public_id': 'usr_1', 'name': 'Ana', 'email': 'a@x.id'},
  };

  test('reads user id and name from session["user"]', () {
    expect(OfflineSync.userIdOf(session), 'usr_1');
    expect(OfflineSync.userNameOf(session), 'Ana');
  });

  test('returns null when the session has no user', () {
    expect(OfflineSync.userIdOf(null), isNull);
    expect(OfflineSync.userIdOf({'public_id': 'top_level'}), isNull);
    expect(OfflineSync.userNameOf({'access_token': 'tok'}), isNull);
  });
}
