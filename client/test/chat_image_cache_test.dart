import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:codex_link/data/api_client.dart';
import 'package:codex_link/data/chat_image_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('chat image cache deduplicates downloads, isolates credentials and clears only an archived chat', () async {
    final dir = await Directory.systemTemp.createTemp('codexlink-cache-test-');
    addTearDown(() => dir.delete(recursive: true));
    final requests = <http.Request>[];
    final bytes = Uint8List.fromList(List.generate(32, (i) => i));
    final api = ApiClient(
      client: MockClient((request) async {
        requests.add(request);
        return http.Response.bytes(
          bytes,
          200,
          headers: {'content-type': 'image/png'},
        );
      }),
    )..configure('http://127.0.0.1:47821', 'fixture-key');
    final cache = ChatImageCache(api, directory: () async => dir);
    addTearDown(() => cache.dispose());
    final local = api.uri('/api/media/example');
    final img = await Future.wait([
      cache.load('first', local, local: true, persist: true),
      cache.load('first', local, local: true, persist: true),
    ]);
    expect(img[0].file!.path, img[1].file!.path);
    expect(requests, hasLength(1));
    expect(requests.single.headers['authorization'], 'Bearer fixture-key');
    final second = await cache.load(
      'second',
      Uri.parse('https://example.invalid/icon'),
      local: false,
      persist: true,
    );
    expect(requests.last.headers.containsKey('authorization'), isFalse);
    expect(await cache.cachedThreads(), {'first', 'second'});
    final reopened = ChatImageCache(api, directory: () async => dir);
    await reopened.load('first', local, local: true, persist: true);
    expect(requests, hasLength(2));
    reopened.dispose();
    await cache.clearThread('first');
    expect(await img.first.file!.exists(), isFalse);
    expect(await second.file!.exists(), isTrue);
    final archived = await cache.load(
      'first',
      local,
      local: true,
      persist: false,
    );
    expect(archived.file, isNull);
    expect(await cache.cachedThreads(), {'second'});
    await cache.clearAccount();
    expect(await cache.cachedThreads(), isEmpty);
    api.close();
  });
  test('archive during transfer cannot recreate the cache', () async {
    final dir = await Directory.systemTemp.createTemp('codexlink-cache-race-');
    addTearDown(() => dir.delete(recursive: true));
    final arriving = Completer<http.Response>();
    final started = Completer<void>();
    final api = ApiClient(
      client: MockClient((r) {
        started.complete();
        return arriving.future;
      }),
    );
    final cache = ChatImageCache(api, directory: () async => dir);
    final pending = cache.load(
      'old',
      api.uri('/api/media/old'),
      local: true,
      persist: true,
    );
    final checked = expectLater(pending, throwsA(anything));
    await started.future;
    final clearing = cache.clearThread('old');
    arriving.complete(
      http.Response.bytes([1, 2], 200, headers: {'content-type': 'image/png'}),
    );
    await checked;
    await clearing;
    expect(await cache.cachedThreads(), isEmpty);
    cache.dispose();
    api.close();
  });
}
