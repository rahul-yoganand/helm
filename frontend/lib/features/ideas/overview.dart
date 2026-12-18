import 'package:flutter/material.dart';

import '../../core/theme.dart';
import 'ideas_model.dart';

/// "Today", "3 days ago": by calendar day, which is how people remember work.
String workedAgo(DateTime? at, {DateTime? now}) {
  if (at == null) return 'Not started';
  final today = now ?? DateTime.now();
  final days = DateTime.utc(today.year, today.month, today.day)
      .difference(DateTime.utc(at.year, at.month, at.day))
      .inDays;
  if (days <= 0) return 'Today';
  if (days == 1) return 'Yesterday';
  if (days < 14) return '$days days ago';
  if (days < 60) return '${days ~/ 7} weeks ago';
  return '${days ~/ 30} months ago';
}

/// One small card per project, most recently worked on first.
class Overview extends StatelessWidget {
  const Overview({super.key, required this.info, required this.gutter, required this.onOpen});

  final IdeasInfo info;
  final double gutter;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    if (info.projects.isEmpty) {
      return const Center(
        child: Text('No projects yet.\nAdd one with `helm register <repo>`.',
            textAlign: TextAlign.center),
      );
    }
    final never = DateTime.fromMillisecondsSinceEpoch(0);
    final projects = [...info.projects]
      ..sort((a, b) => (b.lastWorked ?? never).compareTo(a.lastWorked ?? never));
    return GridView(
      padding: EdgeInsets.fromLTRB(gutter, 16, gutter, 32),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 360,
        mainAxisExtent: 132,
        mainAxisSpacing: 16,
        crossAxisSpacing: 16,
      ),
      children: [
        for (final p in projects)
          _ProjectCard(
            project: p,
            ideas: [for (final i in info.ideas) if (i.project == p.id) i],
            onTap: () => onOpen(p.id),
          ),
      ],
    );
  }
}

class _ProjectCard extends StatelessWidget {
  const _ProjectCard({required this.project, required this.ideas, required this.onTap});

  final ProjectSummary project;
  final List<Idea> ideas;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    int count(String group) => ideas.where((i) => i.isIn(group)).length;
    final unfinished = count('unfinished');
    final planned = count('planned');

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(project.id,
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                  ),
                  Text(workedAgo(project.lastWorked), style: muted),
                ],
              ),
              const SizedBox(height: 4),
              Text(project.summary,
                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
              const Spacer(),
              // Zeros are left out: only what exists is worth reading.
              Text.rich(
                TextSpan(children: [
                  TextSpan(text: '${count('built')} ready'),
                  if (unfinished > 0)
                    TextSpan(
                        text: '     $unfinished unfinished',
                        style: TextStyle(
                            color: AppTheme.attention(scheme), fontWeight: FontWeight.w600)),
                  if (planned > 0)
                    TextSpan(
                        text: '     $planned planned',
                        style: TextStyle(color: scheme.onSurfaceVariant)),
                ]),
                style: theme.textTheme.bodyMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
