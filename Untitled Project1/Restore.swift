import Foundation
import Darwin

nonisolated struct RestoreIndex: Sendable {
    let root: String
    let catalogs, snapshots, exports: [String: CloudResource]

    static func sorted(_ items: [String: CloudResource]) -> [String] {
        items.keys.sorted {
            let a = items[$0]?.modified ?? "", b = items[$1]?.modified ?? ""
            return a == b ? $0 > $1 : a > b
        }
    }
}

nonisolated struct RestoreItem: Codable, Sendable {
    let source: String
    let relative: String
    let bytes: Int64
    let sha256: String
}

nonisolated struct RestorePlan: Sendable {
    let catalog, snapshot: String
    let records: [MusicCatalogRecord]
    let music, parts: [RestoreItem]
    let xml: RestoreItem?
    let database: YandexBackup.DatabaseSnapshotManifest?
    let archive: RestoreItem?
    var files: [YandexBackup.DatabaseFileRecord] { database?.files ?? [] }
    let required: Int64
    var count: Int { music.count + parts.count + files.count + (archive == nil ? 0 : 1) + (xml == nil ? 0 : 1) }
}

private nonisolated func invalid(_ reason: String) -> CloudFailure { CloudFailure(message: reason) }

nonisolated func safeComponents(_ path: String) throws -> [String] {
    let names = path.components(separatedBy: "/")
    let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\"))
    guard names.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." &&
        $0.rangeOfCharacter(from: forbidden) == nil }) else {
        throw invalid("Недопустимый путь в резервной копии.")
    }
    return names
}

nonisolated extension YandexBackup {
    @concurrent func restoreIndex(folder: String) async throws -> RestoreIndex {
        guard Self.validateFolder(folder) else { throw invalid("Проверьте имя облачной папки.") }
        let root = "disk:/" + folder
        let catalogs = try await inventory(root + "/Music Catalog").filter { Self.catalogHashFromName($0.key) != nil }
        let dbRoot = root + "/Rekordbox Database"
        var snapshots = try await inventory(dbRoot).filter {
            $0.value.type == "file" && $0.key.hasPrefix("Rekordbox_Backup_DB_") && $0.key.lowercased().hasSuffix(".zip")
        }
        do {
            let manifests = try await inventory(dbRoot + "/Snapshots").filter { Self.databaseManifestHash($0.key) != nil }
            snapshots.merge(manifests) { _, new in new }
        } catch let error as CloudHTTPError where error.status == 404 {}
        guard !catalogs.isEmpty, !snapshots.isEmpty else {
            throw invalid("В этой папке нет полного комплекта каталога и базы (ZIP или снимок).")
        }
        var exports: [String: CloudResource] = [:]
        do {
            exports = try await inventory(root + "/XML Backup").filter {
                $0.value.type == "file" && $0.key.lowercased().hasSuffix(".xml")
            }
        } catch let error as CloudHTTPError where error.status == 404 {}
        return RestoreIndex(root: root, catalogs: catalogs, snapshots: snapshots, exports: exports)
    }

    @concurrent func prepareRestore(_ index: RestoreIndex, catalog: String, snapshot: String, xml: String) async throws -> RestorePlan {
        guard let c = index.catalogs[catalog], let ch = Self.catalogHashFromName(catalog),
              let s = index.snapshots[snapshot] else {
            throw invalid("Выберите каталог и снимок базы.")
        }
        let root = index.root
        let records = try await readMusicCatalog(path: root + "/Music Catalog/" + catalog,
                                                 resource: c, hash: ch, root: root).records
        let database: DatabaseSnapshotManifest?
        let archive: RestoreItem?
        let partsRoot = root + "/Rekordbox Database/Parts"
        let remoteParts: [String: CloudResource]
        if let sh = Self.databaseManifestHash(snapshot) {
            database = try await readDatabaseManifest(path: root + "/Rekordbox Database/Snapshots/" + snapshot,
                                                       resource: s, hash: sh)
            remoteParts = try await inventory(partsRoot)
            archive = nil
        } else {
            guard try safeComponents(snapshot).count == 1, snapshot.hasPrefix("Rekordbox_Backup_DB_"),
                  snapshot.lowercased().hasSuffix(".zip"), s.type == "file", let size = s.size, size > 0,
                  let hash = s.sha256?.lowercased(), hash.utf8.count == 64, hash.allSatisfy(\.isHexDigit)
            else { throw invalid("Не удалось подтвердить размер или SHA-256 архива базы.") }
            archive = RestoreItem(source: root + "/Rekordbox Database/" + snapshot,
                                  relative: snapshot, bytes: size, sha256: hash)
            database = nil
            remoteParts = [:]
        }
        let remote = try await inventory(root)
        var required: Int64 = 64 * 1024 * 1024
        func reserve(_ size: Int64) throws {
            guard size >= 0, required <= Int64.max - size else { throw invalid("Некорректный размер копии.") }
            required += size
        }
        try reserve(c.size ?? 0)
        try reserve(s.size ?? 0)
        var paths = Set<String>()
        for file in database?.files ?? [] {
            let path = file.relativePath
            _ = try safeComponents(path)
            guard path == "master.db" || Self.databaseOptionalFiles.contains(path) ||
                    path.hasPrefix("share/PIONEER/USBANLZ/"),
                  paths.insert(path.lowercased()).inserted else { throw invalid("Конфликт имён в базе или неизвестный файл.") }
            try reserve(file.sizeBytes)
        }
        let parts = try (database?.parts ?? []).map { part -> RestoreItem in
            guard let name = Self.verifiedDatabasePartName(part, in: remoteParts) else {
                throw invalid("Нет подтверждённой части базы \(part.sha256.prefix(12)).")
            }
            try reserve(part.sizeBytes)
            return RestoreItem(source: partsRoot + "/" + name, relative: ".parts/" + part.sha256,
                               bytes: part.sizeBytes, sha256: part.sha256)
        }
        paths.removeAll()
        var music: [RestoreItem] = []
        for record in records {
            try Task.checkCancellation()
            let name = String(record.cloudPath.dropFirst(root.count + 1))
            guard try safeComponents(name).count == 1, let item = remote[name], item.type == "file",
                  item.size == record.sizeBytes, item.sha256?.lowercased() == record.sha256 else {
                throw invalid("Отсутствует трек или не совпадает SHA-256 — \(name)")
            }
            guard record.originalPath.hasPrefix("/") else { throw invalid("Неверный исходный путь трека.") }
            let path = String(record.originalPath.dropFirst())
            guard try safeComponents(path).last == record.originalFileName else { throw invalid("Не совпадает имя трека.") }
            // Catalogs are cumulative. Preserve every revision without overwriting the first.
            let relative = paths.insert(path.lowercased()).inserted ? "Music/" + path : "Versions/" + name
            try reserve(record.sizeBytes)
            music.append(RestoreItem(source: record.cloudPath, relative: relative, bytes: record.sizeBytes, sha256: record.sha256))
        }
        var export: RestoreItem?
        if !xml.isEmpty {
            guard try safeComponents(xml).count == 1, let item = index.exports[xml],
                  let size = item.size, size > 0, let digest = item.sha256?.lowercased(),
                  digest.count == 64, digest.allSatisfy(\.isHexDigit) else { throw invalid("Не подтверждён XML.") }
            try reserve(size)
            try reserve(size)
            export = RestoreItem(source: root + "/XML Backup/" + xml, relative: "rekordbox.xml", bytes: size, sha256: digest)
        }
        return RestorePlan(catalog: catalog, snapshot: snapshot, records: records, music: music,
                           parts: parts, xml: export, database: database, archive: archive, required: required)
    }

    func fetch(_ item: RestoreItem, to output: URL) async throws {
        for attempt in 0...2 {
            do {
                let (data, status) = try await api("/resources/download", query: [.init(name: "path", value: item.source)])
                guard status == 200 else { throw CloudHTTPError(status: status) }
                let link = try decoded(CloudUploadLink.self, data)
                guard var url = URL(string: link.href), link.templated != true,
                      (link.method ?? "GET").uppercased() == "GET" else { throw invalid("Некорректная ссылка.") }
                // The session delegate blocks automatic redirects. Never send OAuth to storage.
                for _ in 0...5 {
                    try Task.checkCancellation()
                    guard Self.validCatalogDownloadURL(url) else { throw invalid("Небезопасная ссылка скачивания.") }
                    var request = URLRequest(url: url)
                    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                    let (temp, response) = try await session.download(for: request)
                    defer { try? FileManager.default.removeItem(at: temp) }
                    guard let http = response as? HTTPURLResponse else { throw invalid("Нет ответа хранилища.") }
                    if [301,302,303,307,308].contains(http.statusCode),
                       let location = http.value(forHTTPHeaderField: "Location"),
                       let next = URL(string: location, relativeTo: url)?.absoluteURL {
                        url = next
                        continue
                    }
                    guard http.statusCode == 200 else { throw CloudHTTPError(status: http.statusCode) }
                    guard try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(exactly: item.bytes) else {
                        throw invalid("Неверный размер — \(item.relative)")
                    }
                    try FileManager.default.copyItem(at: temp, to: output)
                    guard try Self.hash(output).sha256 == item.sha256 else { throw invalid("Ошибка SHA-256 — \(item.relative)") }
                    return
                }
                throw invalid("Слишком много перенаправлений.")
            } catch {
                try Task.checkCancellation()
                let failure: Error = (error as? URLError).map { CloudTransportFailure($0, message: "Сбой скачивания. Проверьте сеть.") } ?? error
                guard let delay = retryDelay(failure, attempt: attempt) else { throw failure }
                try await Task.sleep(nanoseconds: delay)
            }
        }
    }

    private static func assemble(_ file: DatabaseFileRecord, in stage: URL, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw invalid("Не удалось создать \(file.relativePath).") }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        for slice in file.slices {
            try Task.checkCancellation()
            let input = try FileHandle(forReadingFrom: stage.appendingPathComponent(".parts/" + slice.partSHA256))
            defer { try? input.close() }
            try input.seek(toOffset: UInt64(slice.offset))
            var left = Int(slice.length)
            while left > 0 {
                try Task.checkCancellation()
                guard let bytes = try input.read(upToCount: min(left, 1048576)), !bytes.isEmpty else {
                    throw invalid("Неполная часть базы.")
                }
                try output.write(contentsOf: bytes)
                left -= bytes.count
            }
        }
        try output.close()
        guard try Self.hash(url).sha256 == file.sha256 else { throw invalid("Ошибка SHA-256 — \(file.relativePath)") }
    }

    @concurrent func restore(_ plan: RestorePlan, into parent: URL, localObjects: URL? = nil, nativeSix: Bool = false,
                 progress: @Sendable (Int, String) async -> Void) async throws -> URL {
        let fm = FileManager.default
        let root = parent.resolvingSymlinksInPath().standardizedFileURL
        let outputDrive = try DiskSafety(root)
        let inputDrive = try localObjects.map { try DiskSafety($0) }
        let components = root.pathComponents.map { $0.lowercased() }
        var ancestor = root
        while ancestor.path != "/" {
            if fm.fileExists(atPath: ancestor.appendingPathComponent("master.db").path) {
                throw invalid("Выберите папку вне базы Rekordbox.")
            }
            let next = ancestor.deletingLastPathComponent()
            if next.path == ancestor.path { break }
            ancestor = next
        }
        guard !components.contains(where: { ["cloudstorage", "mobile documents", "yandex.disk", "yandexdisk", "яндекс.диск"].contains($0) }),
              try root.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem != true else {
            throw invalid("Выберите локальную папку вне облачной синхронизации.")
        }
        guard root.isFileURL, try BackupEngine.freeBytes(at: root) >= plan.required else {
            throw invalid("Недостаточно свободного места на диске.")
        }
        if outputDrive.isFAT {
            for item in plan.music + [plan.archive,plan.xml].compactMap({$0}) {
                try DiskSafety.validateSize(item.bytes,fat:true,file:item.relative)
            }
            for file in plan.files { try DiskSafety.validateSize(file.sizeBytes,fat:true,file:file.relativePath) }
        }
        let id = UUID().uuidString
        let stage = root.appendingPathComponent(".RMB-\(id).partial", isDirectory: true)
        let final = root.appendingPathComponent("Rekordbox Restore \(id.prefix(8))", isDirectory: true)
        try Task.checkCancellation()
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var published = false
        defer { if !published && outputDrive.connected() { try? fm.removeItem(at: stage) } }
        func target(_ relative: String) throws -> URL {
            try outputDrive.check()
            let names = try safeComponents(relative)
            var dir = stage
            for component in names.dropLast() {
                dir.appendPathComponent(component, isDirectory: true)
                if mkdir(dir.path, 0o700) != 0 {
                    var info = stat()
                    guard errno == EEXIST, lstat(dir.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                        throw invalid("Конфликт пути — \(relative)")
                    }
                }
            }
            return dir.appendingPathComponent(names.last!, isDirectory: false)
        }
        var done = 0
        for item in plan.parts + [plan.archive, plan.xml].compactMap({ $0 }) + plan.music {
            try Task.checkCancellation()
            await progress(done, item.relative)
            let output = try target(item.relative)
            if let localObjects {
                let source = localObjects.appendingPathComponent(item.sha256)
                try inputDrive?.check()
                guard try source.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else { throw DriveLost() }
                do {
                    _ = try outputDrive.copy(source,to:output,bytes:item.bytes,expected:item.sha256) { _ in try inputDrive?.check() }
                } catch let error as NSError where error.domain == "RekordboxBackup" {
                    throw CloudFailure(message:error.localizedDescription)
                }
            } else {
                try await fetch(item, to: output)
            }
            done += 1
        }
        if plan.database != nil { _ = try target("Database/share/PIONEER/USBANLZ/placeholder") }
        for file in plan.files {
            try Task.checkCancellation()
            if done % 100 == 0 { await progress(done, file.relativePath) }
            try Self.assemble(file, in: stage, to: target("Database/" + file.relativePath))
            done += 1
        }
        if !plan.parts.isEmpty { try fm.removeItem(at: stage.appendingPathComponent(".parts")) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(plan.music).write(to: target("MusicPaths.json"), options: .withoutOverwriting)
        if let db = plan.database {
            try encoder.encode(db).write(to: target("Database.json"), options: .withoutOverwriting)
        } else if let archive = plan.archive {
            try encoder.encode(archive).write(to: target("Archive.json"), options: .withoutOverwriting)
        }
        try encoder.encode(MusicCatalogSnapshot(schemaVersion: 1, records: plan.records))
            .write(to: target("Catalog.json"), options: .withoutOverwriting)
        let xmlStatus = try Self.relocatedXML(plan, stage: stage, final: final)
        let note: String
        if nativeSix, let archive = plan.archive {
            let count = try SixStore.inspect(try target(archive.relative))
            guard count == plan.music.count, xmlStatus.hasPrefix("Relocated.xml") else {
                throw invalid("Нельзя подтвердить все пути XML или количество записей в ZIP.")
            }
            note = """
            Rekordbox 6 • \(count) записей. Снимок \(plan.snapshot)
            \(xmlStatus)
            На новом Mac сначала сохраните текущую библиотеку. В Rekordbox 6 используйте File → Library → Restore Library и выберите \(archive.relative).
            Эта операция может заменить текущую библиотеку. Для отсутствующих треков укажите папку Music в настройках Auto Relocate и выполните поиск. Сверьте пути, особенно для одинаковых имён.
            Relocated.xml — запасной вариант с новыми путями, не импортируйте его поверх восстановленной коллекции.
            """
        } else {
        note = """
        \(xmlStatus)
        \(plan.snapshot)
        \(plan.catalog)
        \(plan.xml?.source ?? "Без XML")
        \(plan.archive == nil ? "Database — копия файлов Rekordbox с исходными ссылками на музыку." : "База сохранена в исходном ZIP. SHA-256 проверен, содержимое не распаковано и не проверено.")
        Music — исходные пути внутри этой папки. Versions — другие версии тех же путей.
        Сопоставьте cloudPath в Catalog.json с source в MusicPaths.json.
        Накопительный каталог не определяет активную версию трека.
        База и XML не переписаны. Для переноса на другой Mac может понадобиться поиск пропавших файлов.
        Не заменяйте рабочую базу без отдельной резервной копии. Это не ZIP для команды Restore Library.
        """
        }
        try Data(note.utf8).write(to: target("Readme.txt"), options: .withoutOverwriting)
        try Task.checkCancellation()
        try outputDrive.check()
        try SixStore.publish(stage,final)
        published = true
        return final
    }
}
