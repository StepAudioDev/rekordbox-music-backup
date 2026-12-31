import Foundation
import Darwin

nonisolated struct SixSnapshot: Codable, Sendable {
    struct File: Codable, Sendable {
        let path: String
        let sha: String
        let size: Int64
    }
    let version: Int
    let zip, xml: File
    let tracks: [File]
}

nonisolated struct SixStore: Sendable {
    let client: YandexBackup
    let base: URL?
    let drive: DiskSafety?
    private func checkDrive() throws { try drive?.check() }
    let root: String
    typealias Entry = SixSnapshot.File
    typealias Update = @Sendable (String) async -> Void
    private var fm: FileManager { .default }
    private static func fail(_ message: String) -> CloudFailure { CloudFailure(message: message) }
    init(token: String, folder: String, disk: URL?) throws {
        client = YandexBackup(token: token)
        drive = try disk.map { try DiskSafety($0) }
        if let disk {
            let parent = disk.resolvingSymlinksInPath().standardizedFileURL
            guard parent.isFileURL, try parent.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw Self.fail("Диск недоступен.")
            }
            var cursor = parent
            while cursor.path != "/" {
                if FileManager.default.fileExists(atPath: cursor.appendingPathComponent("master.db").path) ||
                    cursor.lastPathComponent == "RB6 Backup" { throw Self.fail("Выберите папку вне базы и хранилища RB6 Backup.") }
                cursor.deleteLastPathComponent()
            }
            base = parent.appendingPathComponent("RB6 Backup")
        } else {
            guard YandexBackup.validToken(token), YandexBackup.validateFolder(folder) else {
                throw Self.fail("Сначала подключите Яндекс.Диск в главном окне.")
            }
            base = nil
        }
        root = "disk:/" + folder
    }

    // Read metadata via stdout only. Never unpack arbitrary paths or activation settings.
    static func inspect(_ zip: URL) throws -> Int {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", zip.path, "contents.xml"]
        process.standardOutput = pipe
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        var data = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            try Task.checkCancellation()
            data.append(chunk)
            guard data.count <= 4_000_000 else { throw fail("Слишком большой заголовок ZIP.") }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0, let text = String(data:data, encoding:.utf8),
              !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY"), !text.contains("\0"),
              let doc = try? XMLDocument(xmlString:text, options:.nodeLoadExternalEntitiesNever),
              let values = doc.rootElement()?.elements(forName:"VALUE") else { throw fail("Нужен штатный ZIP Backup Library из Rekordbox 6.") }
        func number(_ name: String) -> Int {
            Int(values.first { $0.attribute(forName:"name")?.stringValue == name }?.attribute(forName:"val")?.stringValue ?? "") ?? -1
        }
        let count = number("CONTENT_NUM")
        guard number("BACKUP_RB_VER") / 10000 == 6, count > 0 else { throw fail("Не подтверждена непустая библиотека Rekordbox 6.") }
        let check = Process()
        check.executableURL = process.executableURL
        check.arguments = ["-tqq", zip.path]
        check.standardInput = FileHandle.nullDevice
        check.standardOutput = FileHandle.nullDevice
        check.standardError = FileHandle.nullDevice
        try check.run()
        check.waitUntilExit()
        guard check.terminationStatus == 0 else { throw fail("ZIP не прошёл проверку целостности.") }
        let master = Process()
        master.executableURL = process.executableURL
        master.arguments = ["-tqq",zip.path,"master.db"]
        master.standardInput = FileHandle.nullDevice
        master.standardOutput = FileHandle.nullDevice
        master.standardError = FileHandle.nullDevice
        try master.run()
        master.waitUntilExit()
        guard master.terminationStatus == 0 else { throw fail("В ZIP нет master.db.") }
        return count
    }

    // exFAT can reject RENAME_EXCL. Keep the staging path on the same volume.
    static func publish(_ source: URL, _ destination: URL) throws {
        if renamex_np(source.path,destination.path,UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        guard [ENOTSUP, EINVAL, ENOSYS, EOPNOTSUPP].contains(code) else {
            throw fail("Не удалось сохранить без перезаписи (код \(code)).")
        }
        try FileManager.default.moveItem(at:source,to:destination)
    }
    static func verify(_ url: URL, _ sha: String, _ size: Int64, check: () throws -> Void = {}) throws {
        let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isSymbolicLink == false, info.isRegularFile == true, info.fileSize == Int(exactly:size),
              try DiskSafety.digest(url,check:check) == sha else { throw fail("Не совпадает размер или SHA-256 файла \(url.lastPathComponent).") }
    }
    private func directory(_ name: String, create: Bool) throws -> URL {
        guard let base else { throw Self.fail("Выберите диск.") }
        try checkDrive()
        let url = base.appendingPathComponent(name)
        for dir in [base,url] {
            if create, mkdir(dir.path,0o700) != 0 && errno != EEXIST { throw Self.fail("Нет доступа к папке на диске.") }
            let v = try dir.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey])
            guard v.isSymbolicLink == false, v.isDirectory == true else { throw Self.fail("Недопустимая папка копии.") }
        }
        return url
    }
    private static func digest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func manifestHash(_ name: String) -> String? {
        let pieces = name.split(separator:"_")
        guard pieces.count == 2, pieces[0].count == 14, pieces[0].allSatisfy({ $0.isASCII && $0.isNumber }),
              name.hasSuffix(".json"), name.utf8.count == 84 else { return nil }
        let sha = String(pieces[1].dropLast(5))
        return digest(sha) ? sha : nil
    }
    private var remote: String { root + "/RB6 Backup" }
    func list() async throws -> [String] {
        let names: [String]
        if base != nil { names = try fm.contentsOfDirectory(atPath: directory("Snapshots",create:false).path) }
        else { names = Array(try await client.inventory(remote + "/Snapshots").keys) }
        return names.filter { Self.manifestHash($0) != nil }.sorted(by: >)
    }
    private func put(_ source: URL, _ info: CloudFileSignature, _ sha: String, _ md5: String,
                     _ name: String, _ group: String, progress: (Int64) throws -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        if base != nil {
            let dir = try directory(group,create:false)
            let dest = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath:dest.path) {
                guard try BackupEngine.freeBytes(at:dir) > info.size else { throw Self.fail("На диске недостаточно места.") }
                guard let drive else { throw DriveLost() }
                _ = try drive.copy(source,to:dest,bytes:info.size,expected:sha,progress:progress)
            } else { try Self.verify(dest,sha,info.size) }
        } else {
            let entry = CloudEntry(name:name, artist:"",source:source,remoteName:name,sha256:sha,md5:md5,size:info.size,signature:info)
            try await client.archiveMetadataEntry(entry,in:remote + "/" + group) {}
        }
    }

    @concurrent func backup(zip: URL, xml: URL, meter: @Sendable (WriteSample) -> Void = { _ in }, update: Update) async throws -> String {
        try checkDrive()
        await update("Проверка ZIP и списка треков…")
        let initialZip = try CloudFileSignature.read(zip), initialXML = try CloudFileSignature.read(xml)
        try DiskSafety.validateSize(initialZip.size,fat:drive?.isFAT == true,file:zip.lastPathComponent)
        guard initialXML.size <= 64 * 1024 * 1024 else { throw Self.fail("XML превышает 64 МиБ. Такой экспорт пока не поддержан для переноса.") }
        let count = try Self.inspect(zip)
        let rawXML = try Data(contentsOf:xml)
        guard let utf = String(data:rawXML,encoding:.utf8), !utf.contains("\0"), !utf.contains("<!DOCTYPE"), !utf.contains("<!ENTITY"),
              let doc = try? XMLDocument(xmlString:utf,options:.nodeLoadExternalEntitiesNever),
              let rootElement = doc.rootElement(), rootElement.name == "DJ_PLAYLISTS",
              rootElement.elements(forName:"COLLECTION").count == 1 else {
            throw Self.fail("Нужен экспорт всей коллекции Rekordbox в XML UTF-8.")
        }
        let tracks = try RekordboxParser().parse(xmlURL:xml)
        guard tracks.count == count else { throw Self.fail("В ZIP \(count) записей, в XML \(tracks.count). Экспортируйте всю коллекцию и ZIP из одного состояния Rekordbox 6.") }
        var sources = [zip,xml]
        var seen = Set<String>()
        for t in tracks {
            try Task.checkCancellation()
            guard let url = URL(string:t.location.replacingOccurrences(of:"#",with:"%23").replacingOccurrences(of:"?",with:"%3F")),
                  url.isFileURL, ["","localhost"].contains(url.host ?? ""),
                  seen.insert(url.standardizedFileURL.path.lowercased()).inserted else {
                throw Self.fail("Повторный или нелокальный путь — \(t.name). Снимок не создан.")
            }
            let file = url.standardizedFileURL
            _ = try safeComponents(String(file.path.dropFirst()))
            sources.append(file)
        }
        let signatures = try sources.map { url -> CloudFileSignature in
            try checkDrive()
            try Task.checkCancellation()
            let sig = try CloudFileSignature.read(url)
            try DiskSafety.validateSize(sig.size,fat:drive?.isFAT == true,file:url.lastPathComponent)
            guard sig.size > 0, try url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else {
                throw Self.fail("Пустой файл или ссылка — \(url.lastPathComponent).")
            }
            return sig
        }
        guard signatures[0] == initialZip, signatures[1] == initialXML else { throw Self.fail("ZIP или XML изменён.") }
        var existing: [String:CloudResource] = [:]
        if base != nil {
            _ = try directory("Objects",create:true)
            _ = try directory("Snapshots",create:true)
        } else {
            for path in [root,remote,remote+"/Objects",remote+"/Snapshots"] { try await client.ensureFolder(path) }
            existing = try await client.inventory(remote+"/Objects")
        }
        var files: [Entry] = [], stored = Set<String>()
        var pending: [(Int,String,String)] = []
        var total:Int64 = 0
        for (i,url) in sources.enumerated() {
            try Task.checkCancellation()
            await update("Проверка \(i+1) из \(sources.count) • \(url.lastPathComponent)")
            let sig = signatures[i], hash = try YandexBackup.hash(url, check:checkDrive)
            let key = hash.sha256
            if stored.insert(key).inserted {
                if let old = existing[key] {
                    guard old.type == "file", old.sha256?.lowercased() == key, old.size == sig.size else { throw Self.fail("Повреждён объект в облаке.") }
                } else if let drive {
                    try drive.check()
                    let dest = try directory("Objects",create:false).appendingPathComponent(key)
                    if fm.fileExists(atPath:dest.path) {
                        try Self.verify(dest,key,sig.size,check:checkDrive)
                    } else {
                        guard sig.size <= Int64.max-total else { throw Self.fail("Слишком большой объём.") }
                        total += sig.size
                        pending.append((i,key,hash.md5))
                    }
                } else { try await put(url,sig,key,hash.md5,key,"Objects") }
            }
            files.append(Entry(path:url.path,sha:key,size:sig.size))
        }
        if let base {
            guard try BackupEngine.freeBytes(at:base) > total else { throw Self.fail("На диске недостаточно места для новых файлов.") }
            let start = ProcessInfo.processInfo.systemUptime
            var previous = start, written:Int64 = 0
            for (index,job) in pending.enumerated() {
                let (i,key,md5) = job
                try checkDrive()
                await update("Запись \(index+1) из \(pending.count) • \(sources[i].lastPathComponent)")
                try await put(sources[i],signatures[i],key,md5,key,"Objects") { bytes in
                    let now = ProcessInfo.processInfo.systemUptime
                    if bytes == 1_048_576 || previous == start || now-previous >= 0.25 {
                        meter(WriteSample(written:written+bytes,total:total,seconds:now-start))
                        previous = now
                    }
                }
                written += signatures[i].size
                meter(WriteSample(written:written,total:total,seconds:ProcessInfo.processInfo.systemUptime-start))
            }
        }
        try checkDrive()
        for (source,sig) in Swift.zip(sources,signatures) {
            try Task.checkCancellation()
            guard try CloudFileSignature.read(source) == sig else { throw Self.fail("Файлы изменились за время копирования. Снимок не опубликован.") }
        }
        await update("Проверка комплекта перед сохранением…")
        if base == nil {
            let confirmed = try await client.inventory(remote+"/Objects")
            for file in files {
                guard let object = confirmed[file.sha], object.size == file.size, object.type == "file",
                      object.sha256?.lowercased() == file.sha else {
                    throw Self.fail("Облако ещё не подтвердило все файлы. Повторите сохранение для проверки.")
                }
            }
        }
        let snapshot = SixSnapshot(version:1,zip:files[0],xml:files[1],tracks:Array(files.dropFirst(2)))
        let data = try JSONEncoder().encode(snapshot)
        guard data.count < 100_000_000 else { throw Self.fail("Слишком большой список треков.") }
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:tmp) }
        try data.write(to:tmp,options:.withoutOverwriting)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT:0)
        formatter.dateFormat = "yyyyMMddHHmmss"
        let hashes = try YandexBackup.hash(tmp)
        let name = formatter.string(from:Date()) + "_" + hashes.sha256 + ".json"
        try await put(tmp,CloudFileSignature.read(tmp),hashes.sha256,hashes.md5,name,"Snapshots")
        try checkDrive()
        return "Сохранён комплект из \(count) треков, XML и ZIP Rekordbox 6."
    }

    private func planFor(_ name:String, update:Update) async throws -> RestorePlan {
        guard let hash = Self.manifestHash(name) else { throw Self.fail("Некорректное имя снимка.") }
        await update("Проверка снимка…")
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:tmp) }
        let url: URL
        if base != nil { url = try directory("Snapshots",create:false).appendingPathComponent(name) }
        else {
            guard let info = try await client.inventory(remote+"/Snapshots")[name], let size = info.size,
                  size > 0,size < 100_000_000, info.sha256?.lowercased() == hash else { throw Self.fail("Не подтверждён снимок.") }
            try await client.fetch(RestoreItem(source:remote+"/Snapshots/"+name,relative:name,bytes:size,sha256:hash),to:tmp)
            url = tmp
        }
        let size = try CloudFileSignature.read(url).size
        guard size > 0,size < 100_000_000 else { throw Self.fail("Неверный размер снимка.") }
        try Self.verify(url,hash,size)
        let snapshot = try JSONDecoder().decode(SixSnapshot.self,from:Data(contentsOf:url))
        guard snapshot.version == 1,!snapshot.tracks.isEmpty else { throw Self.fail("Неподдерживаемый снимок.") }
        var total:Int64 = 128_000_000
        func item(_ f: Entry, _ path: String) throws -> RestoreItem {
            guard Self.digest(f.sha), f.size > 0, f.size <= Int64.max-total else { throw Self.fail("Неверные данные файла.") }
            total += f.size
            return RestoreItem(source:(base == nil ? remote : "RB6 Backup")+"/Objects/"+f.sha,relative:path,bytes:f.size,sha256:f.sha)
        }
        let archive = try item(snapshot.zip,"Rekordbox6-Backup.zip")
        let xml = try item(snapshot.xml,"rekordbox.xml")
        var records: [MusicCatalogRecord] = [], music: [RestoreItem] = []
        for f in snapshot.tracks {
            guard f.path.hasPrefix("/") else { throw Self.fail("Неверный путь трека.") }
            let path = String(f.path.dropFirst())
            let names = try safeComponents(path)
            let track = try item(f,"Music/"+path)
            music.append(track)
            records.append(MusicCatalogRecord(title:"",artist:"",originalFileName:names.last!,originalPath:f.path,cloudPath:track.source,sha256:f.sha,sizeBytes:f.size))
        }
        return RestorePlan(catalog:name,snapshot:name,records:records,music:music,parts:[],xml:xml,database:nil,archive:archive,required:total)
    }

    @concurrent func audit(_ name:String, update:Update) async throws -> String {
        let plan = try await planFor(name,update:update)
        guard let archive = plan.archive, let xml = plan.xml else { throw Self.fail("Неполный комплект.") }
        let objects = base == nil ? nil : try directory("Objects",create:false)
        let items = [archive,xml] + plan.music
        var seen = Set<String>()
        for (i,item) in items.enumerated() {
            try Task.checkCancellation()
            try checkDrive()
            guard seen.insert(item.sha256).inserted else { continue }
            await update("SHA-256 • \(i+1) из \(items.count) • \(item.relative)")
            do {
                if let objects {
                    try Self.verify(objects.appendingPathComponent(item.sha256),item.sha256,item.bytes,check:checkDrive)
                } else {
                    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    defer { try? fm.removeItem(at:tmp) }
                    try await client.fetch(item,to:tmp)
                }
            } catch {
                try Task.checkCancellation()
                try checkDrive()
                throw Self.fail("Не удалось проверить \(item.relative). \(error.localizedDescription)")
            }
        }
        try checkDrive()
        return "SHA-256 совпадает. Проверены снимок, ZIP, XML и треки (\(plan.music.count))."
    }

    @concurrent func restore(_ name: String, to parent: URL, update: Update) async throws -> URL {
        let plan = try await planFor(name,update:update)
        let dir = base == nil ? nil : try directory("Objects",create:false)
        return try await client.restore(plan,into:parent,localObjects:dir,nativeSix:true) { done,path in
            await update("Восстановление \(done+1) из \(plan.count) • \(path)")
        }
    }
}
