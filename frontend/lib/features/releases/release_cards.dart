import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/detail_field.dart';
import '../../core/theme.dart';
import 'release_cubit.dart';
import 'release_model.dart';

const _later = 'later';

String planLabel(String? plan) => switch (plan) {
      null => 'Not decided',
      _later => 'Later',
      _ => plan,
    };

/// The open release: what to test, what is still being built, and how to publish it.
class OpenReleaseCard extends StatelessWidget {
  const OpenReleaseCard({super.key, required this.project, required this.info});

  final String project;
  final ReleaseInfo info;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final toTest = info.checklist.where((c) => c.change != 'removed');
    final tested = toTest.where((c) => !c.needsTest).length;
    return _ReleaseCard(
      title: 'Release ${info.current}',
      trailing: toTest.isEmpty ? null : '$tested of ${toTest.length} tested',
      children: [
        if (info.error != null) _Line(info.error!, color: scheme.error),
        if (info.checklist.isEmpty && info.error == null)
          _Line('Nothing to test yet. Finished features appear here.', color: scheme.onSurfaceVariant),
        for (final c in info.checklist) _ChecklistRow(key: PageStorageKey('release:${c.id}'), change: c),
        if (info.building.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
            child: Text('Still being built', style: muted),
          ),
        for (final b in info.building)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                Expanded(child: Text(b.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
                const SizedBox(width: 12),
                PlanPicker(feature: b.id, info: info, started: true),
              ],
            ),
          ),
        for (final b in info.blockers) _Line(b, color: AppTheme.attention(scheme)),
        if (info.folder != null && info.checklist.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: DetailField('Test it in', info.folder!, copyable: true),
          ),
        if (info.isReady)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: DetailField('Publish it', 'helm release publish $project',
                copyable: true, note: 'All tested. Run this yourself in a terminal.'),
          ),
      ],
    );
  }
}

class _ChecklistRow extends StatelessWidget {
  const _ChecklistRow({super.key, required this.change});

  final ReleaseChange change;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = TextStyle(color: scheme.onSurfaceVariant);
    final removed = change.change == 'removed';
    return ExpansionTile(
      key: PageStorageKey('release-tile:${change.id}'),
      shape: const Border(),
      dense: true,
      visualDensity: VisualDensity.compact,
      tilePadding: const EdgeInsets.only(right: 8),
      childrenPadding: const EdgeInsets.fromLTRB(48, 0, 8, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      leading: removed
          ? const SizedBox(width: 40)
          : Tooltip(
              message: change.testedOn == null ? 'Tick when you tested it' : 'Tested on ${change.testedOn}',
              child: Checkbox(
                value: change.testedOn != null,
                onChanged: (v) =>
                    context.read<ReleaseCubit>().setTested(change.id, tested: v ?? false),
              ),
            ),
      title: Text(change.name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
      subtitle: Text(
        change.codeChanged ? 'Its code changed since you tested it' : change.problem,
        style: change.codeChanged ? TextStyle(color: AppTheme.attention(scheme)) : muted,
      ),
      trailing: Text(
        switch (change.change) { 'new' => 'New', 'changed' => 'Changed', _ => 'Removed' },
        style: muted,
      ),
      children: [
        if (change.howToUse.isNotEmpty) DetailField('How to use', change.howToUse, copyable: true),
        if (change.gap.isNotEmpty) DetailField('Note', change.gap),
      ],
    );
  }
}

/// Which release a feature goes into. "Not decided" means: the open one, when work starts.
class PlanPicker extends StatelessWidget {
  const PlanPicker({super.key, required this.feature, required this.info, this.started = false});

  final String feature;
  final ReleaseInfo info;

  /// Work has begun, so without a choice it is in the open release already.
  final bool started;

  @override
  Widget build(BuildContext context) {
    final plan = info.plan[feature] ?? (started ? info.current : null);
    return DropdownButton<String?>(
      value: plan,
      isDense: true,
      underline: const SizedBox.shrink(),
      style: Theme.of(context).textTheme.bodyMedium,
      items: [
        for (final v in {if (!started) null, ...info.options, plan})
          DropdownMenuItem(value: v, child: Text(planLabel(v))),
      ],
      onChanged: (v) => context.read<ReleaseCubit>().setPlan(feature, v),
    );
  }
}

/// What each published version changed, newest first.
class VersionsCard extends StatelessWidget {
  const VersionsCard({super.key, required this.versions});

  final List<Version> versions;

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return _ReleaseCard(
      title: 'Versions',
      children: [
        for (final v in versions)
          ExpansionTile(
            key: PageStorageKey('version:${v.version}'),
            shape: const Border(),
            dense: true,
            visualDensity: VisualDensity.compact,
            tilePadding: const EdgeInsets.symmetric(horizontal: 8),
            childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            title: Text(v.version, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: Text(
              v.changes.isEmpty ? 'Fixes and upkeep only' : v.changes.map((c) => c.name).join(', '),
              style: muted,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Text(v.date, style: muted),
            children: [
              for (final (kind, label) in const [
                ('new', 'New'),
                ('changed', 'Changed'),
                ('removed', 'Removed'),
              ])
                if (v.changes.any((c) => c.change == kind))
                  DetailField(
                    label,
                    [for (final c in v.changes) if (c.change == kind) '${c.name}: ${c.problem}']
                        .join('\n'),
                  ),
            ],
          ),
      ],
    );
  }
}

class _ReleaseCard extends StatelessWidget {
  const _ReleaseCard({required this.title, this.trailing, required this.children});

  final String title;
  final String? trailing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
              child: Row(
                children: [
                  Expanded(child: Text(title, style: theme.textTheme.titleMedium)),
                  if (trailing != null)
                    Text(trailing!,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.text, {required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
        child: Text(text, style: TextStyle(color: color)),
      );
}
