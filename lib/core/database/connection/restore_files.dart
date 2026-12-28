/// Appended to the current database files while a restore swaps them.
///
/// In a file of its own because the restore code must not import
/// `connection_native.dart`, which does not compile for the web.
const String restoreAsideSuffix = '.before_restore';
