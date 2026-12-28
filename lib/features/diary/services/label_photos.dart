import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Photos of batch labels, kept in the app's documents folder.
///
/// The database stores only the file name. iOS gives the app a new container
/// folder with every update, so an absolute path is dead after the first one —
/// and after a restore on another phone it never was valid.
abstract final class LabelPhotos {
  static final RegExp _name = RegExp(r'^charge_[A-Za-z0-9_\-]+\.[A-Za-z0-9]+$');

  /// Whether [name] is a plain file name this app gives its label photos.
  static bool isPhotoName(String name) => _name.hasMatch(name);

  static String newName() =>
      'charge_${DateTime.now().millisecondsSinceEpoch}.jpg';

  /// What to store for a photo at [path].
  static String storedName(String path) => p.basename(path);

  /// The file for a stored value, which in older records is an absolute path.
  static Future<File> resolve(String stored) async {
    final docs = await getApplicationDocumentsDirectory();
    return File(p.join(docs.path, p.basename(stored)));
  }
}
