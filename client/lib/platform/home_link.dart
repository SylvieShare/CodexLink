import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// App-scoped trust for the paired gateway. Never installs a system CA or
/// overrides certificate validation for unrelated hosts.
class HomeLink {
  HomeLink(this.home, this.remote, this.certificate, this.storageOrigin)
    : active = home {
    for (final uri in [home, ?remote]) {
      if (uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          !(uri.path.isEmpty || uri.path == '/')) {
        throw const FormatException('Некорректный адрес защищённого шлюза.');
      }
    }
    final der = base64Decode(certificate);
    if (der.isEmpty || der.length > 16384) {
      throw const FormatException('Некорректный сертификат.');
    }
    final encoded = base64Encode(der);
    final lines = <String>[
      for (var i = 0; i < encoded.length; i += 64)
        encoded.substring(i, (i + 64).clamp(0, encoded.length)),
    ];
    final pem =
        '-----BEGIN CERTIFICATE-----\n${lines.join('\n')}\n-----END CERTIFICATE-----\n';
    context.setTrustedCertificatesBytes(Uint8List.fromList(utf8.encode(pem)));
  }
  final Uri home;
  final Uri? remote;
  final String certificate, storageOrigin;
  final context = SecurityContext(withTrustedRoots: false);
  Uri active;
  static const store = FlutterSecureStorage();
  static HomeLink? paired;
  Future<Uri>? _selection;

  static HomeLink from(Map<String, dynamic> o, String fallback) => HomeLink(
    Uri.parse(o['url'] as String),
    o['remoteUrl'] is String ? Uri.parse(o['remoteUrl'] as String) : null,
    o['certificate'] as String,
    o['storageOrigin'] as String? ?? fallback,
  );
  static Future<void> restore() async {
    final raw = await store.read(key: 'paired_https_v1');
    paired = raw == null
        ? null
        : from(jsonDecode(raw) as Map<String, dynamic>, '');
  }

  Future<void> save() async {
    await store.write(
      key: 'paired_https_v1',
      value: jsonEncode({
        'url': home.origin,
        'remoteUrl': remote?.origin,
        'certificate': certificate,
        'storageOrigin': storageOrigin,
      }),
    );
    paired = this;
  }

  static Future<void> forget() async {
    await store.delete(key: 'paired_https_v1');
    paired = null;
  }

  bool matches(Uri u) =>
      u.scheme == 'https' &&
      (u.origin == home.origin || u.origin == remote?.origin);
  Uri route(Uri u) =>
      matches(u) ? u.replace(host: active.host, port: active.port) : u;
  HttpClient create() =>
      HttpClient(context: context)
        ..connectionTimeout = const Duration(seconds: 8);

  Future<Uri> select() => _selection ??= _choose().whenComplete(() {
    _selection = null;
  });
  Future<Uri> _choose() async {
    for (final u in [
      home,
      if (remote != null && remote!.origin != home.origin) remote!,
    ]) {
      final client = IOClient(create());
      try {
        final r = http.Request('GET', u.replace(path: '/health'))
          ..followRedirects = false;
        final response = await client
            .send(r)
            .timeout(Duration(seconds: u == home ? 2 : 6));
        if (response.statusCode == 200 &&
            (await response.stream.bytesToString().timeout(
                  const Duration(seconds: 3),
                )).trim() ==
                'ok') {
          return active = u;
        }
      } catch (_) {
        /* Try the other authenticated route. */
      } finally {
        client.close();
      }
    }
    throw const SocketException(
      'Защищённый шлюз недоступен. Проверьте Wi-Fi, VPN и доступность компьютера.',
    );
  }
}

/// One client for ordinary TLS and a separate, restricted trust store just for
/// the two endpoints of the paired gateway.
class GatewayHttpClient extends http.BaseClient {
  final _normal = IOClient();
  HomeLink? _profile;
  IOClient? _trusted;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) {
    final profile = HomeLink.paired;
    if (profile != null && profile.matches(r.url)) {
      if (!identical(profile, _profile)) {
        _trusted?.close();
        _trusted = IOClient(profile.create());
        _profile = profile;
      }
      r.followRedirects = false;
      return _trusted!.send(r);
    }
    return _normal.send(r);
  }

  @override
  void close() {
    _normal.close();
    _trusted?.close();
  }
}
