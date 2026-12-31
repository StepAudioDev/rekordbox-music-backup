import Foundation
@main struct LocalTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let track = root.appendingPathComponent("Тест + 1.mp3")
        try Data("dummy".utf8).write(to: track)
        let xml = root.appendingPathComponent("library.xml")
        let item = "<TRACK Location=\"\(track.absoluteString)\"/>"
        try Data("<DJ_PLAYLISTS><COLLECTION>\(item)\(item)<TRACK Location=\"\(track.absoluteString)x\"/></COLLECTION><PLAYLISTS>\(item)</PLAYLISTS></DJ_PLAYLISTS>".utf8).write(to: xml)
        let summary = try BackupEngine.analyzeLibrary(xmlURL: xml)
        print(summary)
        let external = ProcessInfo.processInfo.environment["RB6_TEST_VOLUME"].map { URL(fileURLWithPath:$0) }
        let dest = (external ?? root).appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:dest) }
        for i in 0...1 {
            let result = try BackupEngine.run(xmlURL: xml, destinationURL: dest)
            print(result.copiedCount, result.missingCount, result.duplicateCount, result.failedCount)
            precondition(result.failedCount == 0 && result.missingCount == 1 && result.copiedCount == 1 && result.duplicateCount == 1)
            let checked = try BackupEngine.audit(xmlURL:xml,destinationURL:dest)
            precondition(checked == 1)
            let csv = try String(contentsOf: result.reportURL, encoding: .utf8)
            precondition(csv.contains("Тест") && (i == 0 || csv.contains("Скопирован ранее")))
        }
        let output = dest.appendingPathComponent(track.lastPathComponent)
        try Data("ERROR".utf8).write(to:output)
        do {
            _ = try BackupEngine.audit(xmlURL:xml,destinationURL:dest)
            fatalError("damaged legacy backup accepted")
        } catch let e as NSError where e.code == 86 { print("PASS local audio-only audit and corruption detection") }
    }
}
