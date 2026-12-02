import 'package:bird_session/bird_session.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'bookmarks.g.dart';

@Riverpod(keepAlive: true)
BookmarkStore bookmarkStore(Ref ref) => BookmarkStore();
