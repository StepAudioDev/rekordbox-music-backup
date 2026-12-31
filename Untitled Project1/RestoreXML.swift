import Foundation

nonisolated extension YandexBackup {
    // Keep the verified original unchanged. Only publish a second XML when all
    // collection locations can be resolved without guessing the active revision.
    static func relocatedXML(_ plan: RestorePlan, stage: URL, final: URL) throws -> String {
        guard let xml = plan.xml else { return "XML не выбран." }
        let skip = "Создан только исходный XML. Проверьте пути к музыке вручную."
        guard xml.bytes <= 64 * 1024 * 1024 else { return skip }
        let data = try Data(contentsOf: stage.appendingPathComponent(xml.relative))
        guard let string = String(data: data, encoding: .utf8),
              !string.contains("\0"), !string.contains("<!DOCTYPE"), !string.contains("<!ENTITY"),
              let doc = try? XMLDocument(xmlString: string, options: [.nodeLoadExternalEntitiesNever]),
              let root = doc.rootElement(), root.name == "DJ_PLAYLISTS",
              let collection = root.elements(forName: "COLLECTION").first else { return skip }
        let tracks = collection.elements(forName: "TRACK")
        guard !tracks.isEmpty else { return skip }
        var paths: [String: [String]] = [:]
        for (record, item) in zip(plan.records, plan.music) {
            paths[record.originalPath, default: []].append(item.relative)
        }
        var unmatched = 0
        for track in tracks {
            try Task.checkCancellation()
            guard let attr = track.attribute(forName: "Location"), let source = attr.stringValue,
                  let url = URL(string: source.replacingOccurrences(of: "#", with: "%23")
                    .replacingOccurrences(of: "?", with: "%3F")), url.isFileURL,
                  let matches = paths[url.standardizedFileURL.path], matches.count == 1,
                  let path = matches.first else {
                unmatched += 1
                continue
            }
            let location = final.appendingPathComponent(path, isDirectory: false).absoluteString
            attr.stringValue = "file://localhost" + location.dropFirst("file://".count)
        }
        guard unmatched == 0 else {
            return "\(skip) Отсутствуют или имеют несколько версий — \(unmatched) из \(tracks.count)."
        }
        doc.characterEncoding = "UTF-8"
        try doc.xmlData(options: [.nodeCompactEmptyElement]).write(
            to: stage.appendingPathComponent("Relocated.xml"), options: .withoutOverwriting)
        return "Relocated.xml содержит новые пути для \(tracks.count) треков. После перемещения папки пути изменятся."
    }
}
