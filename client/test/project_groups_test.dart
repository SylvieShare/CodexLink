import 'package:codex_link/data/project_groups.dart';
import 'package:codex_link/ui/usage_panels.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('elapsed time uses the actual reset, including across timezone changes', () {
    final reset = DateTime.utc(2026, 12, 3, 17);
    final week = {'windowDurationMins':10080,'resetsAt':reset.millisecondsSinceEpoch ~/ 1000};
    expect(elapsedWeekPercent(week,reset.subtract(const Duration(days:8))),0);
    expect(elapsedWeekPercent(week,reset.subtract(const Duration(hours:84)).toLocal()),50);
    expect(elapsedWeekPercent(week,reset.add(const Duration(hours:1))),100);
    expect(elapsedWeekPercent({},reset),isNull);
  });
  test('duplicate native projects and legacy directories share one block', () {
    final catalog = ProjectGroups([
      {
        'id': 'tac',
        'name': 'TAC',
        'roots': [
          {'path': r'C:\Projects\tacshare'},
          {'path': r'C:\Projects\dndshare'},
        ],
      },
      {
        'id': 'h1',
        'name': 'havenShare',
        'roots': [
          {'path': r'C:\Projects\havenShare'},
        ],
      },
      {
        'id': 'd',
        'name': 'dndshare',
        'roots': [
          {'path': r'C:\Projects\dndshare'},
        ],
      },
      {
        'id': 'h2',
        'name': 'HavenShare',
        'roots': [
          {'path': 'c:/projects/havenshare/'},
        ],
      },
      {
        'id': 'other',
        'name': 'havenShare',
        'roots': [
          {'path': '/srv/other'},
        ],
      },
    ]);
    final rows = [
      {'id': 'one', 'projectId': 'h2', 'cwd': r'C:\Projects\other'},
      {'id': 'two', 'cwd': r'C:\Projects\havenshare\worktrees\one'},
      {'id': 'three', 'projectId': 'h1'},
      {'id': 'four', 'cwd': r'C:\mnt\c\Projects\dndshare'},
      {'id': 'five', 'cwd': '/mnt/c/projects/dndshare'},
      {'id': 'six', 'projectId': 'tac', 'cwd': r'C:\Projects\dndshare'},
      {'id': 'seven', 'cwd': '/srv/other'},
      {'id': 'eight', 'cwd': r'C:\Projects\havenshare-copy'},
    ];
    expect(catalog.uniqueProjects, hasLength(4));
    final entries = catalog.entries(rows, {});
    final h = catalog.forThread(rows.first);
    expect(
      entries
          .where((e) => e.group == h && e.thread != null)
          .map((e) => e.thread!['id']),
      ['one', 'two', 'three'],
    );
    expect(catalog.forThread(rows[3]).name, 'dndshare');
    expect(catalog.forThread(rows[4]), catalog.forThread(rows[3]));
    expect(catalog.forThread(rows[5]).name, 'TAC');
    expect(catalog.forThread(rows[6]), isNot(h));
    expect(catalog.forThread(rows[7]).name, 'Без проекта');
    expect(
      catalog.entries(rows, {h.key}).where((e) => e.group == h).single.thread,
      isNull,
    );
  });
  test(
    'weekly indicator uses the account bucket and the actual window length',
    () {
      final main = {
        'windowDurationMins': 10080,
        'usedPercent': 32,
        'resetsAt': 1900000000,
      };
      final short = {'windowDurationMins': 300, 'usedPercent': 90};
      expect(
        weeklyQuota({
          'rateLimits': {
            'rateLimits': {'primary': main},
          },
        }),
        main,
      );
      expect(
        weeklyQuota({
          'rateLimits': {
            'rateLimitsByLimitId': {
              'other': {'primary': short},
              'codex': {'primary': short, 'secondary': main},
            },
          },
        }),
        main,
      );
      expect(
        weeklyQuota({
          'rateLimits': {
            'rateLimits': {'limitId': 'other', 'primary': main},
          },
        }),
        isEmpty,
      );
      expect(
        weeklyQuota({
          'rateLimits': {
            'rateLimits': {'secondary': short},
          },
        }),
        isEmpty,
      );
    },
  );
}
