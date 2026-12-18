import 'package:equatable/equatable.dart';

import 'ideas_model.dart';

sealed class IdeasState extends Equatable {
  const IdeasState();

  @override
  List<Object?> get props => [];
}

class IdeasLoading extends IdeasState {
  const IdeasLoading();
}

class IdeasLoaded extends IdeasState {
  const IdeasLoaded(this.info, this.filter, {this.actionError});

  final IdeasInfo info;
  final IdeasFilter filter;

  /// A refresh or tick that failed while the list itself is still usable.
  final String? actionError;

  List<Idea> get visible => filter.apply(info.ideas);

  @override
  List<Object?> get props => [info, filter, actionError];
}

class IdeasError extends IdeasState {
  const IdeasError(this.message);

  final String message;

  @override
  List<Object?> get props => [message];
}
