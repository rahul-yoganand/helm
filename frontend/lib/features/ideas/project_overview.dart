import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../releases/release_cards.dart';
import '../releases/release_cubit.dart';
import 'idea_row.dart';
import 'ideas_model.dart';

/// Everything one project can do, by area, on as few screens as possible. Ideas that are
/// only planned come last, apart, so they can't be mistaken for something that exists.
class ProjectOverview extends StatelessWidget {
  const ProjectOverview({super.key, required this.ideas, required this.gutter});

  static const _twoColumns = 720.0;

  final List<Idea> ideas;
  final double gutter;

  @override
  Widget build(BuildContext context) {
    final release = context.watch<ReleaseCubit>().state;
    final info = release.info;
    final areas = <String, List<Idea>>{};
    for (final i in ideas) {
      if (!i.isIn('planned')) (areas[i.group] ??= []).add(i);
    }
    final planned = [for (final i in ideas) if (i.isIn('planned')) i];
    final sections = [
      for (final a in areas.entries) _Area(title: a.key, ideas: a.value),
      if (planned.isNotEmpty) _Area(title: 'Planned, not built yet', ideas: planned),
    ];
    return LayoutBuilder(builder: (context, size) {
      final wide = size.maxWidth - 2 * gutter >= _twoColumns;
      final columns = wide ? _split(sections) : [sections];
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 32),
        child: Column(
          children: [
            if (info?.current != null) OpenReleaseCard(project: release.project!, info: info!),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (n, column) in columns.indexed) ...[
                  if (n > 0) const SizedBox(width: 16),
                  Expanded(child: Column(children: column)),
                ],
              ],
            ),
            if (info != null && info.released.isNotEmpty) VersionsCard(versions: info.released),
          ],
        ),
      );
    });
  }

  /// Each area goes to the shorter column, so both end at about the same height.
  static List<List<_Area>> _split(List<_Area> sections) {
    final columns = [<_Area>[], <_Area>[]];
    final heights = [0, 0];
    for (final s in sections) {
      final to = heights[0] <= heights[1] ? 0 : 1;
      columns[to].add(s);
      heights[to] += s.ideas.length + 1; // +1 for the title
    }
    return columns;
  }
}

class _Area extends StatelessWidget {
  const _Area({required this.title, required this.ideas});

  final String title;
  final List<Idea> ideas;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 16, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 8, bottom: 4),
              child: Text(title, style: Theme.of(context).textTheme.titleMedium),
            ),
            for (final i in ideas)
              IdeaRow(key: PageStorageKey('${i.project}/${i.id}'), idea: i, compact: true),
          ],
        ),
      ),
    );
  }
}
