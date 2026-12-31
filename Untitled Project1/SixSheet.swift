import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SixSheet: View {
    let token: String
    let folder: String
    let cloud: Bool
    @State var xml: URL?
    @State var disk: URL?
    @State private var archive: URL?
    @State private var reading = false
    @State private var names: [String] = []
    @State private var selected = ""
    @State private var boundDisk: DiskSafety?
    @State private var sample: WriteSample?
    @State private var interrupted = false
    @State private var jobID = UUID()
    @State private var job: Task<Void,Never>?
    @State private var status = ""
    @State private var problem = ""
    @State private var result: URL?
    @Environment(\.dismiss) private var dismiss

    private func pick(_ kind: UTType? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = kind == nil
        panel.canChooseFiles = kind != nil
        panel.canCreateDirectories = kind == nil
        if let kind { panel.allowedContentTypes = [kind] }
        return panel.runModal() == .OK ? panel.url : nil
    }
    private func run(_ action: @escaping @MainActor (SixStore) async throws -> Void) {
        guard job == nil else { return }
        result = nil; problem = ""; status = "Подготовка…"
        sample = nil
        jobID = UUID()
        job = Task {
            defer { job = nil }
            do {
                guard cloud || disk != nil else { throw CloudFailure(message:"Выберите папку на диске.") }
                let store = try SixStore(token:token,folder:folder,disk:cloud ? nil : disk)
                if let drive = store.drive {
                    if let boundDisk, !boundDisk.sameVolume(drive) {
                        throw CloudFailure(message:"Подключён другой диск. Для новой копии выберите папку заново.")
                    }
                    boundDisk = drive
                }
                try await action(store)
                interrupted = false
            } catch {
                status = ""
                if !cloud && !reading { interrupted = true }
                if !cloud, let boundDisk, !boundDisk.connected() { problem = DriveLost().localizedDescription; return }
                problem = Task.isCancelled ? "Остановлено. Завершённые снимки сохранены." : error.localizedDescription
            }
        }
    }
    private func reset() { sample = nil; interrupted = false; names = []; selected = ""; status = ""; problem = ""; result = nil }
    private func label(_ name:String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT:0)
        f.dateFormat = "yyyyMMddHHmmss"
        guard let date = f.date(from:String(name.prefix(14))) else { return name }
        return date.formatted(date:.long,time:.complete) + " • " + name.dropFirst(15).prefix(6)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Label("Перенос библиотеки Rekordbox 6",systemImage:"externaldrive.badge.checkmark").font(.title2.bold())
            VStack(alignment:.leading,spacing:12) {
                Picker("Режим",selection:$reading) {
                    Text("Сохранить комплект").tag(false)
                    Text("Проверить / восстановить").tag(true)
                }.pickerStyle(.segmented).labelsHidden().onChange(of:reading) { _ in reset() }
                if cloud {
                    Text("Яндекс.Диск / \(folder) / RB6 Backup").textSelection(.enabled)
                } else {
                    Button("Папка на диске…") { if let url = pick() { disk = url; boundDisk = try? DiskSafety(url); reset() } }
                    Text(disk?.path ?? "Выберите папку, в которой будет находиться RB6 Backup.").lineLimit(2)
                }
                    if !cloud, boundDisk?.isFAT == true {
                        Label(DiskSafety.warning,systemImage:"exclamationmark.triangle").foregroundColor(.orange)
                    }
                Divider()
                if reading {
                    Text("Выберите ту же папку, что и при сохранении. Здесь показаны только комплекты «Перенос RB6». Старые облачные копии доступны через «Восстановить» в основном окне.")
                    Button("Найти снимки") {
                        reset()
                        run { store in
                            names = try await store.list()
                            selected = names.first ?? ""
                            status = names.isEmpty ? "Снимки не найдены." : "Найдено снимков — \(names.count)"
                        }
                    }
                    if !names.isEmpty {
                        Picker("Дата копии",selection:$selected) {
                            ForEach(names,id:\.self) { name in Text(label(name)).tag(name) }
                        }
                    }
                    if cloud && !names.isEmpty {
                        Text("Проверка скачает весь комплект по одному файлу без восстановления. Учитывайте трафик.").foregroundColor(.orange)
                    }
                    Text("Результат появится в новой папке. Открывайте ZIP через Restore Library только после сохранения действующей базы. Для музыки с другими путями потребуется Auto Relocate.")
                } else {
                    Text("На старом Mac в Rekordbox 6 экспортируйте всю коллекцию в XML и сделайте File → Library → Backup Library без музыки. До завершения копирования не меняйте коллекцию.")
                    Button("Выбрать ZIP из Rekordbox 6…") { if let url = pick(.zip) { archive = url; reset() } }
                    Text(archive?.lastPathComponent ?? "Штатный архив библиотеки").foregroundColor(.secondary)
                    Button("Выбрать полный XML…") { if let url = pick(.xml) { xml = url; reset() } }
                    Text(xml?.lastPathComponent ?? "Экспорт всей коллекции").foregroundColor(.secondary)
                    Text("Каждый запуск проверяет файлы и добавляет только отсутствующие версии. Для сохранения новых меток и лупов каждый раз выбирайте свежие ZIP и XML.")
                    if cloud { Text("В облако попадут музыка, исходные пути и весь ZIP, включая настройки Rekordbox. Используйте личную папку без общего доступа.").foregroundColor(.orange) }
                }
            }.disabled(job != nil)
            if let sample {
                ProgressView(value:Double(sample.written),total:Double(max(1,sample.total)))
                Text(sample.text).monospacedDigit()
            } else if job != nil { ProgressView().controlSize(.small) }
            if !status.isEmpty { Text(status).lineLimit(3).truncationMode(.middle) }
            if !problem.isEmpty { Text(problem).foregroundColor(.red).textSelection(.enabled).lineLimit(4) }
            Divider()
            HStack {
                if let job { Button("Остановить") { job.cancel() } }
                else {
                    Button("Закрыть") { dismiss() }
                    Spacer()
                    if let result { Button("Открыть в Finder") { NSWorkspace.shared.open(result) } }
                    else if reading {
                        Button("Проверить целостность") {
                            run { store in
                                status = try await store.audit(selected) { @Sendable message in await MainActor.run { status = message } }
                            }
                        }.disabled(selected.isEmpty)
                        Button("Восстановить в новую папку…") {
                            guard let url = pick() else { return }
                            run { store in
                                result = try await store.restore(selected,to:url,update: { @Sendable message in await MainActor.run { status = message } })
                                status = "Файлы проверены. Откройте Readme.txt для подключения к Rekordbox 6."
                            }
                        }.disabled(selected.isEmpty).buttonStyle(.borderedProminent)
                    } else {
                        Button(cloud ? "Сохранить на Яндекс.Диск" : (interrupted ? "Продолжить" : "Сохранить на диск")) {
                            guard let archive, let xml else { return }
                            run { store in
                                let id = jobID
                                status = try await store.backup(zip:archive,xml:xml,meter: { @Sendable value in
                                    Task { @MainActor in
                                        if jobID == id { sample = value }
                                    }
                                },update: { @Sendable message in await MainActor.run { status = message } }) }
                        }.disabled(xml == nil || archive == nil).buttonStyle(.borderedProminent)
                    }
                }
            }
        }.padding(24).frame(width:610).fixedSize(horizontal:false,vertical:true)
            .onAppear { if !cloud, let disk { boundDisk = try? DiskSafety(disk) } }
            .interactiveDismissDisabled(job != nil).onDisappear { job?.cancel() }
    }
}
