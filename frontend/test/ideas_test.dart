import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:helm/core/api_client.dart';
import 'package:helm/features/ideas/ideas_model.dart';
import 'package:helm/features/ideas/ideas_repository.dart';
import 'package:helm/features/ideas/ideas_screen.dart';
import 'package:helm/features/ideas/overview.dart';
import 'package:helm/features/releases/release_model.dart';
import 'package:helm/features/releases/release_repository.dart';

class _FakeRepository extends IdeasRepository {
  _FakeRepository({this.failTick = false}) : super(ApiClient());

  final bool failTick;
  final ticks = <String, bool>{};

  @override
  Future<IdeasInfo> fetchIdeas() async => IdeasInfo(projects: [
        const ProjectSummary(id: 'gem', summary: 'Blocks apps'),
        ProjectSummary(id: 'faah', summary: 'Makes videos', lastWorked: DateTime.now()),
      ], ideas: const [
        Idea(
          project: 'faah',
          id: 'ai-tagging',
          group: 'AI tools',
          name: 'AI director',
          status: 'partial',
          problem: 'Faah picks weak clips',
          howToUse: 'faah ai tag footage/',
          gap: 'No Studio screen',
        ),
        Idea(project: 'gem', id: 'focus', group: 'Focus', name: 'Focus sessions', status: 'built'),
        Idea(project: 'faah', id: 'story', group: 'Story tools', name: 'Story director', status: 'planned'),
      ], errors: const {
        'helm': 'no features.json',
      });

  @override
  Future<String?> setTested(Idea idea, {required bool tested}) async {
    if (failTick) throw Exception('backend down');
    ticks[idea.id] = tested;
    return tested ? '2026-01-02' : null;
  }
}

/// No releases unless given one; a tick or a choice changes it like the backend would.
class _FakeReleases extends ReleaseRepository {
  _FakeReleases([this.info]) : super(ApiClient());

  ReleaseInfo? info;

  ReleaseInfo _copy({Map<String, String>? plan, List<ReleaseChange>? checklist}) => ReleaseInfo(
        current: info!.current,
        options: info!.options,
        building: info!.building,
        released: info!.released,
        plan: plan ?? info!.plan,
        checklist: checklist ?? info!.checklist,
      );

  @override
  Future<ReleaseInfo?> fetch(String project) async => project == 'faah' ? info : null;

  @override
  Future<ReleaseInfo?> setTested(String project, String feature, {required bool tested}) async =>
      info = _copy(checklist: [
        for (final c in info!.checklist)
          ReleaseChange(
              id: c.id,
              name: c.name,
              change: c.change,
              howToUse: c.howToUse,
              testedOn: c.id == feature ? (tested ? '2026-01-02' : null) : c.testedOn),
      ]);

  @override
  Future<ReleaseInfo?> setPlan(String project, String feature, String? version) async {
    if (version == 'v1.0.1') throw Exception('refused');
    return info = _copy(plan: {if (version != null) feature: version});
  }
}

const _release = ReleaseInfo(
  current: 'v1.0.0',
  options: ['v1.0.0', 'v1.0.1', 'later'],
  checklist: [ReleaseChange(id: 'ramps', name: 'Speed ramps', change: 'new', howToUse: 'press R')],
  building: [BuildingFeature(id: 'fresh', title: 'Fresh footage', status: 'in-progress')],
  released: [
    Version(version: 'v0.9.0', date: '2025-12-01', changes: [
      ReleaseChange(id: 'x', name: 'Export', change: 'new', problem: 'Share it'),
    ]),
  ],
);

Future<void> _pump(WidgetTester tester, IdeasRepository repo,
    {String? project, ReleaseRepository? releases}) async {
  final router = GoRouter(
    initialLocation: project == null ? '/ideas' : '/ideas?project=$project',
    routes: [
      GoRoute(
        path: '/ideas',
        builder: (_, state) => IdeasScreen(
            repository: repo,
            releases: releases ?? _FakeReleases(),
            initialProject: state.uri.queryParameters['project']),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('home is an overview; a card opens its project and back returns',
      (tester) async {
    await _pump(tester, _FakeRepository());
    expect(find.text('Makes videos'), findsOneWidget);
    expect(find.text('AI\u00a0tools'), findsOneWidget, reason: 'the card says what it does');
    expect(find.textContaining('Story'), findsNothing, reason: 'only planned');
    expect(find.text('1 unfinished'), findsOneWidget);
    expect(find.text('AI director'), findsNothing);
    // faah was worked on last, so it comes before gem
    expect(tester.getTopLeft(find.text('faah')).dx, lessThan(tester.getTopLeft(find.text('gem')).dx));

    await tester.tap(find.text('Makes videos'));
    await tester.pumpAndSettle();
    expect(find.text('2 ideas, you tested 0 of 1'), findsOneWidget,
        reason: 'planned ones have nothing to test');
    expect(find.text('AI tools'), findsOneWidget);
    expect(find.text('Planned, not built yet'), findsOneWidget);
    expect(find.text('Story director'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'director');
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('All projects'));
    await tester.pumpAndSettle();
    expect(find.text('Makes videos'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
  });

  testWidgets('a release is tested in the dashboard, then says how to publish', (tester) async {
    await _pump(tester, _FakeRepository(), project: 'faah', releases: _FakeReleases(_release));
    expect(find.text('Release v1.0.0'), findsOneWidget);
    expect(find.text('0 of 1 tested'), findsOneWidget);
    expect(find.text('Fresh footage'), findsOneWidget);
    expect(find.text('v1.0.0'), findsOneWidget, reason: 'started work is in the open release');
    expect(find.text('helm release publish faah'), findsNothing);

    await tester.tap(find.text('Speed ramps'));
    await tester.pumpAndSettle();
    expect(find.text('press R'), findsOneWidget);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.text('1 of 1 tested'), findsOneWidget);
    expect(find.text('helm release publish faah'), findsOneWidget);

    await tester.ensureVisible(find.text('v0.9.0'));
    await tester.tap(find.text('v0.9.0'));
    await tester.pumpAndSettle();
    expect(find.text('Export: Share it'), findsOneWidget);
  });

  testWidgets('an unfinished idea can be put in Later; a refusal is shown', (tester) async {
    final releases = _FakeReleases(_release);
    await _pump(tester, _FakeRepository(), project: 'faah', releases: releases);
    await tester.ensureVisible(find.text('Story director'));
    await tester.tap(find.text('Story director'));
    await tester.pumpAndSettle();
    final picker = find.byType(DropdownButton<String?>).last;
    Future<void> choose(String label) async {
      await tester.ensureVisible(picker);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    await choose('Later');
    expect(releases.info!.plan, {'story': 'later'});
    await choose('v1.0.1');
    expect(find.textContaining('refused'), findsOneWidget);
    expect(releases.info!.plan, {'story': 'later'});
  });

  testWidgets('a project without releases shows nothing about them', (tester) async {
    await _pump(tester, _FakeRepository(), project: 'gem', releases: _FakeReleases(_release));
    expect(find.textContaining('Release'), findsNothing);
    expect(find.text('Versions'), findsNothing);
  });

  test('workedAgo counts calendar days', () {
    final now = DateTime(2026, 3, 10, 1);
    expect(workedAgo(DateTime(2026, 3, 10), now: now), 'Today');
    expect(workedAgo(DateTime(2026, 3, 9, 23), now: now), 'Yesterday');
    expect(workedAgo(DateTime(2026, 2, 10), now: now), '4 weeks ago');
    expect(workedAgo(null), 'Not started');
  });

  testWidgets('search matches words in any order, across fields', (tester) async {
    await _pump(tester, _FakeRepository());
    expect(find.textContaining('helm is not shown'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'CLIPS director');
    await tester.pumpAndSettle();
    expect(find.text('AI director'), findsOneWidget);
    expect(find.text('Focus sessions'), findsNothing);
    expect(find.text('1 idea found in all projects'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.pumpAndSettle();
    expect(find.textContaining('Nothing matches'), findsOneWidget);
  });

  testWidgets('project link and status filters combine', (tester) async {
    await _pump(tester, _FakeRepository(), project: 'faah');
    expect(find.text('2 ideas, you tested 0 of 1'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilterChip, 'Planned'));
    await tester.pumpAndSettle();
    expect(find.text('Story director'), findsOneWidget);
    expect(find.text('AI director'), findsNothing);
  });

  testWidgets('ticking tested saves it and leaves the Not tested list', (tester) async {
    final repo = _FakeRepository();
    await _pump(tester, repo);
    await tester.enterText(find.byType(TextField), 'o'); // in every entry: opens the list
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, 'Not tested'));
    await tester.pumpAndSettle();
    expect(find.text('Story director'), findsNothing, reason: 'planned: nothing to test');

    await tester.tap(find.text('AI director'));
    await tester.pumpAndSettle();
    expect(find.text('faah ai tag footage/'), findsOneWidget);
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(repo.ticks, {'ai-tagging': true});
    expect(find.text('AI director'), findsNothing);
    expect(find.text('1 idea found in all projects'), findsOneWidget);
  });

  testWidgets('a failed tick is reported and not shown as tested', (tester) async {
    await _pump(tester, _FakeRepository(failTick: true), project: 'faah');
    await tester.tap(find.text('AI director'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(find.textContaining('Could not save the tick'), findsOneWidget);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
  });
}
