import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';

/// Combines live turn events with the gateway journal after a disconnect.
/// Only identifiers, read times and the journal cursor are stored on the phone.
class CompletionBadges {
  final _unread = <String, String>{};
  final _seen = <String>{};
  final _viewed = <String, int>{};
  SharedPreferences? _prefs;
  String? _key, _epoch;
  int? _cursor;
  int _generation = 0;
  Future<void>? _sync;
  bool has(String thread) => _unread.containsKey(thread);

  void attach(SharedPreferences prefs, String scope) {
    final key = 'completion_badges.$scope';
    if (key == _key) return;
    reset();
    _key = key;
    _prefs = prefs;
    final raw = prefs.getString(key);
    if (raw == null) return;
    try {
      final data = asMap(jsonDecode(raw));
      _unread.addAll(asMap(data['unread']).cast<String, String>());
      _viewed.addAll(asMap(data['viewed']).cast<String, int>());
      _seen.addAll((data['seen'] as List? ?? []).whereType<String>());
      _epoch = data['epoch'] as String?;
      _cursor = data['cursor'] as int?;
    } on FormatException {
      _save();
    }
  }

  bool viewed(String thread) {
    _viewed.remove(thread);
    _viewed[thread] = DateTime.now().millisecondsSinceEpoch;
    while (_viewed.length > 1024) {
      _viewed.remove(_viewed.keys.first);
    }
    final changed = _unread.remove(thread) != null;
    _save();
    return changed;
  }

  bool record(
    String thread,
    String turn,
    String status, {
    String? visible,
    DateTime? completed,
  }) {
    if ((status != 'completed' && status != 'failed') ||
        thread.isEmpty ||
        turn.isEmpty) {
      return false;
    }
    final id = '$thread:$turn';
    if (!_seen.add(id)) return false;
    while (_seen.length > 512) {
      _seen.remove(_seen.first);
    }
    final since = _viewed[thread];
    if (visible != thread &&
        (since == null ||
            completed == null ||
            since < completed.millisecondsSinceEpoch)) {
      _unread[thread] = id;
    }
    _save();
    return true;
  }

  Future<void> sync(
    ApiClient api,
    String? Function() visible,
    void Function() changed,
  ) {
    final generation = _generation;
    return _sync ??= _read(api, visible, changed, generation).whenComplete(() {
      if (generation == _generation) _sync = null;
    });
  }

  Future<void> _read(
    ApiClient api,
    String? Function() visible,
    void Function() changed,
    int generation,
  ) async {
    final batch = asMap(
      await api.request(
        'GET',
        '/api/notifications',
        query: {'epoch': ?_epoch, if (_cursor != null) 'after': '$_cursor'},
      ),
    );
    if (generation != _generation) return;
    var dirty = false;
    for (final n in asMaps(batch['items'])) {
      final id = n['threadId'], turn = n['turnId'], status = n['status'];
      if (id is String && turn is String && status is String) {
        dirty =
            record(
              id,
              turn,
              status,
              visible: visible(),
              completed: DateTime.tryParse(n['completedAt'] as String? ?? ''),
            ) ||
            dirty;
      }
    }
    _epoch = batch['epoch'] as String?;
    _cursor = batch['cursor'] as int?;
    _save();
    if (dirty) changed();
  }

  void _save() {
    final prefs = _prefs, key = _key;
    if (prefs != null && key != null) {
      unawaited(
        prefs.setString(
          key,
          jsonEncode({
            'unread': _unread,
            'seen': _seen.toList(),
            'viewed': _viewed,
            'epoch': _epoch,
            'cursor': _cursor,
          }),
        ),
      );
    }
  }

  void reset() {
    _generation++;
    _sync = null;
    _prefs = null;
    _key = null;
    _epoch = null;
    _cursor = null;
    _unread.clear();
    _seen.clear();
    _viewed.clear();
  }
}
