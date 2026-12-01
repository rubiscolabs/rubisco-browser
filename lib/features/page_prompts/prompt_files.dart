import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';

// What macOS calls the kinds of file a page may ask for as MIME types, and the
// ones that its pickers can be told of.
const Map<String, String> _typeIdentifiers = {
  'image/*': 'public.image',
  'audio/*': 'public.audio',
  'video/*': 'public.movie',
  'text/*': 'public.text',
  'image/png': 'public.png',
  'image/jpeg': 'public.jpeg',
  'image/gif': 'com.compuserve.gif',
  'image/webp': 'org.webmproject.webp',
  'image/heic': 'public.heic',
  'image/svg+xml': 'public.svg-image',
  'application/pdf': 'com.adobe.pdf',
  'application/json': 'public.json',
  'application/zip': 'public.zip-archive',
  'text/plain': 'public.plain-text',
  'text/csv': 'public.comma-separated-values-text',
  'text/html': 'public.html',
  'video/mp4': 'public.mpeg-4',
  'audio/mpeg': 'public.mp3',
};

/// The kinds of file a page asked for, as the filter of a file picker. Nothing
/// where they cannot be told to the platform's picker: it is better to show too
/// many files than to give a page no way to choose its own.
List<XTypeGroup> typeGroupsFor(List<String> accept) {
  final extensions = <String>[];
  final mimeTypes = <String>[];
  final identifiers = <String>[];
  for (final entry in accept) {
    final value = entry.trim().toLowerCase();
    if (value.isEmpty) continue;
    if (value.startsWith('.')) {
      extensions.add(value.substring(1));
    } else if (value.contains('/')) {
      mimeTypes.add(value);
      final identifier = _typeIdentifiers[value];
      if (identifier != null) identifiers.add(identifier);
    }
  }
  if (extensions.isEmpty && mimeTypes.isEmpty) return const [];
  // macOS takes extensions and type identifiers only: a group of MIME types it
  // knows no identifier for would be refused.
  if (Platform.isMacOS && extensions.isEmpty && identifiers.isEmpty) {
    return const [];
  }
  return [
    XTypeGroup(
      label: 'Files',
      extensions: extensions.isEmpty ? null : extensions,
      mimeTypes: mimeTypes.isEmpty ? null : mimeTypes,
      uniformTypeIdentifiers: identifiers.isEmpty ? null : identifiers,
    ),
  ];
}

/// Asks the user for files with the platform's own picker, and gives the paths
/// of those they chose: none, if they chose none. Where the files are in the
/// cloud or behind a content address, as on Android, the plugin makes a copy of
/// each in the app's cache and gives its path.
Future<List<String>> pickPromptFiles({
  required List<String> accept,
  required bool multiple,
}) async {
  try {
    final groups = typeGroupsFor(accept);
    final files = multiple
        ? await openFiles(acceptedTypeGroups: groups)
        : [?await openFile(acceptedTypeGroups: groups)];
    return [for (final file in files) file.path];
  } on Object catch (error) {
    debugPrint('Files could not be picked: $error');
    return const [];
  }
}
