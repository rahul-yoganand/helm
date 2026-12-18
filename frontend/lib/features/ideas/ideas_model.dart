import 'package:equatable/equatable.dart';

/// One entry of a repo's features.json: a problem, and what exists to solve it.
class Idea extends Equatable {
  const Idea({
    required this.project,
    required this.id,
    required this.name,
    this.group = 'Other',
    required this.status,
    this.problem = '',
    this.howToUse = '',
    this.gap = '',
    this.surfaces = const [],
    this.where = const [],
    this.tasks = const [],
    this.testedOn,
  });

  final String project;
  final String id;
  final String name;

  /// The area of the project it belongs to, e.g. "Music and sound".
  final String group;
  final String status;
  final String problem;
  final String howToUse;
  final String gap;
  final List<String> surfaces;
  final List<String> where;
  final List<String> tasks;

  /// Date the owner ticked "tested" (yyyy-mm-dd), or null.
  final String? testedOn;

  factory Idea.fromJson(Map<String, dynamic> json) {
    List<String> strings(String key) =>
        ((json[key] as List<dynamic>?) ?? const []).map((v) => '$v').toList();
    return Idea(
      project: json['project'] as String,
      id: json['id'] as String,
      name: json['name'] as String,
      group: (json['group'] as String?) ?? 'Other',
      status: json['status'] as String,
      problem: (json['problem'] as String?) ?? '',
      howToUse: (json['how_to_use'] as String?) ?? '',
      gap: (json['gap'] as String?) ?? '',
      surfaces: strings('surfaces'),
      where: strings('where'),
      tasks: strings('tasks'),
      testedOn: json['tested_on'] as String?,
    );
  }

  Idea withTestedOn(String? date) => Idea(
        project: project,
        id: id,
        name: name,
        group: group,
        status: status,
        problem: problem,
        howToUse: howToUse,
        gap: gap,
        surfaces: surfaces,
        where: where,
        tasks: tasks,
        testedOn: date,
      );

  /// Nothing to try yet when an idea is planned or sits on a branch.
  bool get canBeTested => status == 'built' || status == 'partial';

  /// Stages as the screen shows them: 'built', 'unfinished' (partial or unmerged), 'planned'.
  bool isIn(String stage) =>
      stage == 'unfinished' ? status == 'partial' || status == 'unmerged' : status == stage;

  String get _searchText =>
      [project, id, group, name, problem, howToUse, gap, ...where, ...tasks].join(' ').toLowerCase();

  @override
  List<Object?> get props =>
      [project, id, group, name, status, problem, howToUse, gap, surfaces, where, tasks, testedOn];
}

/// A project's versions, as its card shows them.
class ReleaseLine extends Equatable {
  const ReleaseLine({this.current, this.latest, this.toTest = 0});

  final String? current; // open, not published yet
  final String? latest; // last published
  final int toTest;

  factory ReleaseLine.fromJson(Map<String, dynamic> json) => ReleaseLine(
        current: json['current'] as String?,
        latest: json['latest'] as String?,
        toTest: (json['to_test'] as int?) ?? 0,
      );

  @override
  List<Object?> get props => [current, latest, toTest];
}

/// One project on the overview.
class ProjectSummary extends Equatable {
  const ProjectSummary({required this.id, this.summary = '', this.lastWorked, this.release});

  final String id;
  final String summary;
  final DateTime? lastWorked;
  final ReleaseLine? release; // null: the project doesn't use releases

  factory ProjectSummary.fromJson(Map<String, dynamic> json) => ProjectSummary(
        id: json['id'] as String,
        summary: (json['summary'] as String?) ?? '',
        lastWorked: DateTime.tryParse((json['last_worked'] as String?) ?? '')?.toLocal(),
        release: json['release'] == null
            ? null
            : ReleaseLine.fromJson(json['release'] as Map<String, dynamic>),
      );

  @override
  List<Object?> get props => [id, summary, lastWorked, release];
}

class IdeasInfo extends Equatable {
  const IdeasInfo({required this.ideas, this.projects = const [], this.errors = const {}});

  final List<Idea> ideas;
  final List<ProjectSummary> projects;

  /// Project id -> why its features.json could not be read.
  final Map<String, String> errors;

  factory IdeasInfo.fromJson(Map<String, dynamic> json) => IdeasInfo(
        ideas: (json['features'] as List<dynamic>)
            .map((f) => Idea.fromJson(f as Map<String, dynamic>))
            .toList(),
        projects: (json['projects'] as List<dynamic>)
            .map((p) => ProjectSummary.fromJson(p as Map<String, dynamic>))
            .toList(),
        errors: {
          for (final e in json['errors'] as List<dynamic>)
            (e as Map<String, dynamic>)['project'] as String: e['error'] as String,
        },
      );

  @override
  List<Object?> get props => [ideas, projects, errors];
}

class IdeasFilter extends Equatable {
  const IdeasFilter({this.query = '', this.project, this.stage, this.untestedOnly = false});

  final String query;
  final String? project; // null = all
  final String? stage; // see Idea.isIn; null = all
  final bool untestedOnly;

  /// Nothing searched or picked: the home page shows the project overview.
  bool get isEmpty =>
      query.trim().isEmpty && project == null && stage == null && !untestedOnly;

  IdeasFilter withQuery(String v) => IdeasFilter(
      query: v, project: project, stage: stage, untestedOnly: untestedOnly);
  IdeasFilter withStage(String? v) =>
      IdeasFilter(query: query, project: project, stage: v, untestedOnly: untestedOnly);
  IdeasFilter withUntestedOnly(bool v) =>
      IdeasFilter(query: query, project: project, stage: stage, untestedOnly: v);

  /// A project opened and nothing narrowed down: show all it can do, by area.
  bool get isWholeProject =>
      project != null && query.trim().isEmpty && stage == null && !untestedOnly;

  /// Every word must appear somewhere in the entry, in any order.
  List<Idea> apply(List<Idea> ideas) {
    final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    return [
      for (final i in ideas)
        if ((project == null || i.project == project) &&
            (stage == null || i.isIn(stage!)) &&
            (!untestedOnly || (i.canBeTested && i.testedOn == null)) &&
            words.every(i._searchText.contains))
          i,
    ];
  }

  @override
  List<Object?> get props => [query, project, stage, untestedOnly];
}
