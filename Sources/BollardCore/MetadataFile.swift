import Foundation

/// Reading a project file must never block on a FIFO or allocate the size of an arbitrary file.
enum MetadataFile {
  static func read(_ file: URL, maxBytes: Int, owned: Bool = true) -> Data? {
    guard file.isFileURL, !file.path.contains("\0") else { return nil }
    let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
      !owned || info.st_uid == getuid(), info.st_size > 0, info.st_size <= maxBytes
    else { return nil }
    let length = Int(info.st_size)
    var data = Data(count: length)
    let count = data.withUnsafeMutableBytes { raw in Darwin.read(fd, raw.baseAddress, length) }
    guard count == length, fstat(fd, &info) == 0, info.st_size == length else { return nil }
    return data
  }
}
