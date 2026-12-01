import 'dart:convert';

import 'package:codex_link/data/completion_badges.dart';
import 'package:codex_link/data/api_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('unread completions survive restart, opening and journal replay clear only the matching result', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final a = CompletionBadges()..attach(prefs, 'test');
    a.record('one', 't1', 'completed');
    a.record('two', 't2', 'completed', visible: 'two');
    expect(a.has('one'), isTrue);
    expect(a.has('two'), isFalse);
    final b = CompletionBadges()..attach(prefs, 'test');
    expect(b.has('one'), isTrue);
    b.viewed('one');
    final api = ApiClient(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'epoch': 'e',
            'cursor': 3,
            'items': [
              {'threadId': 'one', 'turnId': 't1', 'status': 'completed'},
              {'threadId': 'three', 'turnId': 't3', 'status': 'failed'},
            ],
          }),
          200,
        ),
      ),
    );
    await b.sync(api, () => null, () {});
    expect(b.has('one'), isFalse);
    expect(b.has('three'), isTrue);
    b.record('one', 't4', 'completed');
    expect(b.has('one'), isTrue);
    api.close();
  });
}
