import Foundation
import CryptoKit

nonisolated func sha(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

nonisolated final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    static let root = "disk:/Test"
    static let a = Data("1234playlist".utf8), b = Data("5678analyzeWAL".utf8)
    static let xml = #"<DJ_PLAYLISTS><COLLECTION><TRACK TrackID="1" Location="file://localhost/Users/Test/one.mp3"/></COLLECTION><PLAYLISTS><NODE><TRACK Key="1"/></NODE></PLAYLISTS></DJ_PLAYLISTS>"#
    static let music = "Тест + 1.mp3"
    static var files: [String: Data] = {
        let first = sha(a), second = sha(b)
        let db = root + "/Rekordbox Database"
        var items = [db + "/Parts/DBPart_\(first).backup": a, db + "/Parts/DBPart_\(second).bin": b,
                     root + "/XML Backup/export.xml": Data(xml.utf8)]
        items[db + "/Rekordbox_Backup_DB_test.zip"] = Data("mock archive".utf8)
        typealias Y = YandexBackup
        func file(_ name: String, _ content: String, _ part: String, _ offset: Int64) -> Y.DatabaseFileRecord {
            let bytes = Data(content.utf8)
            return .init(relativePath: name, sizeBytes: Int64(bytes.count), sha256: sha(bytes),
                         slices: [.init(partSHA256: part, offset: offset, length: Int64(bytes.count))])
        }
        for mode in ["valid", "badHash", "traversal", "bounds", "unknown"] {
            let master = Y.DatabaseFileRecord(relativePath: "master.db", sizeBytes: 8,
                sha256: sha(Data((mode == "badHash" ? "1234xxxx" : "12345678").utf8)),
                slices: [.init(partSHA256: first, offset: 0, length: 4),
                         .init(partSHA256: second, offset: mode == "bounds" ? 100 : 0, length: 4)])
            let manifest = Y.DatabaseSnapshotManifest(schemaVersion: 2, format: "RekordboxMusicBackup-Parts",
                files: [master, file(mode == "unknown" ? "unknown" : "smartlist.xml", "playlist", first, 4),
                        file("master.db-wal", "WAL", second, 11),
                        file("share/PIONEER/USBANLZ/" + (mode == "traversal" ? "../../outside" : "001/test.DAT"), "analyze", second, 4)],
                parts: [.init(sha256: first, sizeBytes: Int64(a.count)), .init(sha256: second, sizeBytes: Int64(b.count))])
            let data = try! JSONEncoder().encode(manifest)
            let name = db + "/Snapshots/DBSnapshot_" + sha(data) + ".json"
            items[name] = data
            modes[mode] = name.components(separatedBy: "/").last!
        }
        let records = ["a", "b", "one"].map { revision in
            let path = root + "/" + revision + ".mp3"
            let data = Data(revision.utf8)
            items[path] = data
            let music = revision == "one" ? "one.mp3" : FixtureProtocol.music
            return MusicCatalogRecord(title: "Title", artist: "Artist", originalFileName: music,
                                      originalPath: "/Users/Test/" + music, cloudPath: path, sha256: sha(data), sizeBytes: Int64(data.count))
        }
        let data = try! JSONEncoder().encode(MusicCatalogSnapshot(schemaVersion: 1, records: records))
        items[root + "/Music Catalog/MusicCatalog_" + sha(data) + ".json"] = data
        return items
    }()
    static var modes: [String: String] = [:]
    static var fault = ""
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        if emulateBackup(url) {return}
        precondition(request.httpMethod == "GET")
        let auth = request.value(forHTTPHeaderField: "Authorization")
        let data: Data
        if url.host == "cloud-api.yandex.net" {
            precondition(auth == "OAuth mock")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            let path = query.first { $0.name == "path" }!.value!
            if url.path.hasSuffix("/download") {
                let host = Self.fault == "host" && path.hasSuffix(".mp3") ? "invalid.example" : "storage.yandex.net"
                data = try! JSONSerialization.data(withJSONObject: ["href":"https://" + host + "/" + sha(Data(path.utf8))])
            } else {
                precondition(url.path == "/v1/disk/resources")
                var list = [[String:Any]]()
                for (key, bytes) in Self.files where key.hasPrefix(path + "/") {
                    let name = String(key.dropFirst(path.count + 1))
                    if name.contains("/") || (Self.fault == "missing" && name.hasSuffix(".bin")) { continue }
                    list.append(["name": name, "type":"file", "sha256":sha(bytes), "size":bytes.count])
                }
                data = try! JSONSerialization.data(withJSONObject: ["type":"dir", "_embedded":["total":list.count, "items":list]])
            }
        } else {
            precondition(auth == nil && url.host == "storage.yandex.net")
            let pair = Self.files.first { sha(Data($0.key.utf8)) == url.lastPathComponent }!
            data = Self.fault == "corrupt" && pair.key.hasSuffix(".mp3") ? Data("x".utf8) : pair.value
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Length": String(data.count)])!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: data)
        client!.urlProtocolDidFinishLoading(self)
    }
}

@main struct CloudTests {
    static func main() async throws {
        try await SixTests.run()
        let client = YandexBackup(token: "mock")
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let sentinel = root.appendingPathComponent("original.db")
        try Data("original".utf8).write(to: sentinel)
        let index = try await client.restoreIndex(folder: "Test")
        let archiveName = "Rekordbox_Backup_DB_test.zip"
        let old = try await client.prepareRestore(index, catalog: index.catalogs.keys.first!, snapshot: archiveName, xml: "")
        let folder = try await client.restore(old, into: root) { _, _ in }
        let bytes = try Data(contentsOf: folder.appendingPathComponent(archiveName))
        precondition(bytes == Data("mock archive".utf8) && !fm.fileExists(atPath: folder.appendingPathComponent("Database").path))
        print("PASS legacy ZIP preserved")
        for mode in ["valid", "badHash", "traversal", "bounds", "unknown", "missing", "host", "corrupt", "cancel"] {
            FixtureProtocol.fault = mode
            let before = try fm.contentsOfDirectory(atPath: root.path).sorted()
            do {
                let plan = try await client.prepareRestore(index, catalog: index.catalogs.keys.first!,
                    snapshot: FixtureProtocol.modes[mode] ?? FixtureProtocol.modes["valid"]!, xml: "export.xml")
                let task = Task {
                    try await client.restore(plan, into: root) { done, _ in
                        if mode == "cancel" && done == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                    }
                }
                let output = try await task.value
                precondition(mode == "valid")
                for (name, value) in ["Database/master.db":"12345678", "Database/master.db-wal":"WAL",
                    "Database/smartlist.xml":"playlist", "Database/share/PIONEER/USBANLZ/001/test.DAT":"analyze",
                    "Music/Users/Test/" + FixtureProtocol.music:"a", "Versions/b.mp3":"b", "rekordbox.xml":FixtureProtocol.xml] {
                    let bytes = try Data(contentsOf: output.appendingPathComponent(name))
                    precondition(bytes == Data(value.utf8))
                }
                let relocated = try XMLDocument(contentsOf: output.appendingPathComponent("Relocated.xml"))
                let url = try relocated.nodes(forXPath: "/DJ_PLAYLISTS/COLLECTION/TRACK/@Location").first!.stringValue!
                let audio = try Data(contentsOf: URL(string: url)!)
                let key = try relocated.nodes(forXPath: "//NODE/TRACK/@Key").first?.stringValue
                precondition(audio == Data("one".utf8) && key == "1")
                print("PASS", mode, "Relocated.xml + playlist")
                let original = output.appendingPathComponent("Database")
                let protectedPaths = [original, root.appendingPathComponent("CloudStorage")]
                try fm.createDirectory(at: protectedPaths[1], withIntermediateDirectories: false)
                for path in protectedPaths {
                    let initial = try fm.contentsOfDirectory(atPath: path.path)
                    do {
                        _ = try await client.restore(plan, into: path) { _, _ in }
                        fatalError("Unexpected destination")
                    } catch let error as CloudFailure {
                        let current = try fm.contentsOfDirectory(atPath: path.path)
                        precondition(Set(initial) == Set(current))
                        print("PASS destination", error.message)
                    }
                }
                let ambiguous = FixtureProtocol.xml.replacingOccurrences(of: "one.mp3", with: FixtureProtocol.music.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!)
                let fixture = root.appendingPathComponent("rekordbox.xml")
                try Data(ambiguous.utf8).write(to: fixture)
                let notice = try YandexBackup.relocatedXML(plan, stage: root, final: output)
                precondition(notice.contains("1 из 1") && !fm.fileExists(atPath: root.appendingPathComponent("Relocated.xml").path))
                print("PASS ambiguous revision")
            } catch {
                if mode == "valid" { throw error }
                let after = try fm.contentsOfDirectory(atPath: root.path).sorted()
                precondition(before == after)
                print("PASS", mode, error.localizedDescription)
            }
            let untouched = try Data(contentsOf: sentinel)
            precondition(untouched == Data("original".utf8))
        }
    }
}
