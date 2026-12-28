import 'package:equatable/equatable.dart';

List<String> _strings(dynamic v) => ((v as List<dynamic>?) ?? const []).map((e) => '$e').toList();

/// One feature a release adds, changes or removes.
class ReleaseChange extends Equatable {
  const ReleaseChange({
    required this.id,
    required this.name,
    required this.change,
    this.problem = '',
    this.howToUse = '',
    this.gap = '',
    this.testedOn,
    this.codeChanged = false,
  });

  final String id;
  final String name;
  final String change; // new | changed | removed
  final String problem;
  final String howToUse;
  final String gap;

  /// Date the owner ticked it for this release, or null.
  final String? testedOn;

  /// Its code was touched after the tick.
  final bool codeChanged;

  bool get needsTest => change != 'removed' && testedOn == null;

  factory ReleaseChange.fromJson(Map<String, dynamic> json) => ReleaseChange(
        id: json['id'] as String,
        name: json['name'] as String,
        change: json['change'] as String,
        problem: (json['problem'] as String?) ?? '',
        howToUse: (json['how_to_use'] as String?) ?? '',
        gap: (json['gap'] as String?) ?? '',
        testedOn: json['tested_on'] as String?,
        codeChanged: (json['code_changed'] as bool?) ?? false,
      );

  @override
  List<Object?> get props => [id, name, change, problem, howToUse, gap, testedOn, codeChanged];
}

/// A feature being worked on for the open release.
class BuildingFeature extends Equatable {
  const BuildingFeature({required this.id, required this.title, required this.status});

  final String id;
  final String title;
  final String status;

  factory BuildingFeature.fromJson(Map<String, dynamic> json) => BuildingFeature(
        id: json['id'] as String,
        title: json['title'] as String,
        status: json['status'] as String,
      );

  @override
  List<Object?> get props => [id, title, status];
}

/// A published version and what it changed.
class Version extends Equatable {
  const Version({required this.version, required this.date, required this.changes});

  final String version;
  final String date;
  final List<ReleaseChange> changes;

  factory Version.fromJson(Map<String, dynamic> json) => Version(
        version: json['version'] as String,
        date: json['date'] as String,
        changes: [
          for (final c in json['changes'] as List<dynamic>)
            ReleaseChange.fromJson(c as Map<String, dynamic>)
        ],
      );

  @override
  List<Object?> get props => [version, date, changes];
}

class ReleaseInfo extends Equatable {
  const ReleaseInfo({
    this.current,
    this.options = const [],
    this.plan = const {},
    this.checklist = const [],
    this.building = const [],
    this.blockers = const [],
    this.released = const [],
    this.folder,
    this.error,
  });

  final String? current;

  /// Where a feature can go: the open version, the next one, "later".
  final List<String> options;

  /// Feature id -> the owner's choice.
  final Map<String, String> plan;
  final List<ReleaseChange> checklist;
  final List<BuildingFeature> building;
  final List<String> blockers;
  final List<Version> released;

  /// The folder the owner tests the release in.
  final String? folder;
  final String? error;

  bool get isReady =>
      error == null &&
      blockers.isEmpty &&
      checklist.isNotEmpty &&
      !checklist.any((c) => c.needsTest);

  factory ReleaseInfo.fromJson(Map<String, dynamic> json) {
    List<T> list<T>(String key, T Function(Map<String, dynamic>) of) =>
        [for (final e in json[key] as List<dynamic>) of(e as Map<String, dynamic>)];
    return ReleaseInfo(
      current: json['current'] as String?,
      options: _strings(json['options']),
      plan: (json['plan'] as Map<String, dynamic>).cast<String, String>(),
      checklist: list('checklist', ReleaseChange.fromJson),
      building: list('building', BuildingFeature.fromJson),
      blockers: _strings(json['blockers']),
      released: list('released', Version.fromJson),
      folder: json['folder'] as String?,
      error: json['error'] as String?,
    );
  }

  @override
  List<Object?> get props =>
      [current, options, plan, checklist, building, blockers, released, folder, error];
}
