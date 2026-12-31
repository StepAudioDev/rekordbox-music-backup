import SwiftUI
import AppKit

struct RestoreSheet: View {
    let token: String
    let folder: String
    @Environment(\.dismiss) private var dismiss
    @State private var index: RestoreIndex?
    @State private var catalog = ""
    @State private var snapshot = ""
    @State private var xml = ""
    @State private var plan: RestorePlan?
    @State private var job: Task<Void, Never>?
    @State private var status = ""
    @State private var failure = ""
    @State private var fraction = 0.0
    @State private var result: URL?

    private func choices(_ title: String, _ items: [String: CloudResource], _ value: Binding<String>, optional: Bool = false) -> some View {
        Picker(title, selection: value) {
            if optional { Text("Без XML").tag("") }
            ForEach(RestoreIndex.sorted(items), id: \.self) { name in
                Text("\(items[name]?.modified ?? "Без даты")  ·  \(name.hasSuffix(".zip") ? name : String(name.suffix(22)))").tag(name)
            }
        }
        .help(value.wrappedValue)
        .onChange(of: value.wrappedValue) { _ in plan = nil; failure = ""; status = "" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("Восстановление из Яндекс.Диска", systemImage: "icloud.and.arrow.down")
                .font(.title2.bold())
            Text(folder).foregroundColor(.secondary)
            if let result {
                Label("Копия проверена и сохранена", systemImage: "checkmark.circle.fill").foregroundColor(.green)
                if plan?.archive != nil { Text("ZIP базы сохранён без распаковки. SHA-256 совпал. Полнота музыкального каталога относительно этой базы не подтверждена.") }
                Text(result.path).textSelection(.enabled)
                Text("Рабочая база не заменена. В базе и исходном XML остались прежние пути. Если все треки удалось сопоставить, рядом сохранён Relocated.xml с новыми путями. При переносе музыки может понадобиться поиск пропавших файлов в Rekordbox. Подробнее в Readme.txt.")
            } else {
                Text("Выберите версии по датам. В U7 база, накопительный каталог и XML сохранялись отдельно. Совпадение версий автоматически не проверяется.")
                if let index {
                    VStack(alignment: .leading) {
                        choices("База", index.snapshots, $snapshot)
                        choices("Музыка", index.catalogs, $catalog)
                        choices("Экспорт", index.exports, $xml, optional: true)
                    }.disabled(job != nil)
                }
                if let plan {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 6) {
                            if plan.archive != nil {
                                Text("Треков — \(plan.music.count). База будет сохранена как ZIP с проверкой SHA-256 без распаковки.").foregroundColor(.orange)
                            } else {
                            Text("Треков с версиями — \(plan.music.count)   •   Файлов базы — \(plan.files.count)")
                            Text("Анализ — \(plan.files.filter { $0.relativePath.hasPrefix("share/") }.count)   •   Частей базы — \(plan.parts.count)")
                            }
                            Text("Нужно примерно \(ByteCountFormatter.string(fromByteCount: plan.required, countStyle: .file)) с учётом временных файлов")
                            if plan.music.isEmpty { Text("Каталог пуст. Музыка не будет восстановлена.").foregroundColor(.orange) }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                }
                Text("Будет создана новая папка. Выберите локальный диск вне синхронизации, рабочей базы и коллекции. Программа не заменяет файлы и не меняет облачную копию.")
                    .foregroundColor(.secondary)
                if job != nil {
                    if plan == nil { ProgressView().controlSize(.small) }
                    else { ProgressView(value: fraction) }
                }
                if !status.isEmpty { Text(status).lineLimit(2).truncationMode(.middle) }
                if !failure.isEmpty { Text(failure).foregroundColor(.red).textSelection(.enabled) }
            }
            Divider()
            HStack {
                if let job { Button("Остановить") { job.cancel() } }
                else {
                    Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if let result {
                        Button("Показать в Finder") { NSWorkspace.shared.open(result) }
                    } else {
                        Button("Обновить список") { load() }
                        if let plan {
                            Button("Восстановить в новую папку…") { start(plan) }.buttonStyle(.borderedProminent)
                        } else if let index {
                            Button("Проверить состав") {
                                run("Проверка каталога, базы и файлов…") { client in
                                    plan = try await client.prepareRestore(index, catalog: catalog, snapshot: snapshot, xml: xml)
                                }
                            }.buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
        }
        .padding(24).frame(width: 620).fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(job != nil)
        .onAppear { load() }
        .onDisappear { job?.cancel() }
    }

    private func run(_ message: String, _ action: @escaping @MainActor (YandexBackup) async throws -> Void) {
        guard job == nil else { return }
        status = message
        failure = ""
        fraction = 0
        job = Task { @MainActor in
            defer { job = nil; status = "" }
            do { try await action(YandexBackup(token: token)) }
            catch { failure = Task.isCancelled ? "Операция остановлена." : error.localizedDescription }
        }
    }

    private func load() {
        plan = nil
        index = nil
        run("Чтение списка копий…") { client in
            let data = try await client.restoreIndex(folder: folder)
            snapshot = RestoreIndex.sorted(data.snapshots).first ?? ""
            catalog = RestoreIndex.sorted(data.catalogs).first ?? ""
            xml = RestoreIndex.sorted(data.exports).first ?? ""
            index = data
        }
    }

    private func start(_ plan: RestorePlan) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Начать восстановление"
        panel.message = "Выберите папку на локальном диске вне Яндекс.Диска и Rekordbox"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run("Подготовка…") { client in
            result = try await client.restore(plan, into: url) { done, name in
                await MainActor.run {
                    fraction = Double(done) / Double(plan.count)
                    status = "\(done + 1) из \(plan.count)  ·  \(name)"
                }
            }
        }
    }
}
