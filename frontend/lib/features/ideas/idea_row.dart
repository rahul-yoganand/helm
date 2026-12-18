import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/theme.dart';
import 'ideas_bloc.dart';
import 'ideas_event.dart';
import 'ideas_model.dart';

const _statusLabels = {
  'built': 'Ready',
  'partial': 'Partly done',
  'unmerged': 'Not merged',
  'planned': 'Planned',
};

/// One idea: what it is and solves; open it for how to use it and where it lives.
class IdeaRow extends StatelessWidget {
  const IdeaRow(
      {super.key, required this.idea, this.showProject = false, this.compact = false});

  final Idea idea;
  final bool showProject;

  /// Tighter, and silent about what needs no attention: for a page of many ideas.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = TextStyle(color: scheme.onSurfaceVariant);
    final unfinished = idea.isIn('unfinished');
    return ExpansionTile(
      key: PageStorageKey('tile:${idea.project}/${idea.id}'),
      shape: const Border(),
      dense: compact,
      visualDensity: compact ? VisualDensity.compact : null,
      tilePadding: EdgeInsets.symmetric(horizontal: 8, vertical: compact ? 0 : 4),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 20),
      title: Text(idea.name,
          style: TextStyle(fontSize: compact ? 14 : null, fontWeight: FontWeight.w600)),
      subtitle: Text(idea.problem, style: muted),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (idea.testedOn != null)
            Tooltip(
              message: 'You tested this on ${idea.testedOn}',
              child: Icon(Icons.check, size: 18, color: scheme.onSurfaceVariant),
            ),
          if (showProject) ...[
            const SizedBox(width: 12),
            Text(idea.project, style: muted),
          ],
          if (!compact || unfinished) ...[
            const SizedBox(width: 12),
            Text(
              _statusLabels[idea.status] ?? idea.status,
              style: unfinished
                  ? TextStyle(color: AppTheme.attention(scheme), fontWeight: FontWeight.w600)
                  : muted,
            ),
          ],
        ],
      ),
      children: [
        if (idea.gap.isNotEmpty) _Field('Note', idea.gap),
        if (idea.howToUse.isNotEmpty) _Field('How to use', idea.howToUse, copyable: true),
        if (idea.surfaces.isNotEmpty) _Field('Available in', idea.surfaces.join(', ')),
        if (idea.where.isNotEmpty) _Field('Code', idea.where.join('\n')),
        if (idea.tasks.isNotEmpty) _Field('Tasks', idea.tasks.join(', ')),
        if (idea.canBeTested)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: idea.testedOn != null,
            title: Text(idea.testedOn == null
                ? 'I tested this and it works'
                : 'Tested on ${idea.testedOn}'),
            onChanged: (v) =>
                context.read<IdeasBloc>().add(IdeaTestedToggled(idea, tested: v ?? false)),
          ),
      ],
    );
  }
}

class _Field extends StatelessWidget {
  const _Field(this.label, this.value, {this.copyable = false});

  final String label;
  final String value;
  final bool copyable;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(label, style: Theme.of(context).textTheme.labelLarge),
          ),
          // Not SelectableText: its inner scrollable reads the tile's PageStorage slot
          // (a bool) as a scroll offset and throws.
          Expanded(child: SelectionArea(child: Text(value))),
          if (copyable)
            IconButton(
              tooltip: 'Copy',
              icon: const Icon(Icons.copy, size: 18),
              onPressed: () => Clipboard.setData(ClipboardData(text: value)),
            ),
        ],
      ),
    );
  }
}
