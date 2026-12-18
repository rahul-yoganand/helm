import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../core/api_client.dart';
import '../../core/theme.dart';
import 'ideas_bloc.dart';
import 'ideas_event.dart';
import 'ideas_model.dart';
import 'ideas_repository.dart';
import 'ideas_state.dart';
import 'overview.dart';

const _groups = {'built': 'Ready', 'unfinished': 'Unfinished', 'planned': 'Planned'};

const _statusLabels = {
  'built': 'Ready',
  'partial': 'Partly done',
  'unmerged': 'Not merged',
  'planned': 'Planned',
};

/// Helm's home: an overview of the projects. Picking one, or searching, lists its ideas:
/// "did I already solve this, where is it, and how do I use it?"
class IdeasScreen extends StatefulWidget {
  const IdeasScreen({super.key, this.initialProject, this.repository});

  final String? initialProject;
  final IdeasRepository? repository; // injected in tests

  @override
  State<IdeasScreen> createState() => _IdeasScreenState();
}

class _IdeasScreenState extends State<IdeasScreen> {
  late final IdeasBloc _bloc;
  late final AppLifecycleListener _lifecycle;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _bloc = IdeasBloc(
      widget.repository ?? IdeasRepository(context.read<ApiClient>()),
      initialFilter: IdeasFilter(project: widget.initialProject),
    )..add(const IdeasRequested());
    // Agents edit features.json while Helm is in the background.
    _lifecycle = AppLifecycleListener(onResume: () => _bloc.add(const IdeasRequested()));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _search.dispose();
    _bloc.close();
    super.dispose();
  }

  // The open project lives in the URL, so the browser's back button and reload work.
  @override
  void didUpdateWidget(IdeasScreen old) {
    super.didUpdateWidget(old);
    if (old.initialProject != widget.initialProject) _show(widget.initialProject);
  }

  void _show(String? project) {
    _search.clear();
    _bloc.add(IdeasFilterChanged(IdeasFilter(project: project)));
  }

  void _toOverview() => widget.initialProject == null ? _show(null) : context.go('/ideas');

  @override
  Widget build(BuildContext context) {
    return BlocProvider.value(
      value: _bloc,
      child: Scaffold(
        body: BlocConsumer<IdeasBloc, IdeasState>(
          listenWhen: (_, s) => s is IdeasLoaded && s.actionError != null,
          listener: (context, state) => ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text((state as IdeasLoaded).actionError!))),
          builder: (context, state) => switch (state) {
            IdeasLoading() => const Center(child: CircularProgressIndicator()),
            IdeasError(:final message) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(message, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () => _bloc.add(const IdeasRequested()),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            IdeasLoaded() => _IdeasView(
                state: state,
                search: _search,
                onBack: _toOverview,
                onRefresh: () => _bloc.add(const IdeasRequested()),
              ),
          },
        ),
      ),
    );
  }
}

class _IdeasView extends StatelessWidget {
  const _IdeasView({
    required this.state,
    required this.search,
    required this.onBack,
    required this.onRefresh,
  });

  static const _maxWidth = 1080.0;

  final IdeasLoaded state;
  final TextEditingController search;
  final VoidCallback onBack;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final errors = state.info.errors;
    final visible = state.visible;
    final project = state.filter.project;
    return LayoutBuilder(builder: (context, size) {
      // Padding rather than a fixed-width box, so the page scrolls from anywhere.
      final gutter = max(24.0, (size.maxWidth - _maxWidth) / 2);
      final sides = EdgeInsets.symmetric(horizontal: gutter);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: sides.copyWith(top: 28, bottom: 20),
            child: _Header(state: state, onBack: onBack, onRefresh: onRefresh),
          ),
          Padding(
            padding: sides,
            child: TextField(
              controller: search,
              autofocus: true,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search, size: 20),
                hintText: project == null
                    ? 'Have I already solved this? Search all projects'
                    : 'Search in $project',
                filled: true,
                fillColor: scheme.surfaceContainerLow,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: scheme.outline),
                ),
              ),
              onChanged: (v) {
                final bloc = context.read<IdeasBloc>();
                bloc.add(IdeasFilterChanged(bloc.currentFilter.withQuery(v)));
              },
            ),
          ),
          if (errors.isNotEmpty)
            Padding(
              padding: sides.copyWith(top: 12),
              child: Text(
                [for (final e in errors.entries) '${e.key} is not shown: ${e.value}'].join('\n'),
                style: TextStyle(color: scheme.error),
              ),
            ),
          if (state.filter.isEmpty)
            Expanded(
              child: Overview(
                info: state.info,
                gutter: gutter,
                onOpen: (id) => context.go('/ideas?project=${Uri.encodeQueryComponent(id)}'),
              ),
            )
          else ...[
            Padding(
              padding: sides.copyWith(top: 16, bottom: 8),
              child: _Filters(filter: state.filter),
            ),
            Expanded(
              child: visible.isEmpty
                  ? const Center(
                      child: Text(
                        'Nothing matches. Try other words, or clear the filters.',
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ListView.separated(
                      padding: sides.copyWith(bottom: 32),
                      itemCount: visible.length,
                      separatorBuilder: (_, __) => const Divider(),
                      itemBuilder: (context, i) => _IdeaRow(
                        key: PageStorageKey('${visible[i].project}/${visible[i].id}'),
                        idea: visible[i],
                        showProject: project == null,
                      ),
                    ),
            ),
          ],
        ],
      );
    });
  }
}

/// Where you are, and one line about it.
class _Header extends StatelessWidget {
  const _Header({required this.state, required this.onBack, required this.onRefresh});

  final IdeasLoaded state;
  final VoidCallback onBack;
  final VoidCallback onRefresh;

  (String, String) _titles() {
    final filter = state.filter;
    final shown = state.visible.length;
    final ideas = shown == 1 ? '1 idea' : '$shown ideas';
    if (filter.isEmpty) return ('Projects', 'Most recently worked on first');
    if (filter.project == null) return ('Search', '$ideas found in all projects');
    final testable =
        state.info.ideas.where((i) => i.project == filter.project && i.canBeTested);
    final tested = testable.where((i) => i.testedOn != null).length;
    return (filter.project!, '$ideas, you tested $tested of ${testable.length}');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (title, subtitle) = _titles();
    return Row(
      children: [
        if (!state.filter.isEmpty) ...[
          IconButton(
            tooltip: 'All projects',
            icon: const Icon(Icons.arrow_back),
            onPressed: onBack,
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
              Text(subtitle,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Refresh',
          icon: const Icon(Icons.refresh, size: 20),
          onPressed: onRefresh,
        ),
        TextButton(onPressed: () => context.go('/'), child: const Text('Task boards')),
      ],
    );
  }
}

class _Filters extends StatelessWidget {
  const _Filters({required this.filter});

  final IdeasFilter filter;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget chip(String label, {required bool selected, required IdeasFilter Function(bool) to}) =>
        FilterChip(
          label: Text(label),
          selected: selected,
          showCheckmark: false,
          shape: const StadiumBorder(),
          side: BorderSide(color: selected ? scheme.onSurface : scheme.outlineVariant),
          selectedColor: scheme.onSurface,
          labelStyle: TextStyle(color: selected ? scheme.surface : scheme.onSurface),
          onSelected: (on) => context.read<IdeasBloc>().add(IdeasFilterChanged(to(on))),
        );

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final g in _groups.entries)
          chip(g.value,
              selected: filter.group == g.key,
              to: (on) => filter.withGroup(on ? g.key : null)),
        chip('Not tested', selected: filter.untestedOnly, to: filter.withUntestedOnly),
      ],
    );
  }
}

class _IdeaRow extends StatelessWidget {
  const _IdeaRow({super.key, required this.idea, required this.showProject});

  final Idea idea;
  final bool showProject;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = TextStyle(color: scheme.onSurfaceVariant);
    final unfinished = idea.isIn('unfinished');
    return ExpansionTile(
      key: PageStorageKey('tile:${idea.project}/${idea.id}'),
      shape: const Border(),
      tilePadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 20),
      title: Text(idea.name, style: const TextStyle(fontWeight: FontWeight.w600)),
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
          const SizedBox(width: 12),
          Text(
            _statusLabels[idea.status] ?? idea.status,
            style: unfinished
                ? TextStyle(color: AppTheme.attention(scheme), fontWeight: FontWeight.w600)
                : muted,
          ),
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
