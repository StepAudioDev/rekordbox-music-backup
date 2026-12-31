import Foundation

// MARK: - Модель трека

struct Track {
let name: String
let artist: String
let location: String
}

// MARK: - Результат копирования

struct CopyResult: Identifiable {
let id = UUID()
let name: String
let artist: String
let source: String
let destination: String
let status: String
}

// MARK: - Итог резервного копирования

struct BackupSummary {
let totalCount: Int
let copiedCount: Int
let missingCount: Int
let failedCount: Int
let duplicateCount: Int
let reportURL: URL
let results: [CopyResult]
}

// MARK: - Парсер Rekordbox XML

nonisolated final class RekordboxParser: NSObject, XMLParserDelegate {

    private(set) var tracks: [Track] = []
    private var isInsideCollection = false

    func parse(xmlURL: URL) throws -> [Track] {

        tracks.removeAll()
        isInsideCollection = false

        guard let parser = XMLParser(contentsOf: xmlURL) else {
            throw NSError(
                domain: "RekordboxBackup",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey: "Не удалось открыть XML-файл."
                ]
            )
        }

        parser.delegate = self

        guard parser.parse() else {
            throw parser.parserError ?? NSError(
                domain: "RekordboxBackup",
                code: 2,
                userInfo: [
                    NSLocalizedDescriptionKey: "Ошибка чтения XML."
                ]
            )
        }

        return tracks
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {

        if elementName == "COLLECTION" {
            isInsideCollection = true
            return
        }

        guard isInsideCollection,
              elementName == "TRACK" else {
            return
        }

        let name = attributeDict["Name"] ?? "Без названия"
        let artist = attributeDict["Artist"] ?? "Неизвестный исполнитель"
        let location = attributeDict["Location"] ?? ""

        tracks.append(
            Track(
                name: name,
                artist: artist,
                location: location
            )
        )
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {

        if elementName == "COLLECTION" {
            isInsideCollection = false
        }
    }
}

// MARK: - Движок резервного копирования

nonisolated enum BackupEngine {
private static let fileManager = FileManager.default
    struct SavedTrack: Codable, Sendable {
            let sourcePath: String
            let destinationPath: String
            let fileSize: Int64
            let modificationDate: Date?
            var sha256: String? = nil
        }

        struct BackupState: Codable, Sendable {
            let xmlPath: String
            let destinationPath: String
            var completedTracks: [String: SavedTrack]
            var updatedAt: Date
        }
    private static func stateFileURL(destinationURL: URL) -> URL {
            destinationURL.appendingPathComponent(".rekordbox_backup_state.json")
        }

        private static func saveState(
            _ state: BackupState,
            destinationURL: URL
        ) throws {
            let data = try JSONEncoder().encode(state)

            try data.write(
                to: stateFileURL(destinationURL: destinationURL),
                options: .atomic
            )
        }
    private static func loadState(
            xmlURL: URL,
            destinationURL: URL
        ) throws -> BackupState {

            let url = stateFileURL(destinationURL: destinationURL)
            let xmlPath = xmlURL.standardizedFileURL.path
            let destinationPath = destinationURL.standardizedFileURL.path

            if fileManager.fileExists(atPath: url.path) {

                let data = try Data(contentsOf: url)
                let state = try JSONDecoder().decode(
                    BackupState.self,
                    from: data
                )

                guard state.xmlPath == xmlPath,
                      state.destinationPath == destinationPath else {
                    throw NSError(
                        domain: "RekordboxBackup",
                        code: 7,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "В этой папке сохранено состояние другой резервной копии."
                        ]
                    )
                }

                return state
            }

            return BackupState(
                xmlPath: xmlPath,
                destinationPath: destinationPath,
                completedTracks: [:],
                updatedAt: Date()
            )
        }
    private static func isAlreadyCopied(
            sourceURL: URL,
            savedTrack: SavedTrack
        ) -> Bool {

            guard sourceURL.standardizedFileURL.path == savedTrack.sourcePath else {
                return false
            }

            guard let sourceAttributes = try? fileManager.attributesOfItem(
                atPath: sourceURL.path
            ),
            let destinationAttributes = try? fileManager.attributesOfItem(
                atPath: savedTrack.destinationPath
            ),
            let sourceSize = sourceAttributes[.size] as? NSNumber,
            let destinationSize = destinationAttributes[.size] as? NSNumber else {
                return false
            }

            let modificationDate = sourceAttributes[.modificationDate] as? Date

            return sourceSize.int64Value == savedTrack.fileSize &&
                destinationSize.int64Value == savedTrack.fileSize &&
                modificationDate == savedTrack.modificationDate
        }
    struct BackupProgress: Sendable {
            let totalCount: Int
            let processedCount: Int
            let copiedCount: Int
            let copiedBytes: Int64
            let totalBytes: Int64
            let elapsedTime: TimeInterval

            var fraction: Double {
                guard totalCount > 0 else { return 0 }
                return Double(processedCount) / Double(totalCount)
            }

            var percentage: Double {
                fraction * 100
            }

            var speedMB: Double {
                guard elapsedTime > 0 else { return 0 }
                return Double(copiedBytes) / elapsedTime / 1_000_000
            }

            var remainingTime: TimeInterval {
                guard copiedBytes > 0, elapsedTime > 0 else {
                    return 0
                }

                let bytesPerSecond = Double(copiedBytes) / elapsedTime
                let remainingBytes = max(0, totalBytes - copiedBytes)

                return Double(remainingBytes) / bytesPerSecond
            }
        }
    struct LibrarySummary: Sendable {
            let totalCount: Int
            let foundCount: Int
            let missingCount: Int
            let duplicateCount: Int
            let requiredBytes: Int64
        }
    static func savedTrackCount(
            xmlURL: URL,
            destinationURL: URL
        ) throws -> Int {

            let tracks = try RekordboxParser().parse(xmlURL: xmlURL)

            let state = try loadState(
                xmlURL: xmlURL,
                destinationURL: destinationURL
            )

            var count = 0
            var checked = Set<String>()

            for track in tracks {

                guard let url = URL(string: track.location
                    .replacingOccurrences(of: "#", with: "%23")
                    .replacingOccurrences(of: "?", with: "%3F")),
                    url.isFileURL else {
                    continue
                }

                let path = url.standardizedFileURL.path

                guard checked.insert(path).inserted else {
                    continue
                }

                if let savedTrack = state.completedTracks[path],
                   isAlreadyCopied(
                       sourceURL: url,
                       savedTrack: savedTrack
                   ) {
                    count += 1
                }
            }

            return count
        }
    static func remainingBytes(
            xmlURL: URL,
            destinationURL: URL
        ) throws -> Int64 {

            let tracks = try RekordboxParser().parse(xmlURL: xmlURL)

            let state = try loadState(
                xmlURL: xmlURL,
                destinationURL: destinationURL
            )

            var bytes: Int64 = 0
            var checked = Set<String>()

            for track in tracks {

                guard let url = URL(string: track.location
                    .replacingOccurrences(of: "#", with: "%23")
                    .replacingOccurrences(of: "?", with: "%3F")),
                    url.isFileURL else {
                    continue
                }

                let path = url.standardizedFileURL.path

                guard fileManager.fileExists(atPath: path),
                      checked.insert(path).inserted else {
                    continue
                }

                if let savedTrack = state.completedTracks[path],
                   isAlreadyCopied(
                       sourceURL: url,
                       savedTrack: savedTrack
                   ) {
                    continue
                }

                let attributes = try fileManager.attributesOfItem(atPath: path)

                guard let size = attributes[.size] as? NSNumber else {
                    throw NSError(
                        domain: "RekordboxBackup",
                        code: 4,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "Не удалось определить размер файла."
                        ]
                    )
                }

                bytes += size.int64Value
            }

            return bytes
        }
    static func analyzeLibrary(xmlURL: URL) throws -> LibrarySummary {
            let tracks = try RekordboxParser().parse(xmlURL: xmlURL)

            var found = 0
            var missing = 0
            var duplicates = 0
            var bytes: Int64 = 0
            var checked = Set<String>()

            for track in tracks {
                guard let url = URL(string: track.location
                    .replacingOccurrences(of: "#", with: "%23")
                    .replacingOccurrences(of: "?", with: "%3F")),
                    url.isFileURL else {
                    missing += 1
                    continue
                }

                let path = url.standardizedFileURL.path

                guard fileManager.fileExists(atPath: path) else {
                    missing += 1
                    continue
                }

                found += 1

                guard checked.insert(path).inserted else {
                    duplicates += 1
                    continue
                }

                let attributes = try fileManager.attributesOfItem(atPath: path)

                guard let size = attributes[.size] as? NSNumber else {
                    throw NSError(
                        domain: "RekordboxBackup",
                        code: 4,
                        userInfo: [NSLocalizedDescriptionKey: "Не удалось определить размер файла: \(path)"]
                    )
                }

                bytes += size.int64Value
            }

            return LibrarySummary(
                totalCount: tracks.count,
                foundCount: found,
                missingCount: missing,
                duplicateCount: duplicates,
                requiredBytes: bytes
            )
        }

        static func freeBytes(at url: URL) throws -> Int64 {
            let attributes = try fileManager.attributesOfFileSystem(forPath: url.path)

            guard let size = attributes[.systemFreeSize] as? NSNumber else {
                throw NSError(
                    domain: "RekordboxBackup",
                    code: 5,
                    userInfo: [NSLocalizedDescriptionKey: "Не удалось определить свободное место"]
                )
            }

            return size.int64Value
        }
    // MARK: - Предварительный анализ библиотеки

        struct AnalysisSummary: Sendable {
            let totalCount: Int
            let foundCount: Int
            let missingCount: Int
            let duplicateCount: Int
            let requiredBytes: Int64
            let freeBytes: Int64

            var hasEnoughSpace: Bool {
                requiredBytes + 1_000_000_000 <= freeBytes
            }
        }

        static func analyze(
            xmlURL: URL,
            destinationURL: URL
        ) throws -> AnalysisSummary {
            let parser = RekordboxParser()
            let tracks = try parser.parse(xmlURL: xmlURL)

            var foundCount = 0
            var missingCount = 0
            var duplicateCount = 0
            var requiredBytes: Int64 = 0
            var checkedSources = Set<String>()

            for track in tracks {
                guard let url = URL(
                    string: track.location
                        .replacingOccurrences(of: "#", with: "%23")
                        .replacingOccurrences(of: "?", with: "%3F")
                ), url.isFileURL else {
                    missingCount += 1
                    continue
                }

                let path = url.standardizedFileURL.path

                guard fileManager.fileExists(atPath: path) else {
                    missingCount += 1
                    continue
                }

                foundCount += 1

                guard checkedSources.insert(path).inserted else {
                    duplicateCount += 1
                    continue
                }

                let attributes = try fileManager.attributesOfItem(
                    atPath: path
                )

                guard let size = attributes[.size] as? NSNumber else {
                    throw NSError(
                        domain: "RekordboxBackup",
                        code: 4,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "Не удалось определить размер файла: \(path)"
                        ]
                    )
                }

                requiredBytes += size.int64Value
            }

            let diskAttributes = try fileManager.attributesOfFileSystem(
                forPath: destinationURL.path
            )

            guard let freeSpace = diskAttributes[.systemFreeSize] as? NSNumber else {
                throw NSError(
                    domain: "RekordboxBackup",
                    code: 5,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "Не удалось определить свободное место на диске."
                    ]
                )
            }

            return AnalysisSummary(
                totalCount: tracks.count,
                foundCount: foundCount,
                missingCount: missingCount,
                duplicateCount: duplicateCount,
                requiredBytes: requiredBytes,
                freeBytes: freeSpace.int64Value
            )
        }
// MARK: CSV

private static func csvEscape(_ value: String) -> String {

    let escaped = value.replacingOccurrences(
        of: "\"",
        with: "\"\""
    )

    return "\"\(escaped)\""
}

// MARK: Уникальное имя файла

private static func uniqueDestination(
    directory: URL,
    fileName: String
) -> URL {

    let fileExtension =
        (fileName as NSString).pathExtension

    let baseName =
        (fileName as NSString).deletingPathExtension

    var destination =
        directory.appendingPathComponent(fileName)

    var counter = 1

    while fileManager.fileExists(
        atPath: destination.path
    ) {

        let newName: String

        if fileExtension.isEmpty {
            newName = "\(baseName)_\(counter)"
        } else {
            newName =
                "\(baseName)_\(counter).\(fileExtension)"
        }

        destination =
            directory.appendingPathComponent(newName)

        counter += 1
    }

    return destination
}

    static func audit(xmlURL: URL,destinationURL: URL) throws -> Int {
        let disk = try DiskSafety(destinationURL)
        let state = try loadState(xmlURL:xmlURL,destinationURL:destinationURL)
        guard !state.completedTracks.isEmpty else { throw NSError(domain:"RekordboxBackup",code:85,userInfo:[NSLocalizedDescriptionKey:"Нет записей о сохранённых треках."]) }
        for (path,track) in state.completedTracks {
            try disk.check()
            let file = URL(fileURLWithPath:track.destinationPath)
            guard file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == disk.path,
                  try file.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else { throw DriveLost() }
            let original = try track.sha256 ?? DiskSafety.digest(URL(fileURLWithPath:path))
            guard try DiskSafety.digest(file,check:disk.check) == original else {
                throw NSError(domain:"RekordboxBackup",code:86,userInfo:[NSLocalizedDescriptionKey:"Ошибка SHA-256 — \(file.lastPathComponent)"])
            }
        }
        return state.completedTracks.count
    }

// MARK: Запуск резервного копирования

    nonisolated static func run(
            xmlURL: URL,
            destinationURL: URL,
            expectedDrive: DiskSafety? = nil,
            onProgress: @Sendable (BackupProgress) -> Void = { _ in },
            shouldStop: @Sendable () -> Bool = { false }
        ) throws -> BackupSummary {

    if let expectedDrive { try expectedDrive.check() }
    let parser = RekordboxParser()

    let tracks = try parser.parse(xmlURL: xmlURL)

    guard !tracks.isEmpty else {
        throw NSError(
            domain: "RekordboxBackup",
            code: 3,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "В XML-файле не найдено треков."
            ]
        )
    }

    try expectedDrive?.check()
    if expectedDrive == nil { try fileManager.createDirectory(
        at: destinationURL,
        withIntermediateDirectories: true,
        attributes: nil
    )
    }
    let disk = try expectedDrive ?? DiskSafety(destinationURL)
    try disk.check()
    // Standardizing a path under /private/tmp can change once the directory exists.
    var backupState = try loadState(
        xmlURL: xmlURL,
        destinationURL: destinationURL
    )

    // MARK: Проверка свободного места

    var requiredBytes: Int64 = 0
    var checkedSources = Set<String>()

    for track in tracks {
        try disk.check()
        guard let url = URL(string: track.location
            .replacingOccurrences(of: "#", with: "%23")
            .replacingOccurrences(of: "?", with: "%3F")),
            url.isFileURL else {
            continue
        }

        let path = url.standardizedFileURL.path

        guard fileManager.fileExists(atPath: path),
              checkedSources.insert(path).inserted else {
            continue
        }

        let attributes = try fileManager.attributesOfItem(atPath: path)
        guard let size = attributes[.size] as? NSNumber else {
            throw NSError(
                domain: "RekordboxBackup",
                code: 4,
                userInfo: [
                    NSLocalizedDescriptionKey: "Не удалось определить размер файла: \(path)"
                ]
            )
        }

        if let savedTrack = backupState.completedTracks[path],
                       isAlreadyCopied(
                           sourceURL: URL(fileURLWithPath: path),
                           savedTrack: savedTrack
                       ) {
                        continue
                    }

                    try DiskSafety.validateSize(size.int64Value,fat:disk.isFAT,file:url.lastPathComponent)
                    requiredBytes += size.int64Value
    }

    let diskAttributes = try fileManager.attributesOfFileSystem(
        forPath: destinationURL.path
    )

    guard let freeSpace = diskAttributes[.systemFreeSize] as? NSNumber else {
        throw NSError(
            domain: "RekordboxBackup",
            code: 5,
            userInfo: [
                NSLocalizedDescriptionKey: "Не удалось определить свободное место на диске."
            ]
        )
    }

    let freeBytes = freeSpace.int64Value
    let reserveBytes: Int64 = 1_000_000_000

    if requiredBytes + reserveBytes > freeBytes {
        let requiredGB = Double(requiredBytes) / 1_000_000_000
        let freeGB = Double(freeBytes) / 1_000_000_000

        throw NSError(
            domain: "RekordboxBackup",
            code: 6,
            userInfo: [
                NSLocalizedDescriptionKey:
                    String(
                        format: "Недостаточно места на диске!\nВсего треков: %d\nОбъём музыки: %.2f ГБ\nСвободно: %.2f ГБ\nНеобходимый запас: 1 ГБ",
                        tracks.count,
                        requiredGB,
                        freeGB
                    )
            ]
        )
    }
    var copiedCount = 0
    var missingCount = 0
    var failedCount = 0
    var duplicateCount = 0
            var processedCount = 0
                    var copiedBytes: Int64 = 0
                    let startTime = ProcessInfo.processInfo.systemUptime

    var processedSources = Set<String>()

    var results: [CopyResult] = []

    // MARK: Копирование музыки

    for track in tracks {
        try disk.check()
        if shouldStop() {
                        break
                    }

                    defer {
                        processedCount += 1

                        onProgress(
                            BackupProgress(
                                totalCount: tracks.count,
                                processedCount: processedCount,
                                copiedCount: copiedCount,
                                copiedBytes: copiedBytes,
                                totalBytes: requiredBytes,
                                elapsedTime: ProcessInfo.processInfo.systemUptime - startTime
                            )
                        )
                    }

        guard
            let sourceURL = URL(string: track.location.replacingOccurrences(of: "#", with: "%23").replacingOccurrences(of: "?", with: "%3F")),
            sourceURL.isFileURL
        else {

            missingCount += 1

            results.append(
                CopyResult(



name: track.name,
                    artist: track.artist,
                    source: track.location,
                    destination: "",
                    status: "Некорректный путь"
                )
            )

            continue
        }

        let sourcePath = sourceURL.path

        guard fileManager.fileExists(
            atPath: sourcePath
        ) else {

            missingCount += 1

            results.append(
                CopyResult(
                    name: track.name,
                    artist: track.artist,
                    source: sourcePath,
                    destination: "",
                    status: "Файл не найден"
                )
            )

            continue
        }

        let standardizedPath =
            sourceURL.standardizedFileURL.path

        if processedSources.contains(
            standardizedPath
        ) {

            duplicateCount += 1

            results.append(
                CopyResult(
                    name: track.name,
                    artist: track.artist,
                    source: sourcePath,
                    destination: "",
                    status: "Повторный источник"
                )
            )

            continue
        }

        processedSources.insert(
            standardizedPath
        )
        if let savedTrack = backupState.completedTracks[standardizedPath],
                       isAlreadyCopied(
                           sourceURL: sourceURL,
                           savedTrack: savedTrack
                       ) {

                        copiedCount += 1

                        results.append(
                            CopyResult(
                                name: track.name,
                                artist: track.artist,
                                source: sourcePath,
                                destination: savedTrack.destinationPath,
                                status: "Скопирован ранее"
                            )
                        )

                        continue
                    }
        let fileName = sourceURL.lastPathComponent

        let targetURL = uniqueDestination(
            directory: destinationURL,
            fileName: fileName
        )

        do {

            let sourceBytes = try sourceURL.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? -1
            let sha = try disk.copy(sourceURL,to:targetURL,bytes:Int64(sourceBytes)) { sent in
                if shouldStop() { throw CancellationError() }
                onProgress(BackupProgress(totalCount:tracks.count,processedCount:processedCount,copiedCount:copiedCount,
                    copiedBytes:copiedBytes+sent,totalBytes:requiredBytes,elapsedTime:ProcessInfo.processInfo.systemUptime-startTime))
            }
            try disk.check()
            if let attributes = try? fileManager.attributesOfItem(atPath: targetURL.path),
                               let size = attributes[.size] as? NSNumber {
                                copiedBytes += size.int64Value
                            }
            do {
                                let sourceAttributes = try fileManager.attributesOfItem(
                                    atPath: sourceURL.path
                                )

                                guard let sourceSize = sourceAttributes[.size] as? NSNumber else {
                                    throw NSError(
                                        domain: "RekordboxBackup",
                                        code: 8,
                                        userInfo: [
                                            NSLocalizedDescriptionKey:
                                                "Не удалось определить размер файла."
                                        ]
                                    )
                                }

                                backupState.completedTracks[standardizedPath] = SavedTrack(
                                    sourcePath: standardizedPath,
                                    destinationPath: targetURL.path,
                                    fileSize: sourceSize.int64Value,
                                    modificationDate: sourceAttributes[.modificationDate] as? Date, sha256:sha
                                )

                                backupState.updatedAt = Date()

                                try disk.check()
                                try saveState(
                                    backupState,
                                    destinationURL: destinationURL
                                )

                                copiedCount += 1

                            } catch {
                                backupState.completedTracks.removeValue(
                                    forKey: standardizedPath
                                )
                                if disk.connected() && fileManager.fileExists(atPath: targetURL.path) {
                                                        try? fileManager.removeItem(at: targetURL)
                                                    }
                                throw NSError(
                                    domain: "RekordboxBackup",
                                    code: 9,
                                    userInfo: [
                                        NSLocalizedDescriptionKey:
                                            "Ошибка сохранения прогресса: \(error.localizedDescription)"
                                    ]
                                )
                            }
            results.append(
                CopyResult(
                    name: track.name,
                    artist: track.artist,
                    source: sourcePath,
                    destination: targetURL.path,
                    status: "Скопирован"
                )
            )

        } catch {

            try disk.check()
            if error is CancellationError { break }
            let backupError = error as NSError

                            if backupError.domain == "RekordboxBackup",
                               backupError.code == 9 {
                                throw error
                            }
            failedCount += 1

            results.append(
                CopyResult(
                    name: track.name,
                    artist: track.artist,
                    source: sourcePath,
                    destination: targetURL.path,
                    status:
                        "Ошибка копирования: " +
                        error.localizedDescription
                )
            )
        }
    }

    // MARK: CSV-отчёт

    var csv = """
    Название,Исполнитель,Исходный путь,Путь назначения,Статус
    """

    csv += "\n"

    for result in results {

        csv +=
            "\(csvEscape(result.name))," +
            "\(csvEscape(result.artist))," +
            "\(csvEscape(result.source))," +
            "\(csvEscape(result.destination))," +
            "\(csvEscape(result.status))\n"
    }

    let reportURL =
        destinationURL.appendingPathComponent(
            "Rekordbox_Backup_Report.csv"
        )

    try disk.check()
    try csv.write(
        to: reportURL,
        atomically: true,
        encoding: .utf8
    )

    // MARK: Итог

    return BackupSummary(
        totalCount: tracks.count,
        copiedCount: copiedCount,
        missingCount: missingCount,
        failedCount: failedCount,
        duplicateCount: duplicateCount,
        reportURL: reportURL,
        results: results
    )
}
}
