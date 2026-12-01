import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../platform/transport.dart' as transport;
import '../platform/home_link.dart';

typedef JsonMap = Map<String, dynamic>;
JsonMap asMap(dynamic value) =>
    value is Map<String, dynamic> ? value : <String, dynamic>{};
List<JsonMap> asMaps(dynamic value) => value is List
    ? value.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
    : <JsonMap>[];

class ApiError implements Exception {
  const ApiError(this.message, {this.status, this.code});
  final String message;
  final int? status;
  final String? code;
  @override
  String toString() => message;
}

class ApiClient {
  ApiClient({http.Client? client})
    : _client = client ?? transport.createClient();
  final http.Client _client;
  Uri base = Uri.parse('http://127.0.0.1:47821');
  final _icons = <Uri, Future<Uint8List>>{};
  String? _token;
  String? get token => _token;
  set token(String? value) {
    if (_token != value) _icons.clear();
    _token = value;
  }


  void configure(String address, String? secret) {
    final uri = Uri.tryParse(address.trim());
    if (uri == null ||
        !uri.hasAuthority ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const ApiError('Введите полный адрес сервера, например https://адрес-компьютера');
    }
    base = Uri.parse(uri.origin);
    token = secret;
  }

  HomeLink? get homeLink {
    final link=HomeLink.paired;
    return link!=null && link.matches(base) ? link : null;
  }
  String get storageOrigin => homeLink?.storageOrigin ?? base.origin;
  Uri get activeEndpoint => homeLink?.active ?? base;
  Future<void> chooseRoute() async { await homeLink?.select(); }

  Uri uri(String path, [Map<String, String>? query]) =>
      base.replace(path: path, queryParameters: query);
  Map<String, String> get headers => {
    'Content-Type': 'application/json',
    if (token != null) 'Authorization': 'Bearer $token',
  };

  Future<dynamic> request(
    String method,
    String path, {
    JsonMap? body,
    Map<String, String>? query,
  }) async {
    final request = http.Request(method, transport.gatewayRoute(uri(path, query)))
      ..headers.addAll(headers);
    if (body != null || method == 'POST' || method == 'PUT') {
      request.body = jsonEncode(body ?? {});
    }
    final response = await http.Response.fromStream(
      await _client.send(request).timeout(const Duration(seconds: 75)),
    );
    return decode(response);
  }

  Future<void> saveAppearance(String projectId, {String? color, Uint8List? image, bool resetIcon = false}) async {
    final request = http.MultipartRequest('POST', transport.gatewayRoute(uri('/api/projects/${Uri.encodeComponent(projectId)}/appearance')));
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    if (color != null) request.fields['color'] = color;
    if (resetIcon) request.fields['resetIcon'] = 'true';
    if (image != null) request.files.add(http.MultipartFile.fromBytes('icon', image, filename: 'icon.png'));
    decode(await http.Response.fromStream(await _client.send(request).timeout(const Duration(seconds: 30))));
  }

  static dynamic decode(http.Response response) {
    dynamic data;
    if (response.bodyBytes.isNotEmpty) {
      try {
        data = jsonDecode(utf8.decode(response.bodyBytes));
      } on FormatException {
        throw ApiError(
          'Сервер вернул некорректный ответ (${response.statusCode}). Проверьте адрес и настройки прокси.',
          status: response.statusCode,
        );
      }
    }
    if (response.statusCode >= 400) {
      final problem = asMap(data);
      throw ApiError(
        problem['detail'] as String? ?? 'Не удалось выполнить запрос (${response.statusCode})',
        status: response.statusCode,
        code: problem['code'] as String?,
      );
    }
    return data;
  }

  Future<void> login(String secret) async {
    token = secret;
    await request('GET', '/api/status');
    await transport.saveToken(secret);
  }

  Future<http.StreamedResponse> openPackage(Uri source,Future<void> abort) {
    final endpoint = switch (source.pathSegments) {
      ['api', 'attachments', final id] || ['api', 'threads', final id, 'file'] =>
        id.isNotEmpty && !id.contains('/') && !id.contains('\\'),
      _ => false,
    };
    if (!source.hasAuthority || source.userInfo.isNotEmpty ||
        !{'http','https'}.contains(source.scheme) || source.origin != base.origin || !endpoint) {
      throw const ApiError('Можно установить только APK из вложений или рабочей папки чата.');
    }
    final r=http.AbortableRequest('GET',transport.gatewayRoute(source),abortTrigger:abort)..followRedirects=false;
    if(token!=null)r.headers['Authorization']='Bearer $token';
    return _client.send(r).timeout(const Duration(seconds:30));
  }

  Future<http.StreamedResponse> openImage(Uri source, {required bool local, required Future<void> abort}) {
    if (!{'https','http'}.contains(source.scheme) || source.host.isEmpty ||
        (local && source.origin != base.origin)) {
      throw const ApiError('Недопустимый адрес изображения.');
    }
    final request = http.AbortableRequest('GET', local ? transport.gatewayRoute(source) : source, abortTrigger: abort);
    if (local) {
      request.followRedirects = false;
      if (token != null) request.headers['Authorization'] = 'Bearer $token';
    }
    return _client.send(request).timeout(const Duration(seconds: 30));
  }

  Future<Uint8List> projectIcon(String id, String revision) {
    final url = uri('/api/projects/${Uri.encodeComponent(id)}/icon', {'v': revision});
    final cached = _icons.remove(url);
    if (cached != null) return _icons[url] = cached;
    if (_icons.length >= 32) _icons.remove(_icons.keys.first);
    late final Future<Uint8List> result;
    result = getFile(url).then((response) => response.bodyBytes).catchError((Object error) {
      if (identical(_icons[url], result)) _icons.remove(url);
      throw error;
    });
    return _icons[url] = result;
  }

  Future<http.Response> getFile(Uri uri) async {
    if (uri.origin != base.origin) throw const ApiError('Адрес файла должен принадлежать подключённому шлюзу.');
    final response = await _client.get(transport.gatewayRoute(uri), headers: headers);
    if (response.statusCode >= 400) decode(response);
    return response;
  }

  WebSocketChannel events(String? epoch, int after) {
    final endpoint = uri('/api/events', {
      'epoch': epoch ?? '',
      'after': '$after',
    });
    return transport.openSocket(
      transport.gatewayRoute(endpoint).replace(scheme: base.scheme == 'https' ? 'wss' : 'ws'),
      token,
    );
  }

  void close() => _client.close();
}
