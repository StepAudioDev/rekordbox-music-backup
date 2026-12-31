import Foundation
import Darwin
import CryptoKit

nonisolated struct DriveLost: LocalizedError {
    var errorDescription: String? { "Накопитель отключён или папка недоступна. Подключите тот же диск и нажмите «Продолжить». Проверенные файлы будут использованы повторно." }
}

nonisolated struct DiskSafety: Sendable {
    let path: String
    let uuid: String?
    let device: dev_t
    let inode: ino_t
    let isFAT: Bool
    static let warning = "FAT32 • один файл должен быть меньше 4 ГиБ"
    static func validateSize(_ size: Int64, fat: Bool, file: String) throws {
        if fat && size > Int64(UInt32.max) {
            throw NSError(domain:"RekordboxBackup",code:83,userInfo:[NSLocalizedDescriptionKey:"\(file) слишком велик для FAT32. Выберите диск exFAT или APFS."])
        }
    }

    init(_ url: URL) throws {
        let directory = url.resolvingSymlinksInPath().standardizedFileURL
        path = directory.path
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw DriveLost() }
        defer { close(fd) }
        var info = stat(), fs = statfs()
        guard fstat(fd,&info) == 0, fstatfs(fd,&fs) == 0 else { throw DriveLost() }
        device = info.st_dev
        inode = info.st_ino
        uuid = try directory.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString
        let format = withUnsafeBytes(of: &fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 },as:UTF8.self) }
        isFAT = format == "msdos"
    }
    func sameVolume(_ other: DiskSafety) -> Bool {
        if let uuid { return uuid == other.uuid }
        return device == other.device && inode == other.inode && path == other.path
    }
    func check() throws {
        var info = stat()
        guard lstat(path,&info) == 0, info.st_dev == device, info.st_ino == inode,
              info.st_mode & S_IFMT == S_IFDIR else { throw DriveLost() }
    }
    func connected() -> Bool { (try? check()) != nil }

    static func digest(_ file: URL, check: () throws -> Void = {}) throws -> String {
        let input = try FileHandle(forReadingFrom:file)
        defer { try? input.close() }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            try check()
            guard let data = try input.read(upToCount:1_048_576), !data.isEmpty else { break }
            hash.update(data:data)
        }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }

    // Exclusive temporary file on the destination volume. Never publish an incomplete copy.
    func copy(_ source: URL, to destination: URL, bytes: Int64, expected: String? = nil,
              progress: (Int64) throws -> Void = { _ in }) throws -> String {
        try Self.validateSize(bytes,fat:isFAT,file:source.lastPathComponent)
        try check()
        let input = try FileHandle(forReadingFrom:source)
        defer { try? input.close() }
        let tmp = destination.deletingLastPathComponent().appendingPathComponent(".rmb-" + UUID().uuidString + ".partial")
        let fd = open(tmp.path,O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW,0o600)
        guard fd >= 0 else { try check(); throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO) }
        let output = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var published = false
        defer {
            try? output.close()
            if !published && connected() { try? FileManager.default.removeItem(at:tmp) }
        }
        var digest = SHA256()
        var sent:Int64 = 0
        do {
            while true {
                try Task.checkCancellation()
                try check()
                guard let chunk = try input.read(upToCount:1_048_576), !chunk.isEmpty else { break }
                try output.write(contentsOf:chunk)
                digest.update(data:chunk)
                sent += Int64(chunk.count)
                try progress(sent)
            }
            try output.synchronize()
            try output.close()
            let sha = digest.finalize().map { String(format:"%02x",$0) }.joined()
            guard sent == bytes, expected == nil || expected == sha,
                  try Self.digest(tmp,check:check) == sha else {
                throw NSError(domain:"RekordboxBackup",code:84,userInfo:[NSLocalizedDescriptionKey:"Не прошла проверка записи \(source.lastPathComponent)."])
            }
            try Task.checkCancellation()
            try check()
            if renamex_np(tmp.path,destination.path,UInt32(RENAME_EXCL)) != 0 {
                let code = errno
                guard [ENOTSUP,EINVAL,ENOSYS,EOPNOTSUPP].contains(code) else {
                    throw POSIXError(POSIXErrorCode(rawValue:code) ?? .EIO)
                }
                try FileManager.default.moveItem(at:tmp,to:destination)
            }
            published = true
            return sha
        } catch {
            try check()
            throw error
        }
    }
}

nonisolated struct WriteSample: Sendable {
    let written, total: Int64
    let seconds: Double
    var rate: Double { Double(written) / max(seconds,0.001) }
    var eta: String {
        guard rate > 0 else { return "—" }
        let time = Int(min(31_536_000, ceil(Double(max(0,total-written))/rate)))
        return String(format:"%02d:%02d:%02d",time/3600,(time/60)%60,time%60)
    }
    var text: String {
        String(format:"%.1f МБ/с  •  осталось записать %.1f МБ  •  ≈ %@",rate/1e6, Double(max(0,total-written))/1e6,eta)
    }
}
