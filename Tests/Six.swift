import Foundation

enum SixTests {
    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:root) }
        let zip = root.appendingPathComponent("Rekordbox Backup.zip")
        let xml = root.appendingPathComponent("export.xml")
        let song = root.appendingPathComponent("Песня + 1.mp3")
        try Data("ONE".utf8).write(to:song)
        let element = "<TRACK Location=\"\(song.absoluteString)\"/>"
        let text = "<DJ_PLAYLISTS><COLLECTION>\(element)</COLLECTION></DJ_PLAYLISTS>"
        try Data(text.utf8).write(to:xml)
        try Data("<PROPERTIES><VALUE name=\"CONTENT_NUM\" val=\"1\"/><VALUE name=\"BACKUP_RB_VER\" val=\"60806\"/></PROPERTIES>".utf8).write(to:root.appendingPathComponent("contents.xml"))
        try Data("test".utf8).write(to:root.appendingPathComponent("master.db"))
        let pack = Process()
        pack.executableURL = URL(fileURLWithPath:"/usr/bin/zip")
        pack.currentDirectoryURL = root
        pack.arguments = ["-q",zip.path,"contents.xml","master.db"]
        try pack.run()
        pack.waitUntilExit()
        try fm.removeItem(at:root.appendingPathComponent("master.db"))
        let external = ProcessInfo.processInfo.environment["RB6_TEST_VOLUME"].map { URL(fileURLWithPath:$0).appendingPathComponent(UUID().uuidString) }
        if let external { try fm.createDirectory(at:external,withIntermediateDirectories:false) }
        defer { if let external { try? fm.removeItem(at:external) } }
        let disk = external ?? root
        let store = try SixStore(token:"",folder:"Test",disk:disk)
        let guardDisk = try DiskSafety(disk)
        if ProcessInfo.processInfo.environment["RB6_EXPECT_FAT"] == "1" { precondition(guardDisk.isFAT) }
        try DiskSafety.validateSize(4294967295,fat:true,file:"limit")
        do {
            try DiskSafety.validateSize(4294967296,fat:true,file:"oversize")
            fatalError("accepted 4 GiB")
        } catch let error as NSError where error.code == 83 { print("PASS FAT32 limit, 4294967295 accepted, 4294967296 rejected") }
        let active = disk.appendingPathComponent("interrupt")
        let away = disk.appendingPathComponent("away")
        try fm.createDirectory(at:active,withIntermediateDirectories:false)
        let interrupted = try SixStore(token:"",folder:"Test",disk:active)
        let payload = Data(repeating:0x42,count:8*1024*1024)
        try payload.write(to:song)
        do {
            _ = try await interrupted.backup(zip:zip,xml:xml,meter:{ sample in
                if sample.written > 524288 && sample.written < sample.total {
                    try! FileManager.default.moveItem(at:active,to:away)
                }
            }) { _ in }
            fatalError("interruption ignored")
        } catch is DriveLost {
            print("PASS disconnect during file, stopped")
        }
        try fm.moveItem(at:away,to:active)
        let resumed = try SixStore(token:"",folder:"Test",disk:active)
        let empty = try await resumed.list()
        precondition(empty.isEmpty)
        let objectDir = active.appendingPathComponent("RB6 Backup/Objects")
        let completed = try fm.contentsOfDirectory(atPath:objectDir.path).filter{ !$0.hasPrefix(".") }
        precondition(completed.count == 2)
        _ = try await resumed.backup(zip:zip,xml:xml,meter:{ sample in
            precondition(sample.total == payload.count && sample.rate > 0 && !sample.eta.isEmpty)
            if sample.written == sample.total {print("PASS resume only unfinished bytes",sample.total,sample.text)}
        }) { _ in }
        let resumedNames = try await resumed.list()
        precondition(resumedNames.count == 1)
        let note = try await resumed.audit(resumedNames[0]) { _ in }
        print("PASS verified resumed snapshot",note)
        let resumedOutput = try await resumed.restore(resumedNames[0],to:root){ _ in }
        let found = try RekordboxParser().parse(xmlURL:resumedOutput.appendingPathComponent("Relocated.xml"))
        let readBack = try Data(contentsOf:URL(string:found[0].location)!)
        precondition(readBack == payload)
        print("PASS resumed restore byte comparison")
        let objects = disk.appendingPathComponent("RB6 Backup/Objects")
        for (i,songText) in ["ONE","ONE","TWO"].enumerated() {
            try Data(songText.utf8).write(to:song)
            _ = try await store.backup(zip:zip,xml:xml){ _ in }
            let n = try fm.contentsOfDirectory(atPath:objects.path).filter { !$0.hasPrefix(".") }.count
            precondition(n == (i == 2 ? 4 : 3))
        }
        let names = try await store.list()
        precondition(names.count >= 2)
        var versions = Set<String>()
        for name in names {
            let out = try await store.restore(name,to:root){ _ in }
            let relocated = try RekordboxParser().parse(xmlURL:out.appendingPathComponent("Relocated.xml"))
            let content = try String(contentsOf:URL(string:relocated[0].location)!,encoding:.utf8)
            versions.insert(content)
            let original = try Data(contentsOf:zip)
            let restored = try Data(contentsOf:out.appendingPathComponent("Rekordbox6-Backup.zip"))
            precondition(original == restored)
        }
        precondition(versions == ["ONE","TWO"])
        for group in ["Objects","Snapshots"] {
            let path = disk.appendingPathComponent("RB6 Backup/"+group)
            for url in try fm.contentsOfDirectory(at:path,includingPropertiesForKeys:nil) where !url.lastPathComponent.hasPrefix(".") {
                FixtureProtocol.files["disk:/Test/RB6 Backup/"+group+"/"+url.lastPathComponent] = try Data(contentsOf:url)
            }
        }
        let remote = try SixStore(token:"mock",folder:"Test",disk:nil)
        let cloudNames = try await remote.list()
        precondition(cloudNames == names)
        let remoteOut = try await remote.restore(cloudNames[0],to:disk){ _ in }
        let localZIP = try Data(contentsOf:zip)
        let received = try Data(contentsOf:remoteOut.appendingPathComponent("Rekordbox6-Backup.zip"))
        precondition(localZIP == received)
        print("PASS RB6 simulated cloud snapshot + restore")
        let writer = try SixStore(token:"mock",folder:"SixTest",disk:nil)
        _ = try await writer.backup(zip:zip,xml:xml){ _ in }
        precondition(FixtureProtocol.uploads == 4)
        _ = try await writer.backup(zip:zip,xml:xml){ _ in }
        precondition(FixtureProtocol.uploads <= 5)
        let published = try await writer.list()
        _ = try await writer.audit(published[0]){ _ in }
        print("PASS simulated cloud integrity audit")
        let cloudOutput = try await writer.restore(published[0],to:root){ _ in }
        let restoredTracks = try RekordboxParser().parse(xmlURL:cloudOutput.appendingPathComponent("Relocated.xml"))
        let data = try Data(contentsOf:URL(string:restoredTracks[0].location)!)
        precondition(data == Data("TWO".utf8))
        print("PASS simulated cloud PUT + repeat + restore")
        print("PASS RB6 local round trip, deduplication, revised tracks, native ZIP, linked XML")
        try Data(text.replacingOccurrences(of:element,with:element+element).utf8).write(to:xml)
        do {
            _ = try await store.backup(zip:zip,xml:xml){ _ in }
            fatalError("accepted wrong count")
        } catch let error as CloudFailure { print("PASS mismatch",error.message) }
        let after = try await store.list()
        precondition(after == names)
        let first = try fm.contentsOfDirectory(atPath:objects.path).first { $0 == sha(Data("ONE".utf8)) }!
        try Data("BAD".utf8).write(to:objects.appendingPathComponent(first))
        for name in names {
            let manifest = try JSONDecoder().decode(SixSnapshot.self,from:Data(contentsOf:disk.appendingPathComponent("RB6 Backup/Snapshots/"+name)))
            if manifest.tracks[0].sha == first {
                do {
                    _ = try await store.audit(name) { _ in }
                    fatalError("audit missed corruption")
                } catch is CloudFailure { print("PASS integrity audit detects same-size corruption") }
                do {
                    _ = try await store.restore(name,to:root){ _ in }
                    fatalError("corruption accepted")
                } catch let error as CloudFailure {print("PASS corrupted local track",error.message)}
            }
        }
        if let file = ProcessInfo.processInfo.environment["RB6_TEST_ZIP"] {
            let actual = try SixStore.inspect(URL(fileURLWithPath:file))
            print("PASS ZIP inspection", actual)
        }
    }
}
