part of '../../anfs.dart';

int _min(int a, int b) => a < b ? a : b;

final class _AnfsFileSystemException implements fs.FileSystemException {
  _AnfsFileSystemException(this.message, {this.status, this.path});

  @override
  final String message;

  @override
  final int? status;

  @override
  final String? path;

  @override
  fs.OSError? get osError => null;

  @override
  String toString() {
    final prefix = status == null ? '' : '[$status] ';
    return '${prefix}FileSystemException: $message, path = \'$path\'';
  }
}

fs.FileSystemException _notFound(Path path) => _AnfsFileSystemException(
  'File not found',
  status: fs.FileSystemException.statusNotFound,
  path: path.toString(),
);

fs.FileSystemException _alreadyExists(Path path) => _AnfsFileSystemException(
  'File already exists',
  status: fs.FileSystemException.statusAlreadyExists,
  path: path.toString(),
);

fs.FileSystemException _notADirectory(Path path) => _AnfsFileSystemException(
  'Not a directory',
  status: fs.FileSystemException.statusNotADirectory,
  path: path.toString(),
);

fs.FileSystemException _isADirectory(Path path) => _AnfsFileSystemException(
  'Is a directory',
  status: fs.FileSystemException.statusIsADirectory,
  path: path.toString(),
);

fs.FileSystemException _notAFile(Path path) => _AnfsFileSystemException(
  'Not a file',
  status: fs.FileSystemException.statusInvalidArgument,
  path: path.toString(),
);

fs.FileSystemException _invalidArgument(Path path, String message) =>
    _AnfsFileSystemException(
      message,
      status: fs.FileSystemException.statusInvalidArgument,
      path: path.toString(),
    );
