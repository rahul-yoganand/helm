import 'package:flutter_bloc/flutter_bloc.dart';

import 'ideas_event.dart';
import 'ideas_model.dart';
import 'ideas_repository.dart';
import 'ideas_state.dart';

class IdeasBloc extends Bloc<IdeasEvent, IdeasState> {
  IdeasBloc(this._repository, {IdeasFilter initialFilter = const IdeasFilter()})
      : _filter = initialFilter,
        super(const IdeasLoading()) {
    on<IdeasRequested>(_onRequested);
    on<IdeasFilterChanged>(_onFilterChanged);
    on<IdeaTestedToggled>(_onTestedToggled);
  }

  final IdeasRepository _repository;
  IdeasFilter _filter; // outlives a reload or an error, so a search is never lost

  /// Latest filter, even while a rebuild is pending (fast typing).
  IdeasFilter get currentFilter => _filter;

  Future<void> _onRequested(IdeasRequested event, Emitter<IdeasState> emit) async {
    try {
      emit(IdeasLoaded(await _repository.fetchIdeas(), _filter));
    } catch (e) {
      final current = state;
      // Keep a list that is already on screen; it is only possibly out of date.
      emit(current is IdeasLoaded
          ? IdeasLoaded(current.info, _filter, actionError: 'Could not refresh: $e')
          : IdeasError('Could not reach the Helm backend. Is it running?\n\n$e'));
    }
  }

  void _onFilterChanged(IdeasFilterChanged event, Emitter<IdeasState> emit) {
    _filter = event.filter;
    final current = state;
    if (current is IdeasLoaded) emit(IdeasLoaded(current.info, _filter));
  }

  Future<void> _onTestedToggled(IdeaTestedToggled event, Emitter<IdeasState> emit) async {
    String? date;
    String? error;
    try {
      date = await _repository.setTested(event.idea, tested: event.tested);
    } catch (e) {
      error = 'Could not save the tick for "${event.idea.name}": $e';
    }
    final current = state;
    if (current is! IdeasLoaded) return;
    if (error != null) {
      emit(IdeasLoaded(current.info, _filter, actionError: error));
      return;
    }
    emit(IdeasLoaded(
      IdeasInfo(
        ideas: [
          for (final i in current.info.ideas)
            i.project == event.idea.project && i.id == event.idea.id ? i.withTestedOn(date) : i,
        ],
        projects: current.info.projects,
        errors: current.info.errors,
      ),
      _filter,
    ));
  }
}
