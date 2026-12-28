import 'package:dio/dio.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'release_model.dart';
import 'release_repository.dart';

class ReleaseState extends Equatable {
  const ReleaseState({this.project, this.info, this.error});

  final String? project;

  /// Null while loading, and for a project that doesn't use releases.
  final ReleaseInfo? info;

  /// Why the last load or change failed; [info] is still what was known before.
  final String? error;

  @override
  List<Object?> get props => [project, info, error];
}

/// The releases of the project that is open on screen.
class ReleaseCubit extends Cubit<ReleaseState> {
  ReleaseCubit(this._repository) : super(const ReleaseState());

  final ReleaseRepository _repository;

  Future<void> show(String? project) async {
    if (project != state.project) emit(ReleaseState(project: project));
    if (project != null) await _run(() => _repository.fetch(project));
  }

  Future<void> setTested(String feature, {required bool tested}) =>
      _run(() => _repository.setTested(state.project!, feature, tested: tested));

  Future<void> setPlan(String feature, String? version) =>
      _run(() => _repository.setPlan(state.project!, feature, version));

  Future<void> _run(Future<ReleaseInfo?> Function() call) async {
    final project = state.project;
    ReleaseState next;
    try {
      next = ReleaseState(project: project, info: await call());
    } catch (e) {
      // The backend's refusals are worded for the owner; show them as they are.
      final data = e is DioException ? e.response?.data : null;
      next = ReleaseState(
        project: project,
        info: state.info,
        error: data is Map ? '${data['detail']}' : 'Could not reach the Helm backend: $e',
      );
    }
    // Another project may have been opened, or the page closed, while this was on its way.
    if (!isClosed && state.project == project) emit(next);
  }
}
