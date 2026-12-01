import 'dart:convert';

import 'api_client.dart';

typedef ChatGroup = ({String key, String name});
typedef ChatListEntry = ({ChatGroup group, JsonMap? thread});

String _pathKey(String value) {
  var path = value.replaceAll('\\', '/');
  if (path.startsWith('//?/UNC/')) path = '//${path.substring(8)}';
  if (path.startsWith('//?/')) path = path.substring(4);
  if (path.length > 1) path = path.replaceFirst(RegExp(r'/+$'), '');
  if (path.startsWith('//') || RegExp(r'^[a-zA-Z]:').hasMatch(path)) {
    return path.toLowerCase();
  }
  return path;
}

String _mountedWindowsPath(String path) {
  final match = RegExp(
    r'^(?:[a-z]:)?/mnt/([a-z])(?:/(.*))?$',
    caseSensitive: false,
  ).firstMatch(path);
  return match == null ? path : _pathKey('${match[1]}:/${match[2] ?? ''}');
}

class ProjectGroups {
  ProjectGroups(this.projects) {
    for (final project in projects) {
      final id = project['id'] as String?;
      if (id == null) continue;
      final name = project['name'] as String? ?? 'Без названия';
      final paths = asMaps(project['roots'])
          .map((root) => root['path'])
          .whereType<String>()
          .map(_pathKey)
          .where((p) => p.isNotEmpty)
          .toList();
      final sorted = paths.toSet().toList()..sort();
      final key = sorted.isEmpty
          ? 'id:$id'
          : jsonEncode([name.trim().toLowerCase(), sorted]);
      final canonical = _byKey[key] ?? project;
      final group = (
        key: key,
        name:
            asMap(canonical['appearance'])['displayName'] as String? ??
            canonical['name'] as String? ??
            name,
      );
      _byId[id] = group;
      if (_byKey.containsKey(key)) continue;
      _byKey[key] = project;
      for (final (index, path) in paths.indexed) {
        _roots.add((path: path, primary: index == 0, group: group));
      }
    }
  }

  final List<JsonMap> projects;
  final _byKey = <String, JsonMap>{};
  final _byId = <String, ChatGroup>{};
  final _roots = <({String path, bool primary, ChatGroup group})>[];
  late final List<JsonMap> uniqueProjects = _byKey.values.toList(
    growable: false,
  );

  JsonMap? projectFor(ChatGroup group) => _byKey[group.key];

  ChatGroup? _matchPath(String path) {
    int length = -1;
    var primary = false;
    ChatGroup? best;
    for (final root in _roots) {
      final prefix = root.path.endsWith('/') ? root.path : '${root.path}/';
      if (path != root.path && !path.startsWith(prefix)) continue;
      if (root.path.length < length) continue;
      if (root.path.length == length) {
        if (primary && !root.primary) continue;
        if (primary == root.primary) {
          if (best != root.group) best = null;
          continue;
        }
      }
      length = root.path.length;
      primary = root.primary;
      best = root.group;
    }
    return best;
  }

  ChatGroup forThread(JsonMap thread) {
    final native = _byId[thread['projectId']];
    if (native != null) return native;
    final path = _pathKey(thread['cwd'] as String? ?? '');
    final matched = _matchPath(path);
    if (matched != null) return matched;
    final mounted = _mountedWindowsPath(path);
    if (mounted != path) {
      final fromMount = _matchPath(mounted);
      if (fromMount != null) return fromMount;
    }
    return (key: 'unassigned', name: 'Без проекта');
  }

  List<ChatListEntry> entries(List<JsonMap> threads, Set<String> collapsed) {
    final groups = <ChatGroup, List<JsonMap>>{};
    for (final thread in threads) {
      groups.putIfAbsent(forThread(thread), () => []).add(thread);
    }
    return [
      for (final entry in groups.entries) ...[
        (group: entry.key, thread: null),
        if (!collapsed.contains(entry.key.key))
          for (final thread in entry.value) (group: entry.key, thread: thread),
      ],
    ];
  }
}
