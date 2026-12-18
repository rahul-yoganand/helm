import 'package:equatable/equatable.dart';

import 'ideas_model.dart';

sealed class IdeasEvent extends Equatable {
  const IdeasEvent();

  @override
  List<Object?> get props => [];
}

class IdeasRequested extends IdeasEvent {
  const IdeasRequested();
}

class IdeasFilterChanged extends IdeasEvent {
  const IdeasFilterChanged(this.filter);

  final IdeasFilter filter;

  @override
  List<Object?> get props => [filter];
}

class IdeaTestedToggled extends IdeasEvent {
  const IdeaTestedToggled(this.idea, {required this.tested});

  final Idea idea;
  final bool tested;

  @override
  List<Object?> get props => [idea, tested];
}
