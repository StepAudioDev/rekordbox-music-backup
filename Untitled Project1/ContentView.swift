import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CryptoKit
import Security
import Foundation
import Darwin

struct ContentView: View {
    @State private var xmlURL: URL?
    @State private var localDrive: DiskSafety?
    @State private var auditNotice: String?
    @State private var destinationURL: URL?
    @State private var library: BackupEngine.LibrarySummary?
    @State private var freeBytes: Int64?
    @State private var remainingBytes: Int64?
    @State private var savedTrackCount = 0
    @State private var summary: BackupSummary?
    @State private var isProcessing = false
    @State private var operation = ""
    @State private var errorMessage: String?
    @State private var progress: BackupEngine.BackupProgress?
    @State private var backupTask: Task<BackupSummary, Error>?
    @State private var metadataTask: Task<CloudReportRetention, Error>?
    @State private var cloudBackupID: UUID?
    @State private var isStopping = false
    @State private var wasStopped = false
    @State private var cloudMode = false
    @State private var cloudToken = ""
    @State private var cloudFolder = "Rekordbox Music Backup"
    @AppStorage("RekordboxDatabaseFolderPath") private var databaseFolderPath = ""
    @State private var cloudPlan: CloudPlan?
    @State private var scanProgress: CloudScanProgress?
    @State private var scanID: UUID?
    @State private var cacheNotice: String?
    // Metadata status is independent of the verified music count.
    @State private var cloudMetadataSaved = false
    @State private var metadataNotice: String?
    @State private var metadataProgress: CloudMetadataProgress?
    @State private var metadataStarted: Date?
    @State private var metadataElapsed: TimeInterval?
    @State private var metadataCleanupWarning = false
    @State private var cloudStorageProgress: CloudStorageProgress?
    @State private var showCloudSettings = false
    @State private var showSix = false
    @State private var showRestore = false
    @State private var showAPISpeedTest = false
    @State private var tokenDraft = ""
    @State private var folderDraft = ""
    @State private var clientIDDraft = ""
    @State private var cloudClientID = ""
    @State private var didRestoreCloudConnection = false

    private let backgroundColor = Color(red: 0.017, green: 0.035, blue: 0.075)
    private let panelColor = Color(red: 0.075, green: 0.155, blue: 0.285)
    private let borderColor = Color(red: 0.25, green: 0.44, blue: 0.66)
    private let accentColor = Color(red: 0.12, green: 0.80, blue: 1.0)
    private let successColor = Color(red: 0.20, green: 0.85, blue: 0.51)
    private let mutedColor = Color(red: 0.72, green: 0.82, blue: 0.94)
    private let electricBlue = Color(red: 0.035, green: 0.36, blue: 0.95)
    private let iceBlue = Color(red: 0.48, green: 0.92, blue: 1.0)

    private var canStart: Bool {
        guard !isProcessing else { return false }
        if cloudMode {
            guard cloudPlan != nil, !cloudToken.isEmpty, !backupComplete else { return false }
            // Even when every track is already present, the same primary action
            // creates/verifies the report, XML and catalog automatically.
            if remainingBytes == 0 { return true }
            return hasEnoughSpace
        }
        return hasEnoughSpace && !isComplete && remainingBytes != 0
    }

    private var totalAvailable: Int {
        max(0, (library?.foundCount ?? 0) - (library?.duplicateCount ?? 0))
    }
    private var hasEnoughSpace: Bool {
        guard let library, let freeBytes, let remainingBytes else { return false }
        return library.foundCount > 0 && remainingBytes + 1_000_000_000 <= freeBytes
    }
    private var isComplete: Bool {
        guard let remainingBytes else { return false }
        return remainingBytes == 0 && totalAvailable > 0 && savedTrackCount >= totalAvailable
    }
    private var displayedCount: Int {
        min(totalAvailable, max(savedTrackCount, progress?.copiedCount ?? 0))
    }
    private var displayedFraction: Double {
        guard totalAvailable > 0 else { return 0 }
        return min(1.0, Double(displayedCount) / Double(totalAvailable))
    }
    // isComplete means music only. Cloud backup is complete only after metadata
    // and local report retention have also succeeded.
    private var backupComplete: Bool {
        if !cloudMode { return isComplete }
        return cloudPlan != nil && remainingBytes == 0 && cloudMetadataSaved && !metadataCleanupWarning && !wasStopped
    }
    private var panelFraction: Double {
        if let scanProgress { return min(scanProgress.fraction, 0.999) }
        if !cloudMode { return displayedFraction }
        if backupComplete && !isProcessing { return 1 }
        if let metadataProgress { return min(0.999, 0.90 + 0.10 * metadataProgress.fraction) }
        // The first 90% represents confirmed audio; the final 10% represents
        // the metadata/archive stages (not a time or byte estimate).
        return 0.90 * displayedFraction
    }
    private var panelComplete: Bool { scanProgress == nil && backupComplete && !isProcessing }
    private var panelCount: Int { metadataProgress?.verified ?? scanProgress?.checked ?? displayedCount }
    private var panelTotal: Int { metadataProgress == nil ? (scanProgress?.total ?? totalAvailable) : 4 }
    private var panelPercentage: Double { panelFraction * 100 }
    private var mainButtonTitle: String {
        if cloudMode {
            if isProcessing { return "Резервное копирование..." }
            if backupComplete { return "Резервная копия создана" }
            if metadataProgress != nil || wasStopped { return "Продолжить резервное копирование" }
            return "Загрузить на Яндекс.Диск"
        }
        if isComplete { return "Резервная копия создана" }
        if savedTrackCount > 0 || wasStopped { return "Продолжить копирование" }
        return "Начать резервное копирование"
    }
    private var statusText: String {
        if isStopping { return "Остановка копирования..." }
        if isProcessing { return operation }
        if metadataProgress != nil {
            if backupComplete { return (library?.missingCount ?? 0) > 0 ? "Доступная музыка и метаданные сохранены; есть отсутствующие треки" : "Резервное копирование завершено" }
            return cloudMetadataSaved ? "База и каталог сохранены; есть оставшиеся отчёты" : "Сохранение метаданных или базы не завершено"
        }
        if isComplete {
            return cloudMode ? "Музыка проверена. Запустите резервное копирование" : "Копирование завершено"
        }
        if (summary?.failedCount ?? 0) > 0 { return "Есть ошибка. Откройте отчёт" }
        if wasStopped || savedTrackCount > 0 { return "Копирование приостановлено" }
        if errorMessage != nil { return "Ошибка" }
        if hasEnoughSpace { return "Готово к копированию" }
        if library != nil && remainingBytes != nil { return "Недостаточно места или файлов" }
        if cloudMode && cloudToken.isEmpty { return "Подключите Яндекс.Диск" }
        return "Ожидание выбора файлов"
    }
    private var statusColor: Color {
        if isProcessing { return accentColor }
        if metadataProgress != nil { return backupComplete ? successColor : .orange }
        if isComplete { return cloudMode ? accentColor : successColor }
        if (summary?.failedCount ?? 0) > 0 { return .orange }
        if wasStopped || savedTrackCount > 0 { return .orange }
        if hasEnoughSpace { return successColor }
        if library != nil && remainingBytes != nil { return .orange }
        return mutedColor
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 6) {
                    HStack(alignment: .top, spacing: 10) {
                        libraryPicker.frame(maxWidth: .infinity)
                        diskPicker.frame(maxWidth: .infinity)
                    }
                    HStack(alignment: .top, spacing: 10) {
                        libraryPanel.frame(maxWidth: .infinity)
                        diskPanel.frame(maxWidth: .infinity)
                    }
                    progressPanel
                    resultsPanel
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .frame(maxWidth: 1200)
                .frame(maxWidth: .infinity)
            }
            actionBar
            footer
        }
        .background(AuroraBackdrop())
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        .frame(minWidth: 800, minHeight: 480)
        .background(WindowSetupView())
        .onChange(of: cloudMode) { _ in resetDestinationMode() }
        .onAppear { restoreCloudConnection() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            guard !cloudMode, !isProcessing, let url = destinationURL, let localDrive,
                  let mounted = try? DiskSafety(url), localDrive.sameVolume(mounted) else { return }
            self.localDrive = mounted
            checkDisk(url)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            if !cloudMode, let localDrive, !localDrive.connected() {
                remainingBytes = nil
                freeBytes = nil
                wasStopped = true
                auditNotice = nil
            }
        }
        .sheet(isPresented: $showCloudSettings) { cloudSettingsSheet }
        .sheet(isPresented: $showSix) { SixSheet(token: cloudToken, folder: cloudFolder, cloud: cloudMode, xml: xmlURL, disk: destinationURL) }
        .sheet(isPresented: $showRestore) { RestoreSheet(token: cloudToken, folder: cloudFolder) }
        .sheet(isPresented: $showAPISpeedTest) { APISpeedTestSheet(token: cloudToken) }
        .alert("Ошибка", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image("BackupLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 46, height: 46)
                .accessibilityLabel("Логотип Rekordbox Music Backup")
            Rectangle().fill(borderColor).frame(width: 1, height: 38)
            VStack(alignment: .leading, spacing: 5) {
                Text("REKORDBOX MUSIC BACKUP").font(.system(size: 21, weight: .bold))
                Text("Резервное копирование музыкальной коллекции")
                    .font(.system(size: 12)).foregroundColor(mutedColor)
            }
            Spacer()
            Button("Перенос RB6") { showSix = true }
                .disabled(isProcessing).help("Полная копия Rekordbox 6 на диске или в облаке")
            Picker("Место копии", selection: $cloudMode) {
                Text("Локально").tag(false)
                Text("Яндекс.Диск").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 220)
            .disabled(isProcessing)
            Text("VERSION 13.6 U8.3")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(accentColor)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Capsule().fill(electricBlue.opacity(0.18)))
                .overlay(Capsule().strokeBorder(accentColor.opacity(0.50), lineWidth: 0.8))
        }
        .padding(.horizontal, 16).padding(.vertical, 5)
        .background {
            ZStack {
                LinearGradient(colors: [panelColor.opacity(0.75), backgroundColor.opacity(0.30)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                AuroraRibbon()
                    .fill(LinearGradient(colors: [.clear, electricBlue.opacity(0.30), accentColor.opacity(0.28)],
                                         startPoint: .bottomLeading, endPoint: .topTrailing))
                AuroraEdge()
                    .stroke(LinearGradient(colors: [.clear, accentColor.opacity(0.80), .clear],
                                           startPoint: .leading, endPoint: .trailing), lineWidth: 1.4)
                    .shadow(color: accentColor.opacity(0.8), radius: 5)
            }.clipped().allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(LinearGradient(colors: [borderColor.opacity(0.35), accentColor.opacity(0.75), borderColor.opacity(0.3)], startPoint: .leading, endPoint: .trailing)).frame(height: 1)
        }
    }

    private var libraryPicker: some View {
        panel {
            sectionTitle("МУЗЫКАЛЬНАЯ БИБЛИОТЕКА", icon: "music.note.list")
            fileSelector(title: xmlURL?.lastPathComponent ?? "Выбрать XML-файл",
                         path: xmlURL?.path ?? "Файл Rekordbox XML", icon: "doc.text", action: chooseFile)
        }
    }

    private var diskPicker: some View {
        panel {
            sectionTitle(cloudMode ? "ЯНДЕКС.ДИСК" : "НАКОПИТЕЛЬ", icon: cloudMode ? "icloud" : "externaldrive")
            if cloudMode {
                fileSelector(title: cloudToken.isEmpty ? "Подключить Яндекс.Диск" : cloudFolder,
                             path: cloudToken.isEmpty ? "Авторизация OAuth" : "Облачная папка • изменить / проверить", icon: "icloud", action: openCloudSettings)
            } else {
                fileSelector(title: destinationURL?.lastPathComponent ?? "Выбрать папку",
                             path: destinationURL?.path ?? "Папка резервной копии", icon: "folder.fill", action: chooseFolder)
            }
        }
    }

    private var libraryPanel: some View {
        panel(height: 182) {
            sectionTitle("СТАТИСТИКА БИБЛИОТЕКИ", icon: "music.note.list")
            line
            dataRow("Всего треков", value: library.map { String($0.totalCount) } ?? "—")
            dataRow("Найдено", value: library.map { String($0.foundCount) } ?? "—", color: successColor)
            dataRow("Не найдено", value: library.map { String($0.missingCount) } ?? "—",
                    color: (library?.missingCount ?? 0) > 0 ? .orange : mutedColor)
            dataRow("Повторные источники", value: library.map { String($0.duplicateCount) } ?? "—")
            line
            dataRow("Объём музыки", value: library.map { gb($0.requiredBytes) } ?? "—", color: accentColor)
        }
    }

    private var displayedFreeBytes: Int64? {
        guard cloudMode, freeBytes != nil else { return freeBytes }
        return cloudStorageProgress?.estimatedFreeBytes ?? freeBytes
    }

    private var displayedRemainingBytes: Int64? {
        guard cloudMode, let library, remainingBytes != nil,
              let snapshot = cloudStorageProgress else { return remainingBytes }
        return max(0, library.requiredBytes - snapshot.confirmedBytes)
    }

    private var diskPanel: some View {
        panel(height: 182) {
            sectionTitle(cloudMode ? "СТАТИСТИКА ОБЛАКА" : "СТАТИСТИКА ДИСКА", icon: cloudMode ? "icloud" : "externaldrive")
            line
            dataRow(cloudMode ? "Свободно в облаке" : "Свободно на диске",
                    value: displayedFreeBytes.map { (cloudMode && cloudStorageProgress != nil ? "≈ " : "") + gb($0) } ?? "—")
            dataRow("Уже сохранено", value: savedVolumeText, color: successColor)
            dataRow("Осталось скопировать", value: displayedRemainingBytes.map { gb($0) } ?? "—", color: accentColor)
            dataRow("Необходимое место", value: displayedRemainingBytes.map { gb($0 + 1_000_000_000) } ?? "—")
            dataRow("Резерв свободного места", value: "1 ГБ", color: mutedColor)
            line
            if let freeBytes = displayedFreeBytes, let remainingBytes = displayedRemainingBytes {
                if isComplete {
                    diskStatus("Вся доступная музыка сохранена", icon: "checkmark.circle.fill", color: successColor)
                } else if totalAvailable == 0 {
                    diskStatus("Нет доступных треков", icon: "exclamationmark.triangle.fill", color: .orange)
                } else if (library?.foundCount ?? 0) > 0 && remainingBytes + 1_000_000_000 <= freeBytes {
                    diskStatus("Места достаточно", icon: "checkmark.circle.fill", color: successColor)
                    dataRow(cloudMode ? "Останется в облаке" : "Останется на диске", value: gb(freeBytes - remainingBytes))
                } else {
                    diskStatus("Недостаточно места", icon: "exclamationmark.triangle.fill", color: .red)
                    dataRow("Не хватает", value: gb(max(0, remainingBytes + 1_000_000_000 - freeBytes)), color: .red)
                }
            } else {
                diskStatus("Ожидание анализа", icon: "info.circle", color: mutedColor)
            }
        }
    }

    private var savedVolumeText: String {
        guard let library, let remainingBytes else { return "—" }
        let saved = max(0, library.requiredBytes - remainingBytes)
        if cloudMode { return gb(min(library.requiredBytes, cloudStorageProgress?.confirmedBytes ?? saved)) }
        let current = progress?.copiedBytes ?? 0
        return gb(min(library.requiredBytes, saved + current))
    }

    private var progressPanel: some View {
        panel {
            HStack {
                sectionTitle(scanProgress != nil ? "ПРОГРЕСС ПРОВЕРКИ" : (cloudMode ? "ПРОГРЕСС РЕЗЕРВНОГО КОПИРОВАНИЯ" : "ПРОГРЕСС КОПИРОВАНИЯ"), icon: "waveform.path")
                Spacer()
                if !cloudMode, localDrive?.isFAT == true {
                    Text(DiskSafety.warning).font(.caption).foregroundColor(.orange)
                }
                if cloudMode && xmlURL != nil && !cloudToken.isEmpty && !isProcessing {
                    Button { analyzeCloud(full: true) } label: {
                        Label("Полная проверка", systemImage: "checkmark.shield")
                            .font(.system(size: 12, weight: .semibold)).foregroundColor(accentColor)
                    }.buttonStyle(.plain)
                    .help("Пересчитать контрольные суммы всех файлов, не загружая музыку")
                }
                if panelComplete {
                    Label("ЗАВЕРШЕНО", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .bold)).foregroundColor(successColor)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%.1f%%", panelPercentage))
                    .font(.system(size: 34, weight: .bold, design: .default))
                    .foregroundColor(panelComplete ? successColor : iceBlue)
                    .shadow(color: (panelComplete ? successColor : accentColor).opacity(0.55), radius: 7)
                Text(panelComplete ? statusText : (metadataProgress?.stage ?? statusText))
                    .font(.system(size: 11))
                    .foregroundColor(statusColor)
                    .lineLimit(2)
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                    Text("\(panelCount) / \(panelTotal)")
                        .font(.system(size: 21, weight: .semibold)).monospacedDigit()
                    Text(metadataProgress != nil ? "Подтверждено файлов" : (scanProgress == nil ? "Сохранено треков" : "Проверено записей")).font(.system(size: 12)).foregroundColor(mutedColor)
                }
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(LinearGradient(colors: [backgroundColor, panelColor.opacity(0.95)], startPoint: .top, endPoint: .bottom))
                        .overlay(Capsule().strokeBorder(borderColor.opacity(0.85), lineWidth: 1))
                    if panelFraction > 0 {
                        Capsule()
                            .fill(LinearGradient(colors: panelComplete
                                ? [successColor.opacity(0.75), successColor]
                                : [electricBlue, accentColor, iceBlue],
                                startPoint: .leading, endPoint: .trailing))
                            .overlay(alignment: .top) {
                                Capsule().fill(Color.white.opacity(0.38)).frame(height: 3).padding(.horizontal, 4).padding(.top, 1)
                            }
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.8))
                            .frame(width: max(0, geometry.size.width * panelFraction))
                            .shadow(color: (panelComplete ? successColor : accentColor).opacity(0.85), radius: 6)
                    }
                }
            }.frame(height: 13)
            HStack(spacing: 12) {
                if let transfer = metadataProgress?.transfer {
                    metric(title: "База: отправлено / всего", value: String(format: "%.0f / %.0f", Double(transfer.sent) / 1_000_000, Double(transfer.total) / 1_000_000), unit: "МБ", icon: "arrow.up.circle")
                    metric(title: "Скорость базы", value: String(format: "%.2f", transfer.speed / 1_000_000), unit: "МБ/с", icon: "speedometer")
                    metric(title: "Осталось времени (≈)", value: transfer.eta, unit: "", icon: "clock")
                } else if let metadata = metadataProgress {
                    metric(title: "Этап", value: metadata.verified >= 3 ? (metadata.verified == 4 ? "База / отчёты" : "База Rekordbox") : "CSV, XML, каталог", unit: "", icon: "list.bullet")
                    if let started = metadataStarted {
                        TimelineView(.periodic(from: started, by: 1)) { context in
                            let seconds = Int(max(0, metadataElapsed ?? context.date.timeIntervalSince(started)))
                            metric(title: "Время выполнения", value: String(format: "%02d:%02d", seconds / 60, seconds % 60), unit: "", icon: "clock")
                        }
                    }
                    metric(title: "Осталось файлов", value: String(max(0, 4 - metadata.verified)), unit: "", icon: "doc.on.doc")
                } else if let scan = scanProgress {
                    metric(title: "Из кэша", value: String(scan.cached), unit: "", icon: "bolt.fill")
                    metric(title: "Осталось времени (≈)", value: scan.timeText, unit: "", icon: "clock")
                    metric(title: "Пересчитано", value: String(scan.hashed), unit: "", icon: "checkmark.shield")
                } else {
                    metric(title: "Скорость", value: progress.map { String(format: "%.1f", $0.speedMB) } ?? "0",
                           unit: "МБ/с", icon: "speedometer")
                    metric(title: "Оставшееся время", value: timeText, unit: "", icon: "clock")
                    metric(title: "Осталось треков", value: String(max(0, totalAvailable - displayedCount)), unit: "", icon: "music.note")
                }
            }
        }
    }

    // Fixed controls: remain visible even if the screen is too small for all statistics.
    private var actionBar: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            Button { startBackup() } label: {
                HStack(spacing: 9) {
                    Image(systemName: backupComplete ? "checkmark.circle.fill" : "play.fill")
                    Text(mainButtonTitle).fontWeight(.semibold)
                }
                .font(.system(size: 14))
                .frame(maxWidth: 400).frame(height: 36)
                .foregroundColor(canStart || backupComplete ? .white : mutedColor)
                .background {
                    Capsule().fill(LinearGradient(colors: backupComplete
                        ? [successColor.opacity(0.30), backgroundColor]
                        : canStart
                            ? [iceBlue, accentColor, electricBlue, Color(red: 0.025, green: 0.13, blue: 0.42)]
                            : [panelColor, backgroundColor],
                        startPoint: .top, endPoint: .bottom))
                }
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [canStart ? iceBlue : borderColor, canStart ? accentColor : borderColor.opacity(0.5)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: canStart ? accentColor.opacity(0.65) : .clear, radius: 8)
                .shadow(color: .black.opacity(0.40), radius: 4, x: 0, y: 3)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain).disabled(!canStart)
            if (backupTask != nil || metadataTask != nil) && isProcessing {
                Button {
                    isStopping = true
                    backupTask?.cancel()
                    metadataTask?.cancel()
                } label: {
                    Label(isStopping ? "Остановка..." : "Остановить", systemImage: "pause.fill")
                        .font(.system(size: 13, weight: .semibold)).foregroundColor(.white)
                        .padding(.horizontal, 14).frame(height: 37)
                        .background(Capsule().fill(LinearGradient(colors: [panelColor, backgroundColor], startPoint: .top, endPoint: .bottom)))
                        .overlay(Capsule().strokeBorder(borderColor, lineWidth: 1))
                }.buttonStyle(.plain).disabled(isStopping)
            } else {
                openTracksButton
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(backgroundColor.opacity(0.75))
        .overlay(alignment: .top) { Rectangle().fill(borderColor.opacity(0.45)).frame(height: 1) }
    }

    private var timeText: String {
        if isComplete { return "00:00" }
        guard let progress, progress.copiedBytes > 0, progress.remainingTime.isFinite else { return "—" }
        let seconds = Int(min(max(0, progress.remainingTime), 31_536_000))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private var canOpenTracks: Bool {
        (cloudMode ? !cloudToken.isEmpty : destinationURL != nil) && savedTrackCount > 0 && !isProcessing
    }

    private var openTracksButton: some View {
        Button {
            if cloudMode {
                var components = URLComponents()
                components.scheme = "https"
                components.host = "disk.yandex.ru"
                components.path = "/client/disk/" + cloudFolder
                if let url = components.url { NSWorkspace.shared.open(url) }
            } else if let destinationURL {
                NSWorkspace.shared.open(destinationURL)
            }
        } label: {
            Label(cloudMode ? "Открыть треки в облаке" : "Открыть папку с треками", systemImage: cloudMode ? "icloud" : "folder.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(canOpenTracks ? .white : mutedColor)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(minWidth: 245, maxWidth: 340)
                .frame(height: 36)
                .background {
                    Capsule().fill(LinearGradient(
                        colors: canOpenTracks
                            ? [iceBlue, accentColor, electricBlue, backgroundColor]
                            : [panelColor, backgroundColor],
                        startPoint: .top, endPoint: .bottom))
                }
                .overlay(Capsule().strokeBorder(canOpenTracks ? iceBlue : borderColor, lineWidth: 1))
                .shadow(color: canOpenTracks ? accentColor.opacity(0.55) : .clear, radius: 7)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!canOpenTracks)
    }

    private var resultsPanel: some View {
        panel {
            HStack {
                Label(wasStopped ? "Копирование остановлено" : "Результаты копирования",
                      systemImage: wasStopped ? "pause.circle.fill" : (isComplete ? "checkmark.circle.fill" : "list.bullet.rectangle"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(wasStopped ? .orange : (isComplete ? successColor : mutedColor))
                Spacer()
                if !cloudMode, let xmlURL, let destinationURL {
                    Button("Проверить целостность") {
                        isProcessing = true
                        operation = "Проверка SHA-256…"
                        auditNotice = nil
                        Task {
                            defer { isProcessing = false }
                            do {
                                try localDrive?.check()
                                let count = try await Task.detached {
                                    try BackupEngine.audit(xmlURL:xmlURL,destinationURL:destinationURL)
                                }.value
                                auditNotice = "SHA-256 совпадает у сохранённых файлов — \(count)."
                            } catch { errorMessage = error.localizedDescription }
                        }
                    }.disabled(isProcessing)
                }
                if cloudMode && !cloudToken.isEmpty {
                    Button { showRestore = true } label: {
                        Label("Восстановить", systemImage: "arrow.down.circle")
                            .font(.system(size: 12, weight: .semibold)).foregroundColor(accentColor)
                    }.buttonStyle(.plain).disabled(isProcessing)
                    Button { showAPISpeedTest = true } label: {
                        Label("Тест скорости API", systemImage: "speedometer")
                            .font(.system(size: 12, weight: .semibold)).foregroundColor(accentColor)
                    }.buttonStyle(.plain).disabled(isProcessing)
                }
                if cloudMode, let summary {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([summary.reportURL]) } label: {
                        Label("Открыть отчёт CSV", systemImage: "doc.text")
                            .font(.system(size: 12, weight: .semibold)).foregroundColor(accentColor)
                    }.buttonStyle(.plain).disabled(isProcessing)
                }
            }
            HStack(spacing: 8) {
                metric(title: "Скопировано", value: String(cloudMode ? displayedCount : (summary?.copiedCount ?? displayedCount)), unit: "", icon: "checkmark")
                metric(title: "Не найдено", value: String(summary?.missingCount ?? library?.missingCount ?? 0), unit: "", icon: "magnifyingglass")
                metric(title: "Ошибок", value: String(summary?.failedCount ?? 0), unit: "", icon: "exclamationmark.circle")
                metric(title: "Повторы", value: String(summary?.duplicateCount ?? library?.duplicateCount ?? 0), unit: "", icon: "doc.on.doc")
            }
            if !cloudMode, let auditNotice { Text(auditNotice).font(.caption).foregroundColor(successColor) }
            if cloudMode, let metadataNotice {
                Text(metadataNotice)
                    .font(.system(size: 11))
                    .foregroundColor(cloudMetadataSaved && !metadataCleanupWarning ? successColor : .orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 9) {
            Circle().fill(statusColor).frame(width: 8, height: 8)
            Text(statusText).font(.system(size: 12)).foregroundColor(statusColor)
            if let cacheNotice, cloudMode, !isProcessing {
                Text(cacheNotice).font(.system(size: 10)).foregroundColor(.orange).lineLimit(1)
            }
            Spacer()
            Text("MUSIC BACKUP").font(.system(size: 10, weight: .medium)).foregroundColor(mutedColor)
        }
        .padding(.horizontal, 16).padding(.vertical, 4).background(backgroundColor.opacity(0.85))
        .overlay(alignment: .top) { Rectangle().fill(borderColor).frame(height: 1) }
    }

    private func panel<Content: View>(height: CGFloat? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) { content() }
            .padding(7).frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height, alignment: .topLeading)
            .background { glassSurface(radius: 12, strength: 1) }
    }

    // Layered translucent surfaces and soft directional reflections.
    private func glassSurface(radius: CGFloat, strength: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return ZStack {
            shape.fill(LinearGradient(colors: [panelColor.opacity(0.96), backgroundColor.opacity(0.72), panelColor.opacity(0.78)], startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.fill(RadialGradient(colors: [Color(red: 0.23, green: 0.49, blue: 0.85).opacity(0.34 * strength), .clear], center: .topLeading, startRadius: 2, endRadius: 220))
            shape.fill(RadialGradient(colors: [electricBlue.opacity(0.24 * strength), .clear], center: .bottomTrailing, startRadius: 2, endRadius: 150))
            shape.fill(LinearGradient(colors: [Color.white.opacity(0.075 * strength), .clear, .clear], startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(LinearGradient(colors: [iceBlue.opacity(0.52 * strength), borderColor.opacity(0.65), electricBlue.opacity(0.70 * strength)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9)
            shape.inset(by: 1.5).strokeBorder(Color.white.opacity(0.035), lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.46), radius: 5, x: 0, y: 4)
        .shadow(color: electricBlue.opacity(0.15 * strength), radius: 9, x: 0, y: 0)
        .allowsHitTesting(false)
    }
    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 15)).foregroundColor(accentColor)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(.white)
        }
    }
    private var line: some View { Rectangle().fill(LinearGradient(colors: [borderColor.opacity(0.72), borderColor.opacity(0.18)], startPoint: .leading, endPoint: .trailing)).frame(height: 1) }
    private func dataRow(_ title: String, value: String, color: Color = .white) -> some View {
        HStack {
            Text(title).font(.system(size: 13)).foregroundColor(mutedColor).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 6)
            Text(value).font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundColor(color).lineLimit(1).fixedSize(horizontal: true, vertical: false)
        }
    }
    private func fileSelector(title: String, path: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 20)).foregroundColor(accentColor)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                    Text(path).font(.system(size: 10)).foregroundColor(mutedColor).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Image(systemName: "ellipsis").font(.system(size: 18, weight: .bold)).foregroundColor(accentColor)
            }
            .padding(7).frame(maxWidth: .infinity).frame(height: 40)
            .background { glassSurface(radius: 8, strength: 0.72) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(isProcessing).help(path)
    }
    private func diskStatus(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
            Text(text).fontWeight(.medium)
        }
        .font(.system(size: 12)).foregroundColor(color)
        .frame(maxWidth: .infinity, alignment: .leading).padding(4)
        .background(color.opacity(0.08)).cornerRadius(6)
    }
    private func metric(title: String, value: String, unit: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundColor(accentColor)
                Text(title).foregroundColor(mutedColor).lineLimit(1)
            }.font(.system(size: 11))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 19, weight: .semibold)).monospacedDigit().lineLimit(1)
                if !unit.isEmpty { Text(unit).font(.system(size: 11)).foregroundColor(mutedColor) }
            }
        }
        .padding(5).frame(maxWidth: .infinity, alignment: .leading)
        .background { glassSurface(radius: 8, strength: 0.82) }
    }
    private func gb(_ bytes: Int64) -> String {
        String(format: "%.2f ГБ", Double(bytes) / 1_000_000_000)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.xml]
        if panel.runModal() == .OK, let url = panel.url {
            clearDestinationStatus()
            auditNotice = nil
            xmlURL = url.standardizedFileURL
            library = nil
            analyzeLibrary(url.standardizedFileURL)
        }
    }
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            localDrive = try? DiskSafety(url)
            auditNotice = nil
            destinationURL = url
            freeBytes = nil
            remainingBytes = nil
            summary = nil
            progress = nil
            savedTrackCount = 0
            wasStopped = false
            checkDisk(url)
        }
    }
    private func analyzeLibrary(_ url: URL) {
        if cloudMode { analyzeCloud(); return }
        isProcessing = true
        operation = "Анализ музыкальной библиотеки..."
        errorMessage = nil
        freeBytes = nil
        remainingBytes = nil
        savedTrackCount = 0
        Task {
            defer { isProcessing = false }
            do {
                library = try await Task.detached { try BackupEngine.analyzeLibrary(xmlURL: url) }.value
                if let destinationURL {
                    freeBytes = try await Task.detached { try BackupEngine.freeBytes(at: destinationURL) }.value
                    remainingBytes = try await Task.detached {
                        try BackupEngine.remainingBytes(xmlURL: url, destinationURL: destinationURL)
                    }.value
                    savedTrackCount = try await Task.detached {
                        try BackupEngine.savedTrackCount(xmlURL: url, destinationURL: destinationURL)
                    }.value
                }
            } catch {
                remainingBytes = nil
                savedTrackCount = 0
                errorMessage = error.localizedDescription
            }
        }
    }
    private func checkDisk(_ url: URL) {
        isProcessing = true
        operation = "Проверка свободного места..."
        errorMessage = nil
        freeBytes = nil
        remainingBytes = nil
        savedTrackCount = 0
        Task {
            defer { isProcessing = false }
            do {
                freeBytes = try await Task.detached { try BackupEngine.freeBytes(at: url) }.value
                if let xmlURL {
                    remainingBytes = try await Task.detached {
                        try BackupEngine.remainingBytes(xmlURL: xmlURL, destinationURL: url)
                    }.value
                    savedTrackCount = try await Task.detached {
                        try BackupEngine.savedTrackCount(xmlURL: xmlURL, destinationURL: url)
                    }.value
                }
            } catch {
                remainingBytes = nil
                savedTrackCount = 0
                errorMessage = error.localizedDescription
            }
        }
    }
    // MARK: - Cloud connection and secure local persistence
    private func restoreCloudConnection() {
        guard !didRestoreCloudConnection else { return }
        didRestoreCloudConnection = true
        let preferences = UserDefaults.standard
        if let folder = preferences.string(forKey: CloudCredentials.folderKey),
           YandexBackup.validateFolder(folder) {
            cloudFolder = folder
        }
        cloudClientID = preferences.string(forKey: CloudCredentials.clientIDKey) ?? ""
        do {
            guard let token = try CloudCredentials.readToken() else { return }
            guard YandexBackup.validToken(token) else {
                try CloudCredentials.removeToken()
                return
            }
            cloudToken = token
            // onChange runs the quota check. Never start uploading automatically.
            if cloudMode { resetDestinationMode() } else { cloudMode = true }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func connectCloud() {
        let token = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = folderDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientID = clientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard YandexBackup.validToken(token), YandexBackup.validateFolder(folder), !isProcessing else { return }
        tokenDraft = ""
        showCloudSettings = false
        isProcessing = true
        operation = "Проверка подключения к Яндекс.Диску..."
        errorMessage = nil
        Task {
            do {
                let available = try await YandexBackup(token: token).freeBytes()
                // Persist only after the server accepts the candidate token.
                try CloudCredentials.storeToken(token)
                let preferences = UserDefaults.standard
                preferences.set(folder, forKey: CloudCredentials.folderKey)
                preferences.set(clientID, forKey: CloudCredentials.clientIDKey)
                cloudToken = token
                cloudFolder = folder
                cloudClientID = clientID
                clearDestinationStatus()
                freeBytes = available
                isProcessing = false
                if xmlURL != nil { analyzeCloud() }
            } catch {
                // Keep the preceding connection intact if a new token is invalid
                // or Keychain refuses access. Never fall back to plaintext storage.
                isProcessing = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func disconnectCloud() {
        do {
            try CloudCredentials.removeToken()
            cloudToken = ""
            tokenDraft = ""
            showCloudSettings = false
            resetDestinationMode()
        } catch {
            showCloudSettings = false
            tokenDraft = ""
            errorMessage = error.localizedDescription
        }
    }

    private func handleCloudError(_ error: Error) {
        guard let http = error as? CloudHTTPError, http.status == 401 else {
            if errorMessage == nil { errorMessage = error.localizedDescription }
            return
        }
        // A genuine 401 invalidates the remembered session; transient network
        // failures and 403 permission errors must not erase the token.
        cloudToken = ""
        cloudPlan = nil
        cloudStorageProgress = nil
        freeBytes = nil
        remainingBytes = nil
        savedTrackCount = 0
        progress = nil
        do {
            try CloudCredentials.removeToken()
            errorMessage = "Авторизация Яндекс.Диска недействительна. Нажмите «Подключить Яндекс.Диск» и получите новый OAuth-токен."
        } catch {
            errorMessage = "Авторизация Яндекс.Диска недействительна. Не удалось удалить старый токен из Связки ключей. Подключитесь заново. " + error.localizedDescription
        }
    }

    private func clearDestinationStatus() {
        cloudMetadataSaved = false; metadataNotice = nil
        metadataProgress = nil; metadataStarted = nil; metadataElapsed = nil; metadataCleanupWarning = false
        cloudBackupID = nil; scanID = nil; scanProgress = nil; cacheNotice = nil
        freeBytes = nil
        remainingBytes = nil
        savedTrackCount = 0
        summary = nil
        progress = nil
        cloudPlan = nil
        cloudStorageProgress = nil
        wasStopped = false
        errorMessage = nil
    }

    private func resetDestinationMode() {
        clearDestinationStatus()
        if cloudMode {
            if xmlURL != nil || !cloudToken.isEmpty { analyzeCloud() }
        } else if let destinationURL {
            if let xmlURL { analyzeLibrary(xmlURL) } else { checkDisk(destinationURL) }
        } else if let xmlURL { analyzeLibrary(xmlURL) }
    }

    private func openCloudSettings() {
        tokenDraft = cloudToken
        folderDraft = cloudFolder
        clientIDDraft = cloudClientID
        showCloudSettings = true
    }

    private var cloudSettingsSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Подключение Яндекс.Диска").font(.title2.bold())
            Text("Войдите на сайте Яндекса и получите OAuth-токен зарегистрированного приложения. После проверки токен сохранится в Связке ключей macOS. Пароль от Яндекса вводить здесь не нужно.")
                .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Link("Регистрация OAuth-приложения", destination: URL(string: "https://oauth.yandex.ru/")!)
                Spacer()
                Link("Как получить токен", destination: URL(string: "https://yandex.ru/dev/id/doc/ru/tokens/debug-token")!)
            }
            TextField("Client ID приложения (необязательно)", text: $clientIDDraft)
                .textFieldStyle(.roundedBorder)
            Button("Получить токен в браузере") {
                var url = URLComponents()
                url.scheme = "https"; url.host = "oauth.yandex.ru"; url.path = "/authorize"
                url.queryItems = [.init(name: "response_type", value: "token"), .init(name: "client_id", value: clientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines))]
                if let address = url.url { NSWorkspace.shared.open(address) }
            }.disabled(clientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            SecureField("OAuth-токен", text: $tokenDraft).textFieldStyle(.roundedBorder)
            TextField("Имя папки в корне Диска", text: $folderDraft).textFieldStyle(.roundedBorder)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Папка базы Rekordbox")
                    Text(databaseFolderPath.isEmpty ? "Выбирается при первом резервном копировании" : databaseFolderPath)
                        .font(.caption).foregroundColor(.secondary).lineLimit(2)
                }
                Spacer()
                Button("Выбрать…") { _ = chooseDatabaseFolder() }
            }
            Text("Для снимка базы закройте оригинальный Rekordbox (⌘Q). Сохраняются master.db и файлы анализа; это не штатный архив Backup Library.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Токен хранится в Связке ключей этого Mac. При запуске подключение проверяется автоматически. «Отключить Яндекс.Диск» удаляет локальный токен, но не удаляет музыку и не отзывает доступ на сайте Яндекса.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if !cloudToken.isEmpty {
                    Button("Отключить Яндекс.Диск") { disconnectCloud() }
                }
                Spacer()
                Button("Отмена") { tokenDraft = ""; showCloudSettings = false }
                Button("Подключить и проверить") {
                    connectCloud()
                }.buttonStyle(.borderedProminent)
                    .disabled(!YandexBackup.validToken(tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)) || !YandexBackup.validateFolder(folderDraft.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }.padding(24).frame(width: 540)
    }

    private func applyCloudPlan(_ plan: CloudPlan) {
        cloudPlan = plan
        cloudStorageProgress = nil
        freeBytes = plan.free
        remainingBytes = plan.remaining
        savedTrackCount = plan.saved.count
        library = BackupEngine.LibrarySummary(totalCount: plan.total,
            foundCount: plan.entries.count + plan.skipped.filter { $0.duplicate }.count,
            missingCount: plan.skipped.filter { !$0.duplicate }.count,
            duplicateCount: plan.skipped.filter { $0.duplicate }.count,
            requiredBytes: plan.entries.reduce(0) { $0 + $1.size })
    }

    private func analyzeCloud(full: Bool = false) {
        guard !isProcessing else { return }
        isProcessing = true
        operation = "Анализ библиотеки..."
        errorMessage = nil; summary = nil; progress = nil; wasStopped = false
        cacheNotice = nil
        cloudMetadataSaved = false; metadataNotice = nil
        metadataProgress = nil; metadataStarted = nil; metadataElapsed = nil; metadataCleanupWarning = false
        cloudPlan = nil; cloudStorageProgress = nil; freeBytes = nil; remainingBytes = nil; savedTrackCount = 0
        let token = cloudToken, folder = cloudFolder, xml = xmlURL
        let id = UUID()
        scanID = id
        if xml != nil && !token.isEmpty {
            scanProgress = CloudScanProgress(checked: 0, total: 0, cached: 0, hashed: 0, elapsed: 0, stage: "Анализ библиотеки...")
        }
        Task {
            defer { scanID = nil; scanProgress = nil; isProcessing = false }
            do {
                if let xml {
                    library = try await Task.detached { try BackupEngine.analyzeLibrary(xmlURL: xml) }.value
                }
                guard !token.isEmpty else { return }
                let client = YandexBackup(token: token)
                if let xml {
                    operation = "Получение списка файлов из облака..."
                    scanProgress = CloudScanProgress(checked: 0, total: library?.totalCount ?? 0, cached: 0, hashed: 0, elapsed: 0, stage: operation)
                    let prepared = try await Task.detached {
                        try await client.prepare(xml: xml, folder: folder, full: full, onScan: { update in
                            Task { @MainActor in
                                guard self.scanID == id, self.isProcessing else { return }
                                if let old = self.scanProgress, update.checked < old.checked || (update.checked == old.checked && update.elapsed < old.elapsed) { return }
                                self.scanProgress = update
                                self.operation = update.stage
                            }
                        })
                    }.value
                    applyCloudPlan(prepared.plan)
                    if !prepared.cacheSaved { cacheNotice = "Кэш не сохранён; следующая проверка может быть долгой" }
                } else {
                    operation = "Проверка подключения к облаку..."
                    freeBytes = try await client.freeBytes()
                }
            } catch {
                cloudPlan = nil; cloudStorageProgress = nil; freeBytes = nil; remainingBytes = nil
                handleCloudError(error)
            }
        }
    }

    // A one-time explicit selection prevents quietly backing up an old/default
    // database when the active library was moved elsewhere.
    private func chooseDatabaseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Выберите папку действующей базы Rekordbox"
        panel.message = "Папка должна содержать master.db и share/PIONEER/USBANLZ. Не выбирайте папку с музыкой или ZIP-архив."
        panel.prompt = "Выбрать папку базы"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        let fm = FileManager.default
        let defaultRoot = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Pioneer/rekordbox", isDirectory: true)
        panel.directoryURL = databaseFolderPath.isEmpty ? defaultRoot : URL(fileURLWithPath: databaseFolderPath, isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let root = url.standardizedFileURL
        guard fm.fileExists(atPath: root.appendingPathComponent("master.db").path),
              fm.fileExists(atPath: root.appendingPathComponent("share/PIONEER/USBANLZ").path) else {
            errorMessage = "В выбранной папке нет master.db или share/PIONEER/USBANLZ. Выберите папку действующей базы Rekordbox."
            return nil
        }
        databaseFolderPath = root.path
        return root
    }

    private func startCloudBackup() {
        guard canStart, let plan = cloudPlan, !cloudToken.isEmpty else { return }
        guard !YandexBackup.isRekordboxRunning() else {
            errorMessage = "Закройте оригинальный Rekordbox через ⌘Q, затем снова запустите резервное копирование. База не должна изменяться во время создания снимка."
            return
        }
        let savedRoot = URL(fileURLWithPath: databaseFolderPath, isDirectory: true)
        let databaseRoot: URL
        if !databaseFolderPath.isEmpty,
           FileManager.default.fileExists(atPath: savedRoot.appendingPathComponent("master.db").path),
           FileManager.default.fileExists(atPath: savedRoot.appendingPathComponent("share/PIONEER/USBANLZ").path) {
            databaseRoot = savedRoot
        } else {
            guard let selected = chooseDatabaseFolder() else { return }
            databaseRoot = selected
        }
        let client = YandexBackup(token: cloudToken)
        isProcessing = true; isStopping = false; wasStopped = false
        cloudMetadataSaved = false; metadataNotice = nil
        metadataProgress = nil; metadataStarted = nil; metadataElapsed = nil; metadataCleanupWarning = false
        operation = plan.remaining == 0 ? "Подготовка отчёта CSV..." : "Загрузка музыки в облако..."
        summary = nil; errorMessage = nil; progress = nil
        let id = UUID()
        cloudBackupID = id
        let task = Task.detached {
            try await client.run(plan: plan, onProgress: { update, storage in
                Task { @MainActor in
                    if self.cloudBackupID == id, self.backupTask != nil, storage.confirmedBytes >= (self.cloudStorageProgress?.confirmedBytes ?? 0),
                       update.copiedCount >= (self.progress?.copiedCount ?? 0),
                       update.elapsedTime >= (self.progress?.elapsedTime ?? 0) {
                        self.progress = update; self.cloudStorageProgress = storage
                    }
                }
            })
        }
        backupTask = task
        Task {
            defer { isProcessing = false; isStopping = false; backupTask = nil; metadataTask = nil; cloudBackupID = nil; progress = nil }
            do {
                let result = try await task.value
                summary = result
                savedTrackCount = result.copiedCount
                wasStopped = result.copiedCount + result.failedCount + result.missingCount + result.duplicateCount < result.totalCount || isStopping
                if result.failedCount > 0 {
                    errorMessage = result.results.last(where: { $0.status.hasPrefix("Ошибка:") })?.status ?? "Загрузка остановлена из-за ошибки. Проверьте отчёт."
                }
            } catch {
                if task.isCancelled { wasStopped = true }
                else { errorMessage = error.localizedDescription }
            }
            cloudBackupID = nil; progress = nil
            operation = "Проверка сохранённых файлов в облаке..."
            do {
                let refreshed = try await Task.detached { try await client.refresh(plan) }.value
                applyCloudPlan(refreshed)
                if let previous = summary {
                    do {
                        let reconciled = try await Task.detached {
                            try client.reconcile(previous, with: refreshed)
                        }.value
                        summary = reconciled
                        wasStopped = refreshed.saved.count < refreshed.entries.count
                        if previous.failedCount > 0 {
                            errorMessage = reconciled.results.last(where: { $0.status.hasPrefix("Ошибка:") })?.status
                        }
                        if isStopping || task.isCancelled || refreshed.saved.count < refreshed.entries.count || reconciled.failedCount > 0 {
                            // Keep the report on Mac. A stopped/partial upload must not
                            // silently start more uploads or report full completion.
                            wasStopped = true
                            metadataNotice = "CSV сохранён на Mac. Продолжите резервное копирование для завершения всех этапов."
                        } else {
                            await archiveCloudMetadata(client: client, plan: refreshed, reportURL: reconciled.reportURL, databaseRoot: databaseRoot)
                        }
                    } catch {
                        // The verified cloud count remains available even if CSV writing fails.
                        summary = nil
                        errorMessage = "Файлы в облаке проверены, но не удалось обновить отчёт: " + error.localizedDescription
                    }
                }
            } catch {
                cloudPlan = nil; cloudStorageProgress = nil; freeBytes = nil; remainingBytes = nil
                handleCloudError(error)
            }
        }
    }

    private func archiveCloudMetadata(client: YandexBackup, plan: CloudPlan, reportURL: URL, databaseRoot: URL) async {
        operation = "Подготовка CSV, XML, каталога и базы..."
        cloudMetadataSaved = false
        metadataNotice = nil
        let started = Date()
        metadataStarted = started
        metadataElapsed = nil
        metadataCleanupWarning = false
        metadataProgress = CloudMetadataProgress(fraction: 0, verified: 0, stage: operation)
        defer { if metadataElapsed == nil { metadataElapsed = Date().timeIntervalSince(started) } }
        do {
            let task = Task.detached {
                try await client.saveMetadata(plan: plan, reportURL: reportURL, databaseRoot: databaseRoot, onProgress: { update in
                    await MainActor.run {
                        self.metadataProgress = update
                        self.operation = update.stage
                    }
                })
            }
            metadataTask = task
            defer { metadataTask = nil }
            let retention = try await task.value
            if task.isCancelled || isStopping { throw CancellationError() }
            if let available = try? await client.freeBytes() { freeBytes = available }
            if isStopping { throw CancellationError() }
            cloudMetadataSaved = true
            metadataElapsed = Date().timeIntervalSince(started)
            metadataCleanupWarning = retention.failed || retention.retained > 3
            operation = metadataCleanupWarning ? "База и каталог сохранены; очистка не завершена" : "CSV, XML, каталог и база сохранены"
            metadataProgress = CloudMetadataProgress(fraction: metadataCleanupWarning ? 0.99 : 1, verified: 4, stage: metadataCleanupWarning ? "База сохранена; старые отчёты требуют проверки" : "CSV, XML, каталог и база сохранены и проверены")
            metadataNotice = "CSV, XML, каталог и база сохранены. Контрольные суммы проверены. " + retention.message
        } catch {
            // Music was already verified. Do not mark music as failed or delete the current local report.
            if error is CancellationError || isStopping { wasStopped = true }
            let last = metadataProgress
            metadataProgress = CloudMetadataProgress(fraction: min(last?.fraction ?? 0, 0.99), verified: last?.verified ?? 0, stage: wasStopped ? "Остановлено. Можно продолжить" : "Сохранение не подтверждено")
            metadataNotice = "Сохранение CSV/XML/каталога/базы не завершено: " + error.localizedDescription + " Текущий отчёт оставлен на Mac."
            if let http = error as? CloudHTTPError, http.status == 401 {
                handleCloudError(error)
            }
        }
    }

    private func startBackup() {
        if cloudMode { startCloudBackup(); return }
        guard let xmlURL, let destinationURL, hasEnoughSpace, remainingBytes != 0, !isProcessing else { return }
        isProcessing = true
        operation = "Копирование музыки..."
        summary = nil
        errorMessage = nil
        progress = nil
        isStopping = false
        wasStopped = false
        guard let drive = localDrive, drive.connected() else {
            isProcessing = false
            errorMessage = DriveLost().localizedDescription
            return
        }
        auditNotice = nil
        let task = Task.detached {
            try BackupEngine.run(xmlURL: xmlURL, destinationURL: destinationURL,expectedDrive:drive,
                onProgress: { update in
                    Task { @MainActor in
                        if self.backupTask != nil { self.progress = update }
                    }
                }, shouldStop: { Task.isCancelled })
        }
        backupTask = task
        Task {
            defer {
                isProcessing = false
                isStopping = false
                backupTask = nil
                progress = nil
            }
            do {
                let result = try await task.value
                wasStopped = result.copiedCount + result.missingCount + result.failedCount + result.duplicateCount < result.totalCount
                summary = result
            } catch {
                wasStopped = true
                errorMessage = error.localizedDescription
                if !drive.connected() {
                    guard let next = try? DiskSafety(destinationURL), drive.sameVolume(next) else { return }
                    localDrive = next
                }
            }
            backupTask = nil
            progress = nil
            operation = "Обновление результатов..."
            freeBytes = nil
            remainingBytes = nil
            do {
                freeBytes = try await Task.detached { try BackupEngine.freeBytes(at: destinationURL) }.value
                remainingBytes = try await Task.detached {
                    try BackupEngine.remainingBytes(xmlURL: xmlURL, destinationURL: destinationURL)
                }.value
                savedTrackCount = try await Task.detached {
                    try BackupEngine.savedTrackCount(xmlURL: xmlURL, destinationURL: destinationURL)
                }.value
            } catch {
                remainingBytes = nil
                if errorMessage == nil { errorMessage = error.localizedDescription }
            }
        }
    }
}

// Size each new window once, respecting the available display area.
// Works with AppKit on macOS 12 and later, without changing MyApp.swift.
private struct WindowSetupView: NSViewRepresentable {
    final class SetupView: NSView {
        private weak var configuredWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window = self.window else { return }
            window.title = "Rekordbox Music Backup"
            guard configuredWindow !== window else { return }
            configuredWindow = window

            // Allow SwiftUI to finish creating and restoring the window first.
            DispatchQueue.main.async { [weak window] in
                guard let window,
                      !window.styleMask.contains(.fullScreen),
                      let screen = window.screen ?? NSScreen.main else { return }

                // Start with a compact, centered window, not a maximized desktop window.
                // Convert the desired content size to a frame including the title bar.
                let visible = screen.visibleFrame.insetBy(dx: 12, dy: 12)
                let desired = window.frameRect(forContentRect: NSRect(
                    x: 0, y: 0, width: 1040, height: 680
                ))
                let width = min(desired.width, visible.width)
                let height = min(desired.height, visible.height)
                let frame = NSRect(
                    x: visible.midX - width / 2,
                    y: visible.midY - height / 2,
                    width: width,
                    height: height
                )
                window.setFrame(frame, display: true)
            }
        }
    }

    func makeNSView(context: Context) -> SetupView { SetupView() }

    func updateNSView(_ nsView: SetupView, context: Context) {
        nsView.window?.title = "Rekordbox Music Backup"
    }
}


// Decorative curves follow the reference's blue light waves.
private struct AuroraRibbon: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: -0.10*w, y: 1.03*h))
        p.addCurve(to: CGPoint(x: 0.60*w, y: 0.64*h), control1: CGPoint(x: 0.18*w, y: 1.12*h), control2: CGPoint(x: 0.40*w, y: 0.86*h))
        p.addCurve(to: CGPoint(x: 1.08*w, y: -0.12*h), control1: CGPoint(x: 0.78*w, y: 0.33*h), control2: CGPoint(x: 0.78*w, y: -0.07*h))
        p.addLine(to: CGPoint(x: 1.12*w, y: 0.26*h))
        p.addCurve(to: CGPoint(x: 0.64*w, y: 0.82*h), control1: CGPoint(x: 0.88*w, y: 0.24*h), control2: CGPoint(x: 0.82*w, y: 0.64*h))
        p.addCurve(to: CGPoint(x: -0.10*w, y: 1.17*h), control1: CGPoint(x: 0.40*w, y: 1.06*h), control2: CGPoint(x: 0.18*w, y: 1.18*h))
        p.closeSubpath()
        return p
    }
}

private struct AuroraEdge: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: -0.10*w, y: 1.03*h))
        p.addCurve(to: CGPoint(x: 0.60*w, y: 0.64*h), control1: CGPoint(x: 0.18*w, y: 1.12*h), control2: CGPoint(x: 0.40*w, y: 0.86*h))
        p.addCurve(to: CGPoint(x: 1.08*w, y: -0.12*h), control1: CGPoint(x: 0.78*w, y: 0.33*h), control2: CGPoint(x: 0.78*w, y: -0.07*h))
        return p
    }
}

private struct AuroraBackdrop: View {
    private let navy = Color(red: 0.012, green: 0.029, blue: 0.066)
    private let blue = Color(red: 0.035, green: 0.34, blue: 0.94)
    private let cyan = Color(red: 0.10, green: 0.78, blue: 1.0)

    var body: some View {
        ZStack {
            LinearGradient(colors: [navy, Color(red: 0.045, green: 0.105, blue: 0.22), navy], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [blue.opacity(0.40), .clear], center: .topTrailing, startRadius: 10, endRadius: 480)
            RadialGradient(colors: [blue.opacity(0.35), .clear], center: .bottomLeading, startRadius: 10, endRadius: 360)
            AuroraRibbon().fill(LinearGradient(colors: [.clear, blue.opacity(0.22), cyan.opacity(0.22)], startPoint: .bottomLeading, endPoint: .topTrailing))
            AuroraEdge().stroke(LinearGradient(colors: [.clear, cyan.opacity(0.30), .clear], startPoint: .leading, endPoint: .trailing), lineWidth: 1.5)
                .shadow(color: cyan.opacity(0.50), radius: 10)
            AuroraRibbon().fill(blue.opacity(0.12)).rotationEffect(.degrees(180))
                .offset(x: -70, y: 85)
                .blur(radius: 15)
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

// MARK: - Keychain (local macOS login keychain; no iCloud sync or extra entitlements)
private enum CloudCredentials {
    static let folderKey = "RekordboxBackup.Yandex.folder"
    static let clientIDKey = "RekordboxBackup.Yandex.clientID"
    private static let service = "RekordboxMusicBackup.YandexDisk"
    private static let account = "oauth-token"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func failure(_ status: OSStatus) -> NSError {
        // Do not include any credentials or server response in diagnostics.
        NSError(domain: "RekordboxBackup.Keychain", code: Int(status), userInfo: [
            NSLocalizedDescriptionKey: "Связка ключей macOS: не удалось выполнить операцию (код \(status)). Проверьте доступ к Связке ключей и повторите попытку."
        ])
    }

    static func readToken() throws -> String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw failure(status) }
        guard let data = result as? Data, let token = String(data: data, encoding: .utf8) else {
            throw failure(errSecDecode)
        }
        return token
    }

    static func storeToken(_ token: String) throws {
        let data = Data(token.utf8)
        let changes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw failure(status) }
        var attributes = query
        attributes[kSecValueData as String] = data
        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let retry = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
            guard retry == errSecSuccess else { throw failure(retry) }
        } else if addStatus != errSecSuccess {
            throw failure(addStatus)
        }
    }

    static func removeToken() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }
}

// MARK: - U7.3 isolated API benchmark
private struct APISpeedTestSheet: View {
    let token: String
    @Environment(\.dismiss) private var dismiss
    @State private var testTask: Task<Void, Never>?
    @State private var running = false
    @State private var started = false
    @State private var messages: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Тест скорости API Яндекс.Диска").font(.title2.bold())
            Text("Один тестовый файл 16 МиБ, пять имён, один поток. Создаётся отдельная папка в корне Диска. Музыка и база Rekordbox не используются и не изменяются.")
                .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            if running { ProgressView("Тест выполняется…") }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(messages.enumerated()), id: \.offset) { item in
                        Text(item.element).font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 220)
            Text("Отчёт: APISpeedTestDiagnostics.txt. Тестовые файлы в облаке не удаляются автоматически.")
                .font(.caption).foregroundColor(.secondary)
            HStack {
                Button("Открыть отчёт") {
                    if let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                        let url = folder.appendingPathComponent("Rekordbox Music Backup/APISpeedTestDiagnostics.txt")
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }.disabled(!started || running)
                Spacer()
                if running {
                    Button("Остановить") { testTask?.cancel() }
                } else {
                    Button("Закрыть") { dismiss() }
                    Button(started ? "Повторить тест" : "Начать тест") { begin() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }.padding(24).frame(width: 580)
        .interactiveDismissDisabled(running)
        .onDisappear { testTask?.cancel() }
    }

    @MainActor private func begin() {
        guard !running else { return }
        running = true; started = true; messages = []
        let client = YandexBackup(token: token)
        testTask = Task { @MainActor in
            defer { running = false; testTask = nil }
            do {
                try await client.runAPISpeedTest { line in
                    await MainActor.run { messages.append(line) }
                }
                messages.append("Тест завершён. Откройте и отправьте отчёт.")
            } catch {
                if Task.isCancelled || error is CancellationError {
                    messages.append("Тест остановлен. Частичный отчёт сохранён, если был создан.")
                } else {
                    messages.append("Тест не завершён: " + String(describing: type(of: error)))
                }
            }
        }
    }
}

// MARK: - Yandex Disk (separate engine; local BackupEngine stays unchanged)
nonisolated struct CloudFailure: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}
nonisolated struct CloudHTTPError: LocalizedError, Sendable {
    let status: Int
    var errorDescription: String? {
        switch status {
        case 401: return "Яндекс.Диск: токен недействителен. Подключитесь заново."
        case 403: return "Яндекс.Диск: доступ отклонён. Проверьте права приложения."
        case 404: return "Яндекс.Диск: ресурс не найден."
        case 409: return "Яндекс.Диск: конфликт имени файла или папки."
        case 429: return "Яндекс.Диск: слишком много запросов. Продолжите позднее."
        case 507: return "Яндекс.Диск: недостаточно свободного места."
        default: return "Яндекс.Диск: HTTP \(status)."
        }
    }
}
// Only transient transport failures are retried; credentials and signed URLs
// are never included in the error message or CSV.
nonisolated struct CloudTransportFailure: LocalizedError, Sendable {
    let message: String
    let retryable: Bool
    var errorDescription: String? { message }

    init(_ error: Error, message: String) {
        self.message = message
        let code = (error as? URLError)?.code
        self.retryable = [.timedOut, .cannotFindHost, .cannotConnectToHost,
                          .networkConnectionLost, .dnsLookupFailed, .notConnectedToInternet,
                          .resourceUnavailable].contains(where: { $0 == code })
    }
}
private nonisolated struct CloudPendingVerification: LocalizedError, Sendable {
    var errorDescription: String? { "Сервер пока не подтвердил содержимое файла. Повторите проверку папки." }
}
// Cache only digests and local file metadata; no credentials or audio bytes.
nonisolated struct CloudFileSignature: Codable, Equatable, Sendable {
    let device: Int64
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanos: Int64
    let changedSeconds: Int64
    let changedNanos: Int64

    static func read(_ url: URL) throws -> CloudFileSignature {
        var info = stat()
        let result: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return Darwin.fstatat(AT_FDCWD, path, &info, 0)
        }
        guard result == 0, (Int32(info.st_mode) & Int32(S_IFMT)) == Int32(S_IFREG) else {
            throw CloudFailure(message: "Не удалось проверить исходный файл: \(url.lastPathComponent)")
        }
        return CloudFileSignature(device: Int64(info.st_dev), inode: UInt64(info.st_ino),
            size: Int64(info.st_size), modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
            modifiedNanos: Int64(info.st_mtimespec.tv_nsec), changedSeconds: Int64(info.st_ctimespec.tv_sec),
            changedNanos: Int64(info.st_ctimespec.tv_nsec))
    }
}
private nonisolated struct CloudDigestRecord: Codable, Sendable {
    let signature: CloudFileSignature
    let sha256: String
    let md5: String
    var valid: Bool {
        func validHex(_ value: String, _ count: Int) -> Bool {
            value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        return validHex(sha256, 64) && validHex(md5, 32)
    }
}
private nonisolated struct CloudDigestCache: Codable, Sendable {
    var schema = 1
    var records: [String: CloudDigestRecord] = [:]

    private static func fileURL() throws -> URL {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("Rekordbox Music Backup", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("CloudDigestCache-v1.json")
    }
    static func load() -> CloudDigestCache {
        guard let url = try? fileURL(), let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(Self.self, from: data), cache.schema == 1 else { return Self() }
        return cache
    }
    func save() -> Bool {
        do {
            let url = try Self.fileURL()
            try JSONEncoder().encode(self).write(to: url, options: .atomic)
            return true
        } catch { return false }
    }
}
// Bytes sent by the active PUTs are displayed separately from verified cloud objects.
private nonisolated struct DatabaseTransferStats: Sendable {
    let sent: Int64
    let total: Int64
    let speed: Double
    let confirmed: Int
    let count: Int
    var eta: String {
        guard speed > 1, total > sent else { return total == sent ? "00:00" : "—" }
        let seconds = Int(min(31_536_000, Double(total - sent) / speed))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
private nonisolated final class DatabaseTransferCounter: @unchecked Sendable {
    private let lock = NSLock()
    private let sizes: [String: Int64]
    private let total: Int64
    private var bytes: [String: Int64] = [:]
    private var completed = Set<String>()
    private var lastBytes: Int64 = 0
    private var lastTime = ProcessInfo.processInfo.systemUptime
    init(sizes: [String: Int64]) {
        self.sizes = sizes
        self.total = sizes.values.reduce(0, +)
    }
    func update(_ name: String, _ amount: Int64) {
        lock.lock(); defer { lock.unlock() }
        guard !completed.contains(name), let size = sizes[name] else { return }
        bytes[name] = min(size, max(0, amount))
    }
    func finish(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        guard let size = sizes[name] else { return }
        bytes[name] = size
        completed.insert(name)
    }
    func sample() -> DatabaseTransferStats {
        lock.lock(); defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        let sent = bytes.values.reduce(0, +)
        let speed = Double(max(0, sent - lastBytes)) / max(0.001, now - lastTime)
        lastTime = now; lastBytes = sent
        return DatabaseTransferStats(sent: sent, total: total, speed: speed, confirmed: completed.count, count: sizes.count)
    }
}

private nonisolated struct CloudMetadataProgress: Sendable {
    let fraction: Double
    let verified: Int
    let stage: String
    var transfer: DatabaseTransferStats? = nil
}
private nonisolated struct CloudReportRetention: Sendable {
    var removed = 0
    var retained = 0
    var verified = 0
    var failed = false
    var failureReason: String? = nil
    var catalogTotal: Int = 0
    var catalogAdded: Int = 0
    var databaseArchive: String? = nil
    var message: String {
        let count = "Каталог: \(catalogTotal) записей, новых: \(catalogAdded). Старых CSV подтверждено в облаке: \(verified)." + (databaseArchive.map { " Снимок базы: " + $0 + "." } ?? "")
        if failed {
            return count + " Очистка не завершена. Удалено проверенных отчётов: \(removed). Остальные оставлены на Mac." + (failureReason.map { " Причина: " + $0 } ?? "")
        }
        if retained > 3 { return count + " На Mac оставлено CSV: \(retained) (в том числе защищённые). Удалено проверенных: \(removed)." }
        return count + " На Mac оставлено CSV: \(retained). Удалено проверенных: \(removed)."
    }
}
private nonisolated struct CloudScanProgress: Sendable {
    let checked: Int
    let total: Int
    let cached: Int
    let hashed: Int
    let elapsed: TimeInterval
    let stage: String
    var fraction: Double { total > 0 ? min(1, Double(checked) / Double(total)) : 0 }
    var timeText: String {
        guard checked > 0, total > 0, elapsed > 0 else { return "—" }
        let estimate = elapsed * Double(max(0, total - checked)) / Double(checked)
        let seconds = Int(min(31_536_000, max(0, estimate)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
nonisolated struct CloudEntry: Sendable {
    let name: String
    let artist: String
    let source: URL
    let remoteName: String
    let sha256: String
    let md5: String
    let size: Int64
    let signature: CloudFileSignature

    func checkSource() throws {
        guard try CloudFileSignature.read(source) == signature else {
            throw CloudFailure(message: "Исходный файл изменился. Повторно выберите XML для анализа: \(source.lastPathComponent)")
        }
    }
}
private nonisolated struct CloudSkipped: Sendable {
    let name: String
    let artist: String
    let source: String
    let duplicate: Bool
}
private nonisolated struct CloudPlan: Sendable {
    let entries: [CloudEntry]
    let skipped: [CloudSkipped]
    let folder: String
    let xmlURL: URL
    let xmlSHA256: String
    let saved: Set<String>
    let free: Int64
    var remaining: Int64 { entries.filter { !saved.contains($0.remoteName) }.reduce(0) { $0 + $1.size } }
    var total: Int { entries.count + skipped.count }
}
// A catalog entry identifies a verified object and preserves the original path.
// Different paths or versions of the same audio are intentionally preserved.
nonisolated struct MusicCatalogRecord: Codable, Equatable, Sendable {
    let title: String
    let artist: String
    let originalFileName: String
    let originalPath: String
    let cloudPath: String
    let sha256: String
    let sizeBytes: Int64

    var identity: String { cloudPath }
}
nonisolated struct MusicCatalogSnapshot: Codable, Sendable {
    let schemaVersion: Int
    let records: [MusicCatalogRecord]

    static func merged(_ previous: [MusicCatalogRecord], _ current: [MusicCatalogRecord]) throws -> [MusicCatalogRecord] {
        var records: [String: MusicCatalogRecord] = [:]
        for record in previous + current {
            if let old = records[record.identity] {
                guard old.sha256 == record.sha256, old.sizeBytes == record.sizeBytes,
                      old.originalPath == record.originalPath else {
                    throw CloudFailure(message: "Конфликт записей каталога. Старые копии не изменены.")
                }
                // Prefer current non-empty metadata, but never lose a known value.
                records[record.identity] = MusicCatalogRecord(
                    title: record.title.isEmpty ? old.title : record.title,
                    artist: record.artist.isEmpty ? old.artist : record.artist,
                    originalFileName: record.originalFileName, originalPath: record.originalPath,
                    cloudPath: record.cloudPath, sha256: record.sha256, sizeBytes: record.sizeBytes)
            } else { records[record.identity] = record }
        }
        return records.values.sorted { $0.identity < $1.identity }
    }
}
private nonisolated struct CloudDiskInfo: Decodable, Sendable {
    let total_space: Int64
    let used_space: Int64
}
nonisolated struct CloudResource: Decodable, Sendable {
    let name: String?
    let type: String?
    let size: Int64?
    let sha256: String?
    let md5: String?
    let modified: String?
    let embedded: CloudResourceList?
    enum CodingKeys: String, CodingKey { case name, type, size, sha256, md5, modified; case embedded = "_embedded" }
    fileprivate func matches(_ entry: CloudEntry) -> Bool {
        guard type == "file", size == entry.size else { return false }
        if let sha256, !sha256.isEmpty { return sha256.lowercased() == entry.sha256 }
        return md5?.lowercased() == entry.md5
    }
}
nonisolated struct CloudResourceList: Decodable, Sendable {
    let items: [CloudResource]
    let total: Int?
}
nonisolated struct CloudUploadLink: Decodable, Sendable {
    let href: String
    let method: String?
    let templated: Bool?
}

// Do not forward OAuth credentials or signed upload URLs through redirects.
private nonisolated final class CloudRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
private nonisolated final class CloudUploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let callback: @Sendable (Int64) -> Void
    init(callback: @escaping @Sendable (Int64) -> Void) { self.callback = callback }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) { callback(totalBytesSent) }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// Values shown during uploads are based on verified files and the server's
// quota at the start of this run. The final refresh gets the exact quota again.
private nonisolated struct CloudStorageProgress: Sendable {
    let confirmedBytes: Int64
    let estimatedFreeBytes: Int64

    init(savedBefore: Int64, newlyConfirmed: Int64, freeAtStart: Int64) {
        confirmedBytes = savedBefore + newlyConfirmed
        estimatedFreeBytes = max(0, freeAtStart - newlyConfirmed)
    }
}

// The four workers share one progress accumulator. All mutations and emissions
// are serialized; bytes in flight are not counted as verified cloud storage.
private nonisolated final class CloudParallelProgress: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Int
    private let skipped: Int
    private let totalBytes: Int64
    private let savedBytes: Int64
    private let freeAtStart: Int64
    private let started = ProcessInfo.processInfo.systemUptime
    private let callback: @Sendable (BackupEngine.BackupProgress, CloudStorageProgress) -> Void
    private var copied: Int
    private var failed = 0
    private var confirmed: Int64 = 0
    private var active: [String: (id: UUID, bytes: Int64)] = [:]
    private var lastEmission: TimeInterval = 0

    init(plan: CloudPlan, callback: @escaping @Sendable (BackupEngine.BackupProgress, CloudStorageProgress) -> Void) {
        total = plan.total
        skipped = plan.skipped.count
        totalBytes = plan.remaining
        savedBytes = plan.entries.filter { plan.saved.contains($0.remoteName) }.reduce(Int64(0)) { $0 + $1.size }
        freeAtStart = plan.free
        copied = plan.saved.count
        self.callback = callback
    }
    private func emitLocked(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastEmission >= 0.2 else { return }
        lastEmission = now
        let inFlight = active.values.reduce(Int64(0)) { $0 + $1.bytes }
        callback(BackupEngine.BackupProgress(totalCount: total, processedCount: copied + skipped + failed,
                  copiedCount: copied, copiedBytes: min(totalBytes, confirmed + inFlight),
                  totalBytes: totalBytes, elapsedTime: now - started),
                 CloudStorageProgress(savedBefore: savedBytes, newlyConfirmed: confirmed, freeAtStart: freeAtStart))
    }
    func emit() {
        lock.lock(); defer { lock.unlock() }
        emitLocked(force: true)
    }
    func begin(_ name: String) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let id = UUID()
        active[name] = (id, 0)
        emitLocked(force: true)
        return id
    }
    func sent(_ name: String, attempt: UUID, bytes: Int64, size: Int64) {
        lock.lock(); defer { lock.unlock() }
        guard let current = active[name], current.id == attempt else { return }
        active[name] = (attempt, max(current.bytes, min(size, max(0, bytes))))
        emitLocked(force: false)
    }
    func clearAttempt(_ name: String, attempt: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard active[name]?.id == attempt else { return }
        active.removeValue(forKey: name)
        emitLocked(force: true)
    }
    func finish(_ entry: CloudEntry, success: Bool, failure: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        active.removeValue(forKey: entry.remoteName)
        if success { copied += 1; confirmed += entry.size }
        if failure { failed += 1 }
        emitLocked(force: true)
    }
}
private nonisolated enum CloudWorkerResult: Sendable {
    case success(CloudEntry)
    case failure(CloudEntry, String)
    case cancelled(CloudEntry)
}

// Diagnostic log: no OAuth tokens, URLs, paths or filenames are recorded.
private nonisolated final class DatabaseDiagnosticLog: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private let started = ProcessInfo.processInfo.systemUptime
    init(fileName: String = "DatabaseUploadDiagnostics.txt",
         heading: String = "Rekordbox Music Backup 13.6 U8.3 — database upload diagnostics") throws {
        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Rekordbox Music Backup", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName)
        try Data((heading + "\n").utf8).write(to: url, options: .atomic)
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }
    deinit { try? handle.close() }
    func record(_ message: String) {
        lock.lock(); defer { lock.unlock() }
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        let line = String(format: "%9.3f s  ", elapsed) + message + "\n"
        try? handle.write(contentsOf: Data(line.utf8))
    }
}

nonisolated final class YandexBackup: @unchecked Sendable {
    private let token: String
    let session: URLSession
    init(token: String) {
        self.token = token
        let config = URLSessionConfiguration.ephemeral
        #if RESTORE_TESTS
        config.protocolClasses = [FixtureProtocol.self]
        #endif
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 3600
        config.httpShouldSetCookies = false
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: CloudRedirectGuard(), delegateQueue: nil)
    }
    deinit { session.finishTasksAndInvalidate() }

    // Benchmark uses the exact production upload() path, but never touches a backup.
    func runAPISpeedTest(onUpdate: @escaping @Sendable (String) async -> Void) async throws {
        let log = try DatabaseDiagnosticLog(fileName: "APISpeedTestDiagnostics.txt",
            heading: "Rekordbox Music Backup 13.6 U8.3 — API extension speed test")
        let fm = FileManager.default
        let id = UUID().uuidString
        let temporary = fm.temporaryDirectory.appendingPathComponent("RekordboxAPISpeedTest-" + id, isDirectory: true)
        let folder = "Rekordbox API Speed Test " + id
        let size = 16 * 1024 * 1024
        let names = ["Sample.bin", "Sample.zip", "Sample.backup", "Sample.txt", "Sample"]
        log.record("single stream; same random payload; bytes=\(size); 5 unique remote names; no retries")
        do {
            try Task.checkCancellation()
            try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: temporary) }
            let available = try await freeBytes()
            guard available >= Int64(size * names.count) + 1_000_000_000 else {
                throw CloudFailure(message: "Недостаточно места для теста с учётом резерва 1 ГБ.")
            }
            try await ensureFolder(folder)
            // Random, non-personal bytes; extension alone changes, not the content or MIME header.
            var bytes = Data(count: size)
            let randomStatus = bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> OSStatus in
                guard let address = buffer.baseAddress else { return errSecParam }
                return SecRandomCopyBytes(kSecRandomDefault, size, address)
            }
            guard randomStatus == errSecSuccess else { throw CloudFailure(message: "Не удалось создать тестовые данные.") }
            let local = temporary.appendingPathComponent("Sample.bin")
            try bytes.write(to: local, options: .atomic)
            let entry = try metadataEntry(local)
            log.record("local payload SHA-256=\(entry.sha256)")
            var passed = 0
            for (index, name) in names.enumerated() {
                try Task.checkCancellation()
                let label = "[\(index + 1)/\(names.count)] " + name
                await onUpdate(label + ": загрузка…")
                let trace: @Sendable (String) -> Void = { message in log.record(name + ": " + message) }
                let path = folder + "/" + name
                let start = ProcessInfo.processInfo.systemUptime
                do {
                    try await upload(entry, path: path, diagnostic: trace, onBytes: { _ in })
                    try await requireDatabaseResource(path: path, size: entry.size, hash: entry.sha256)
                    let elapsed = max(0.001, ProcessInfo.processInfo.systemUptime - start)
                    let result = String(format: "verified SHA-256; total %.3f s; %.1f KiB/s (incl. API and verification)", elapsed, Double(entry.size) / 1024 / elapsed)
                    trace(result)
                    await onUpdate(label + ": " + String(format: "%.1f сек., %.1f КиБ/с; SHA-256 OK", elapsed, Double(entry.size) / 1024 / elapsed))
                    passed += 1
                } catch {
                    if Task.isCancelled || error is CancellationError { trace("cancelled"); throw CancellationError() }
                    let code = (error as? CloudHTTPError).map { " HTTP \($0.status)" } ?? ""
                    let result = "failed: " + String(describing: type(of: error)) + code
                    trace(result)
                    await onUpdate(label + ": " + result)
                }
            }
            log.record("test finished; verified=\(passed)/\(names.count)")
        } catch {
            log.record(Task.isCancelled || error is CancellationError ? "test cancelled" : "test aborted: " + String(describing: type(of: error)))
            throw error
        }
    }

    static func validateFolder(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 120 &&
        name.rangeOfCharacter(from: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\"))) == nil
    }
    static func validToken(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.count <= 4096 && token.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
    }
    func api(_ endpoint: String, method: String = "GET", query: [URLQueryItem] = []) async throws -> (Data, Int) {
        try Task.checkCancellation()
        var components = URLComponents()
        components.scheme = "https"
        components.host = "cloud-api.yandex.net"
        components.path = "/v1/disk" + endpoint
        if !query.isEmpty {
            components.queryItems = query
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw CloudFailure(message: "Некорректный адрес API.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) }
        catch { if Task.isCancelled { throw CancellationError() }; throw CloudTransportFailure(error, message: "Не удалось связаться с Яндекс.Диском. Проверьте интернет и повторите попытку.") }
        guard let http = response as? HTTPURLResponse else { throw CloudFailure(message: "Не получен ответ Яндекс.Диска.") }
        return (data, http.statusCode)
    }
    func decoded<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw CloudFailure(message: "Яндекс.Диск вернул неожиданный формат данных.") }
    }
    func freeBytes() async throws -> Int64 {
        let (data, code) = try await api("", query: [.init(name: "fields", value: "total_space,used_space")])
        guard code == 200 else { throw CloudHTTPError(status: code) }
        let info = try decoded(CloudDiskInfo.self, data)
        return max(0, info.total_space - info.used_space)
    }
    func ensureFolder(_ folder: String) async throws {
        let (_, code) = try await api("/resources", method: "PUT", query: [.init(name: "path", value: folder)])
        guard code == 201 || code == 409 else { throw CloudHTTPError(status: code) }
        let (data, check) = try await api("/resources", query: [.init(name: "path", value: folder), .init(name: "fields", value: "type")])
        guard check == 200 else { throw CloudHTTPError(status: check) }
        guard try decoded(CloudResource.self, data).type == "dir" else { throw CloudFailure(message: "В облаке уже есть файл с таким именем. Выберите другое имя папки.") }
    }
    func inventory(_ folder: String) async throws -> [String: CloudResource] {
        var offset = 0
        var result: [String: CloudResource] = [:]
        while true {
            let (data, code) = try await api("/resources", query: [
                .init(name: "path", value: folder), .init(name: "limit", value: "1000"),
                .init(name: "offset", value: String(offset)), .init(name: "sort", value: "name"),
                .init(name: "fields", value: "type,_embedded.total,_embedded.items.name,_embedded.items.type,_embedded.items.size,_embedded.items.sha256,_embedded.items.md5,_embedded.items.modified")])
            guard code == 200 else { throw CloudHTTPError(status: code) }
            let resource = try decoded(CloudResource.self, data)
            guard resource.type == "dir" else { throw CloudFailure(message: "Выбранный облачный ресурс не является папкой.") }
            // The documented API may omit _embedded for an empty directory.
            guard let page = resource.embedded else { break }
            for item in page.items { if let name = item.name { result[name] = item } }
            offset += page.items.count
            if page.items.isEmpty || (page.total.map { offset >= $0 } ?? false) { break }
        }
        return result
    }
    static func hash(_ url: URL, check: () throws -> Void = {}) throws -> (sha256: String, md5: String) {
        // Read directly into one reusable buffer: FileHandle/Data may leave
        // autoreleased Foundation objects alive across a long async scan.
        let fd: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY)
        }
        guard fd >= 0 else {
            throw CloudFailure(message: "Не удалось открыть файл для проверки: \(url.lastPathComponent)")
        }
        defer { _ = Darwin.close(fd) }
        let capacity = 1_048_576
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }
        var hash = SHA256()
        var md5 = Insecure.MD5()
        while true {
            try Task.checkCancellation()
            try check()
            let count = Darwin.read(fd, buffer, capacity)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw CloudFailure(message: "Не удалось прочитать файл для проверки: \(url.lastPathComponent)")
            }
            autoreleasepool {
                let bytes = UnsafeRawBufferPointer(start: buffer, count: count)
                hash.update(bufferPointer: bytes)
                md5.update(bufferPointer: bytes)
            }
        }
        return (hash.finalize().map { String(format: "%02x", $0) }.joined(), md5.finalize().map { String(format: "%02x", $0) }.joined())
    }
    private static func nameFor(_ url: URL, hash: String) -> String {
        // Stable name across restarts. Changed files get a new version, never overwrite.
        let key = SHA256.hash(data: Data((url.standardizedFileURL.path + "\n" + hash).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "<>:\"/\\|?*"))
        let base = url.deletingPathExtension().lastPathComponent.components(separatedBy: invalid).joined(separator: "_")
        var short = ""
        for char in base { if (short + String(char)).utf8.count > 150 { break }; short.append(char) }
        var ext = ""
        for char in url.pathExtension.components(separatedBy: invalid).joined(separator: "_") { if (ext + String(char)).utf8.count > 20 { break }; ext.append(char) }
        return (short.isEmpty ? "track" : short) + "__" + key + (ext.isEmpty ? "" : "." + ext)
    }
    fileprivate func prepare(xml: URL, folder: String, full: Bool,
                 onScan: @escaping @Sendable (CloudScanProgress) -> Void) async throws -> (plan: CloudPlan, cacheSaved: Bool) {
        guard Self.validateFolder(folder), Self.validToken(token) else { throw CloudFailure(message: "Укажите корректные токен и имя папки.") }
        let path = "disk:/" + folder
        _ = try await freeBytes()
        try await ensureFolder(path)
        let remote = try await inventory(path)
        var entries: [CloudEntry] = []
        var skipped: [CloudSkipped] = []
        var seen = Set<String>()
        let xmlSHA256 = try Self.stableXMLHash(xml)
        let tracks = try RekordboxParser().parse(xmlURL: xml)
        guard try Self.stableXMLHash(xml) == xmlSHA256 else {
            throw CloudFailure(message: "XML изменился при чтении. Выберите его заново.")
        }
        var cache = CloudDigestCache.load()
        var checked = 0, cached = 0, hashed = 0
        let start = ProcessInfo.processInfo.systemUptime
        var lastEmission = start
        let label = full ? "Полная проверка контрольных сумм..." : "Быстрая проверка контрольных сумм..."
        onScan(CloudScanProgress(checked: 0, total: tracks.count, cached: 0, hashed: 0, elapsed: 0, stage: label))
        for track in tracks {
            try autoreleasepool {
                try Task.checkCancellation()
                guard let url = URL(string: track.location.replacingOccurrences(of: "#", with: "%23").replacingOccurrences(of: "?", with: "%3F")), url.isFileURL,
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true, let size = values.fileSize else {
                    skipped.append(CloudSkipped(name: track.name, artist: track.artist, source: track.location, duplicate: false)); return
                }
                let source = url.standardizedFileURL
                guard seen.insert(source.path).inserted else {
                    skipped.append(CloudSkipped(name: track.name, artist: track.artist, source: source.path, duplicate: true)); return
                }
                let signature = try CloudFileSignature.read(source)
                guard signature.size == Int64(size) else { throw CloudFailure(message: "Размер файла изменился во время анализа: \(source.lastPathComponent)") }
                let record: CloudDigestRecord
                if !full, let existing = cache.records[source.path], existing.signature == signature, existing.valid {
                    record = existing
                    cached += 1
                } else {
                    let hashes = try Self.hash(source)
                    record = CloudDigestRecord(signature: signature, sha256: hashes.sha256, md5: hashes.md5)
                    hashed += 1
                }
                let entry = CloudEntry(name: track.name, artist: track.artist, source: source, remoteName: Self.nameFor(source, hash: record.sha256), sha256: record.sha256, md5: record.md5, size: signature.size, signature: signature)
                try entry.checkSource()
                cache.records[source.path] = record
                entries.append(entry)
            }
            checked += 1
            let now = ProcessInfo.processInfo.systemUptime
            if checked == tracks.count || now - lastEmission >= 0.25 {
                onScan(CloudScanProgress(checked: checked, total: tracks.count, cached: cached, hashed: hashed, elapsed: now - start, stage: label))
                lastEmission = now
            }
        }
        try Task.checkCancellation()
        let cacheSaved = autoreleasepool { cache.save() }
        onScan(CloudScanProgress(checked: checked, total: tracks.count, cached: cached, hashed: hashed, elapsed: ProcessInfo.processInfo.systemUptime - start, stage: "Сверка с облаком..."))
        let plan = try await makePlan(entries: entries, skipped: skipped, folder: path,
                                      xmlURL: xml, xmlSHA256: xmlSHA256, remote: remote)
        return (plan, cacheSaved)
    }
    private func makePlan(entries: [CloudEntry], skipped: [CloudSkipped], folder: String,
                          xmlURL: URL, xmlSHA256: String,
                          remote: [String: CloudResource]) async throws -> CloudPlan {
        var saved = Set<String>()
        for entry in entries {
            if let item = remote[entry.remoteName] {
                guard item.matches(entry) else { throw CloudFailure(message: "В облаке найден конфликтующий файл: \(entry.source.lastPathComponent). Он не будет перезаписан. Выберите новую папку или проверьте файл в облаке.") }
                saved.insert(entry.remoteName)
            }
        }
        return CloudPlan(entries: entries, skipped: skipped, folder: folder,
                         xmlURL: xmlURL, xmlSHA256: xmlSHA256,
                         saved: saved, free: try await freeBytes())
    }
    fileprivate func refresh(_ plan: CloudPlan) async throws -> CloudPlan {
        guard try Self.stableXMLHash(plan.xmlURL) == plan.xmlSHA256 else {
            throw CloudFailure(message: "Содержимое XML изменилось. Выберите его заново для анализа.")
        }
        for entry in plan.entries {
            try Task.checkCancellation()
            try autoreleasepool { try entry.checkSource() }
        }
        return try await makePlan(entries: plan.entries, skipped: plan.skipped, folder: plan.folder,
                                  xmlURL: plan.xmlURL, xmlSHA256: plan.xmlSHA256,
                                  remote: inventory(plan.folder))
    }
    private func upload(_ entry: CloudEntry, path: String, onVerification: (@Sendable () async -> Void)? = nil, diagnostic: (@Sendable (String) -> Void)? = nil, onBytes: @escaping @Sendable (Int64) -> Void) async throws {
        try entry.checkSource()
        diagnostic?("upload link request start")
        let (data, code) = try await api("/resources/upload", query: [.init(name: "path", value: path), .init(name: "overwrite", value: "false")])
        diagnostic?("upload link response HTTP \(code)")
        guard code == 200 else { throw CloudHTTPError(status: code) }
        let link = try decoded(CloudUploadLink.self, data)
        guard let url = URL(string: link.href), url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              (host == "yandex.net" || host.hasSuffix(".yandex.net") || host == "yandex.ru" || host.hasSuffix(".yandex.ru")),
              url.user == nil, url.password == nil, link.templated != true, (link.method ?? "PUT").uppercased() == "PUT" else {
            throw CloudFailure(message: "Получена неподдерживаемая ссылка загрузки.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        // U7.2 controlled experiment: change only the PUT timeout for database parts.
        if diagnostic != nil {
            request.timeoutInterval = 300
            diagnostic?("PUT request timeout configured=300 s")
        }
        let delegate = CloudUploadProgress(callback: { bytes in
            onBytes(bytes)
            if bytes >= entry.size { diagnostic?("PUT body sent (client callback), bytes=\(bytes); awaiting response") }
        })
        let response: URLResponse
        diagnostic?("PUT start, bytes=\(entry.size)")
        do { (_, response) = try await session.upload(for: request, fromFile: entry.source, delegate: delegate) }
        catch {
            if Task.isCancelled { throw CancellationError() }
            // Only log numeric error codes and a known error category, never URLs or userInfo.
            let nsError = error as NSError
            let category = nsError.domain == NSURLErrorDomain ? "NSURLErrorDomain" : "other"
            diagnostic?("PUT transport failure: domain=\(category) code=\(nsError.code)")
            throw CloudTransportFailure(error, message: "Загрузка прервалась. Проверьте соединение и продолжите копирование.")
        }
        guard let http = response as? HTTPURLResponse else { throw CloudFailure(message: "Не получен ответ загрузки.") }
        diagnostic?("PUT response HTTP \(http.statusCode)")
        guard http.statusCode == 201 || http.statusCode == 202 else { throw CloudHTTPError(status: http.statusCode) }
        if let onVerification { await onVerification() }
        // Count only after server confirms exact content, not merely a successful PUT.
        for attempt in 0..<12 {
            try Task.checkCancellation()
            diagnostic?("verification poll \(attempt + 1) start")
            let (data, status) = try await api("/resources", query: [.init(name: "path", value: path), .init(name: "fields", value: "type,size,sha256,md5")])
            diagnostic?("verification poll \(attempt + 1) HTTP \(status)")
            if status == 200 {
                let item = try decoded(CloudResource.self, data)
                if item.matches(entry) { diagnostic?("verification matched"); return }
                try checkForConflict(item, entry: entry)
            } else if status != 404 { throw CloudHTTPError(status: status) }
            if attempt < 11 { try await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        throw CloudPendingVerification()
    }
    private func checkForConflict(_ item: CloudResource, entry: CloudEntry) throws {
        if let sha = item.sha256, !sha.isEmpty {
            if sha.lowercased() != entry.sha256 || item.size != entry.size || item.type != "file" {
                throw CloudFailure(message: "Содержимое файла в облаке не совпало. Файл не засчитан и не будет перезаписан.")
            }
        } else if let md5 = item.md5, !md5.isEmpty {
            if md5.lowercased() != entry.md5 || item.size != entry.size || item.type != "file" {
                throw CloudFailure(message: "Содержимое файла в облаке не совпало. Файл не засчитан и не будет перезаписан.")
            }
        } else if item.type != "file" {
            throw CloudFailure(message: "Конфликт имени в облаке. Ресурс не будет перезаписан.")
        }
    }
    // If a PUT succeeded but its response was lost, verify the existing object
    // before acquiring a new upload link. Never overwrite an existing resource.
    private func alreadyUploaded(_ entry: CloudEntry, path: String) async throws -> Bool {
        let (data, status) = try await api("/resources", query: [.init(name: "path", value: path), .init(name: "fields", value: "type,size,sha256,md5")])
        if status == 404 { return false }
        guard status == 200 else { throw CloudHTTPError(status: status) }
        let item = try decoded(CloudResource.self, data)
        if item.matches(entry) { return true }
        try checkForConflict(item, entry: entry)
        throw CloudPendingVerification()
    }
    func retryDelay(_ error: Error, attempt: Int) -> UInt64? {
        // Maximum three attempts total; back off on temporary failures.
        guard attempt < 2 else { return nil }
        if let http = error as? CloudHTTPError {
            if http.status == 429 { return UInt64(5 * (1 << attempt)) * 1_000_000_000 }
            guard [408, 409, 423, 500, 502, 503, 504].contains(http.status) else { return nil }
        } else if let transport = error as? CloudTransportFailure {
            guard transport.retryable else { return nil }
        } else if !(error is CloudPendingVerification) { return nil }
        return UInt64(2 * (1 << attempt)) * 1_000_000_000
    }
    private func uploadWithRetry(_ entry: CloudEntry, path: String, progress: CloudParallelProgress) async throws {
        for attempt in 0..<3 {
            try Task.checkCancellation()
            try entry.checkSource()
            let id = progress.begin(entry.remoteName)
            do {
                if attempt > 0, try await alreadyUploaded(entry, path: path) { return }
                try await upload(entry, path: path) { sent in
                    progress.sent(entry.remoteName, attempt: id, bytes: sent, size: entry.size)
                }
                return
            } catch {
                progress.clearAttempt(entry.remoteName, attempt: id)
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                guard let delay = retryDelay(error, attempt: attempt) else { throw error }
                try await Task.sleep(nanoseconds: delay)
            }
        }
    }
    private func worker(_ entry: CloudEntry, folder: String, progress: CloudParallelProgress) async -> CloudWorkerResult {
        do {
            try await uploadWithRetry(entry, path: folder + "/" + entry.remoteName, progress: progress)
            return .success(entry)
        } catch {
            if Task.isCancelled || error is CancellationError { return .cancelled(entry) }
            return .failure(entry, error.localizedDescription)
        }
    }
    // MARK: - 13.6: archive the final CSV and the XML used for this scan.
    // These use the same content verification and no-overwrite upload as music.
    private static func stableXMLHash(_ url: URL) throws -> String {
        let before = try CloudFileSignature.read(url)
        let digest = try hash(url).sha256
        guard try CloudFileSignature.read(url) == before else {
            throw CloudFailure(message: "XML изменился во время проверки. Выберите его заново для анализа.")
        }
        return digest
    }

    private func metadataEntry(_ url: URL, expectedSHA256: String? = nil) throws -> CloudEntry {
        let source = url.standardizedFileURL
        let signature = try CloudFileSignature.read(source)
        let hashes = try Self.hash(source)
        if let expectedSHA256, hashes.sha256 != expectedSHA256 {
            throw CloudFailure(message: "Содержимое XML изменилось. Выберите его заново для анализа.")
        }
        let entry = CloudEntry(name: source.lastPathComponent, artist: "", source: source,
                               remoteName: Self.nameFor(source, hash: hashes.sha256),
                               sha256: hashes.sha256, md5: hashes.md5,
                               size: signature.size, signature: signature)
        try entry.checkSource()
        return entry
    }

    func archiveMetadataEntry(_ entry: CloudEntry, in folder: String,
                                      onBytes: @escaping @Sendable (Int64) -> Void = { _ in },
                                      diagnostic: (@Sendable (String) -> Void)? = nil,
                                      onVerification: @escaping @Sendable () async -> Void) async throws {
        let path = folder + "/" + entry.remoteName
        for attempt in 0..<3 {
            try Task.checkCancellation()
            try entry.checkSource()
            do {
                diagnostic?("attempt \(attempt + 1): existing object check start")
                if try await alreadyUploaded(entry, path: path) { diagnostic?("existing object matched"); onBytes(entry.size); return }
                diagnostic?("existing object absent; quota request start")
                onBytes(0)
                let available = try await freeBytes()
                diagnostic?("quota response received")
                guard available >= 1_000_000_000,
                      entry.size <= available - 1_000_000_000 else {
                    throw CloudFailure(message: "Недостаточно места для метаданных с учётом резерва 1 ГБ.")
                }
                try await upload(entry, path: path, onVerification: onVerification, diagnostic: diagnostic, onBytes: onBytes)
                return
            } catch {
                if Task.isCancelled || error is CancellationError { diagnostic?("cancelled"); throw CancellationError() }
                let code = (error as? CloudHTTPError).map { " HTTP \($0.status)" } ?? ""
                diagnostic?("attempt failed: \(String(describing: type(of: error)))" + code)
                guard let delay = retryDelay(error, attempt: attempt) else { throw error }
                diagnostic?("retry delay ns=\(delay)")
                try await Task.sleep(nanoseconds: delay)
            }
        }
    }

    // MARK: - 13.6 U7: read-only incremental snapshot of a closed Rekordbox library.
    // This is NOT an archive produced by Rekordbox's own Backup Library command.
    // Never edit the original database or present this as a tested restore.
    @MainActor static func isRekordboxRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
            let name = (app.localizedName ?? "").lowercased()
            let bundle = app.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() ?? ""
            let accepted = ["rekordbox", "rekordbox 5", "rekordbox 6", "rekordbox 7"]
            return accepted.contains(name) || accepted.contains(bundle)
        }
    }

    nonisolated struct DatabaseSlice: Codable, Sendable {
        let partSHA256: String
        let offset: Int64
        let length: Int64
    }
    nonisolated struct DatabaseFileRecord: Codable, Sendable {
        let relativePath: String
        let sizeBytes: Int64
        let sha256: String
        let slices: [DatabaseSlice]
    }
    nonisolated struct DatabasePart: Codable, Sendable {
        let sha256: String
        let sizeBytes: Int64
    }
    nonisolated struct DatabaseSnapshotManifest: Codable, Sendable {
        let schemaVersion: Int
        let format: String
        let files: [DatabaseFileRecord]
        let parts: [DatabasePart]
    }

    // Explicit allow-list: master database + its WAL (if present), playlist
    // support files, and analysis tree. No account tokens, app preferences,
    // activation files, audio collection, or other unrelated files.
    static let databaseOptionalFiles = ["master.db-wal", "smartlist.xml", "masterPlaylists6.xml", "masterPlaylists3.xml", "automixPlaylist6.xml", "automixPlaylist.xml", "networkAnalyze6.db", "networkAnalyze6.db-wal"]
    private static func databaseFiles(_ root: URL) throws -> [String: CloudFileSignature] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        func checkedDirectory(_ url: URL) throws {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isDirectory == true, values.isSymbolicLink == false else {
                throw CloudFailure(message: "Папка базы или анализа недоступна либо является ссылкой: \(url.lastPathComponent)")
            }
        }
        try checkedDirectory(root)
        let rootItems = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys), options: [])
        let names = Set(rootItems.map { $0.lastPathComponent })
        guard names.contains("master.db") else { throw CloudFailure(message: "В выбранной папке не найдена действующая база master.db.") }
        var files: [String: CloudFileSignature] = [:]
        func add(_ url: URL, relative: String) throws {
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink == false else {
                throw CloudFailure(message: "Необычный тип файла базы: \(relative). Снимок остановлен.")
            }
            files[relative] = try CloudFileSignature.read(url)
        }
        let optional = Self.databaseOptionalFiles
        try add(root.appendingPathComponent("master.db"), relative: "master.db")
        guard (files["master.db"]?.size ?? 0) > 0 else { throw CloudFailure(message: "Файл master.db пуст. Снимок не создан.") }
        for name in optional where names.contains(name) {
            try add(root.appendingPathComponent(name), relative: name)
        }
        // If the original database uses a WAL, it travels with the main file.
        // SHM is transient and will be regenerated by SQLite when needed.
        let share = root.appendingPathComponent("share", isDirectory: true)
        let pioneer = share.appendingPathComponent("PIONEER", isDirectory: true)
        let analysis = pioneer.appendingPathComponent("USBANLZ", isDirectory: true)
        try checkedDirectory(share)
        try checkedDirectory(pioneer)
        try checkedDirectory(analysis)
        func walk(_ directory: URL, relative: String) throws {
            try Task.checkCancellation()
            let children = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [])
            for child in children where child.lastPathComponent != ".DS_Store" {
                let part = relative + "/" + child.lastPathComponent
                let values = try child.resourceValues(forKeys: keys)
                guard values.isSymbolicLink == false else {
                    throw CloudFailure(message: "В папке анализа обнаружена ссылка: \(part). Снимок остановлен.")
                }
                if values.isDirectory == true { try walk(child, relative: part) }
                else { try add(child, relative: part) }
            }
        }
        try walk(analysis, relative: "share/PIONEER/USBANLZ")
        return files
    }

    // U7: immutable raw 16 MiB content-addressed parts and a complete manifest.
    // The manifest is committed last. Old manifests and parts are never deleted.
    // A restore must assemble every file from its slices, then verify its SHA-256.
    private static let databasePartLimit = 16 * 1024 * 1024
    private static func validDatabaseHash(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    // U7.4: new raw parts use the .backup extension; old .bin parts stay valid.
    // The manifest stores content hashes, not filenames. Readers must resolve both names.
    private static func databasePartName(_ hash: String) -> String { "DBPart_" + hash + ".backup" }
    private static func legacyDatabasePartName(_ hash: String) -> String { "DBPart_" + hash + ".bin" }
    static func databaseManifestHash(_ name: String) -> String? {
        guard name.hasPrefix("DBSnapshot_"), name.hasSuffix(".json") else { return nil }
        let hash = String(name.dropFirst("DBSnapshot_".count).dropLast(5))
        return validDatabaseHash(hash) ? hash : nil
    }
    private static func validDatabasePath(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && !path.contains("\\") && !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) &&
            (components.count == 1 || path.hasPrefix("share/PIONEER/USBANLZ/"))
    }
    static func verifiedDatabasePartName(_ part: DatabasePart, in resources: [String: CloudResource]) -> String? {
        // Prefer the new name, but never trust either name without size and SHA-256.
        for name in [databasePartName(part.sha256), legacyDatabasePartName(part.sha256)] {
            if let item = resources[name], item.type == "file", item.size == part.sizeBytes,
               item.sha256?.lowercased() == part.sha256 { return name }
        }
        return nil
    }
    private static func verifiedDatabasePart(_ part: DatabasePart, in resources: [String: CloudResource]) -> Bool {
        verifiedDatabasePartName(part, in: resources) != nil
    }
    func readDatabaseManifest(path: String, resource: CloudResource, hash: String) async throws -> DatabaseSnapshotManifest {
        guard resource.type == "file", let size = resource.size, size > 0, size <= 100_000_000,
              resource.sha256?.lowercased() == hash else { throw CloudFailure(message: "SHA-256 старого снимка базы не подтверждён.") }
        let (data, status) = try await api("/resources/download", query: [.init(name: "path", value: path)])
        guard status == 200 else { throw CloudHTTPError(status: status) }
        let link = try decoded(CloudUploadLink.self, data)
        guard let url = URL(string: link.href), Self.validCatalogDownloadURL(url), link.templated != true,
              (link.method ?? "GET").uppercased() == "GET" else { throw CloudFailure(message: "Некорректная ссылка скачивания снимка базы.") }
        let bytes = try await downloadCatalogBytes(url)
        guard Int64(bytes.count) == size, Self.catalogSHA(bytes) == hash else { throw CloudFailure(message: "Старый снимок базы не прошёл SHA-256.") }
        let snapshot = try JSONDecoder().decode(DatabaseSnapshotManifest.self, from: bytes)
        try Self.validateDatabaseManifest(snapshot)
        return snapshot
    }
    private static func validateDatabaseManifest(_ manifest: DatabaseSnapshotManifest) throws {
        func invalid() -> CloudFailure { CloudFailure(message: "Некорректная структура снимка базы Rekordbox.") }
        guard manifest.schemaVersion == 2, manifest.format == "RekordboxMusicBackup-Parts", !manifest.files.isEmpty else { throw invalid() }
        var parts: [String: Int64] = [:]
        for part in manifest.parts {
            guard validDatabaseHash(part.sha256), part.sizeBytes > 0, part.sizeBytes <= Int64(databasePartLimit), parts[part.sha256] == nil else { throw invalid() }
            parts[part.sha256] = part.sizeBytes
        }
        var paths = Set<String>()
        var used = Set<String>()
        for file in manifest.files {
            guard validDatabasePath(file.relativePath), validDatabaseHash(file.sha256), file.sizeBytes >= 0,
                  paths.insert(file.relativePath).inserted else { throw invalid() }
            var sum: Int64 = 0
            for slice in file.slices {
                guard let size = parts[slice.partSHA256], slice.offset >= 0, slice.length > 0,
                      slice.length <= size, slice.offset <= size - slice.length,
                      sum <= file.sizeBytes, slice.length <= file.sizeBytes - sum else { throw invalid() }
                sum += slice.length; used.insert(slice.partSHA256)
            }
            guard sum == file.sizeBytes else { throw invalid() }
        }
        guard paths.contains("master.db"), used == Set(parts.keys), manifest.files.contains(where: { $0.relativePath == "master.db" && $0.sizeBytes > 0 }) else { throw invalid() }
    }
    private func requireDatabaseResource(path: String, size: Int64, hash: String) async throws {
        for attempt in 0..<12 {
            try Task.checkCancellation()
            let (data, status) = try await api("/resources", query: [.init(name: "path", value: path), .init(name: "fields", value: "type,size,sha256")])
            if status == 200 {
                let item = try decoded(CloudResource.self, data)
                if item.type == "file", item.size == size, item.sha256?.lowercased() == hash { return }
                if item.type != "file" || (item.sha256 != nil && item.sha256?.lowercased() != hash) {
                    throw CloudFailure(message: "Конфликт SHA-256 в облаке: " + URL(fileURLWithPath: path).lastPathComponent)
                }
            } else if status != 404 { throw CloudHTTPError(status: status) }
            if attempt < 11 { try await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        throw CloudFailure(message: "Яндекс.Диск не подтвердил SHA-256 и размер части или снимка базы.")
    }
    private func sendDatabaseParts(_ entries: [CloudEntry], folder: String,
                                   onProgress: @escaping @Sendable (CloudMetadataProgress) async -> Void) async throws {
        guard !entries.isEmpty else { return }
        let log = try DatabaseDiagnosticLog()
        log.record("start parts=\(entries.count) bytes=\(entries.reduce(Int64(0)) { $0 + $1.size })")
        let counter = DatabaseTransferCounter(sizes: Dictionary(uniqueKeysWithValues: entries.map { ($0.remoteName, $0.size) }))
        let publish: @Sendable () async -> Void = {
            let stats = counter.sample()
            let ratio = stats.total > 0 ? Double(stats.sent) / Double(stats.total) : 0
            let text = String(format: "База: передано %.1f%%; проверено частей %d/%d", 100 * ratio, stats.confirmed, stats.count)
            await onProgress(CloudMetadataProgress(fraction: 0.79 + 0.08 * ratio, verified: 3, stage: text, transfer: stats))
        }
        await publish()
        let ticker = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
                guard !Task.isCancelled else { break }
                await publish()
            }
        }
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                var next = 0
                func enqueue(_ entry: CloudEntry, index: Int) {
                    group.addTask {
                        try Task.checkCancellation()
                        let trace: @Sendable (String) -> Void = { message in log.record("part \(index): " + message) }
                        try await self.archiveMetadataEntry(entry, in: folder, onBytes: { bytes in
                            counter.update(entry.remoteName, bytes)
                        }, diagnostic: trace, onVerification: {})
                        trace("strict SHA-256 check start")
                        try await self.requireDatabaseResource(path: folder + "/" + entry.remoteName, size: entry.size, hash: entry.sha256)
                        trace("strict SHA-256 confirmed")
                        counter.finish(entry.remoteName)
                    }
                }
                while next < min(4, entries.count) { enqueue(entries[next], index: next + 1); next += 1 }
                while try await group.next() != nil {
                    try Task.checkCancellation()
                    if next < entries.count { enqueue(entries[next], index: next + 1); next += 1 }
                }
            }
        } catch {
            ticker.cancel(); await ticker.value
            log.record(Task.isCancelled || error is CancellationError ? "run cancelled" : "run failed: " + String(describing: type(of: error)))
            throw error
        }
        ticker.cancel(); await ticker.value
        log.record("all uploaded parts verified")
        await publish()
    }
    private func saveRekordboxDatabase(root: URL, cloudRoot: String,
                         onProgress: @escaping @Sendable (CloudMetadataProgress) async -> Void) async throws -> String {
        guard !(await Self.isRekordboxRunning()) else { throw CloudFailure(message: "Rekordbox открыт. Закройте его через ⌘Q.") }
        let access = root.startAccessingSecurityScopedResource()
        defer { if access { root.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let source = root.standardizedFileURL
        let folder = cloudRoot + "/Rekordbox Database"
        let partsFolder = folder + "/Parts"
        let snapshotsFolder = folder + "/Snapshots"
        await onProgress(CloudMetadataProgress(fraction: 0.68, verified: 3, stage: "База: чтение облачных снимков..."))
        try await ensureFolder(folder)
        try await ensureFolder(partsFolder)
        try await ensureFolder(snapshotsFolder)
        let remoteParts = try await inventory(partsFolder)
        let snapshots = try await inventory(snapshotsFolder)
        let candidates = snapshots.keys.filter { Self.databaseManifestHash($0) != nil }.sorted {
            let a = snapshots[$0]?.modified ?? "", b = snapshots[$1]?.modified ?? ""
            return a == b ? $0 > $1 : a > b
        }
        var previousFiles: [String: DatabaseFileRecord] = [:]
        var previousParts: [String: DatabasePart] = [:]
        if let latest = candidates.first, let item = snapshots[latest], let hash = Self.databaseManifestHash(latest) {
            let previous = try await readDatabaseManifest(path: snapshotsFolder + "/" + latest, resource: item, hash: hash)
            previousFiles = Dictionary(uniqueKeysWithValues: previous.files.map { ($0.relativePath, $0) })
            previousParts = Dictionary(uniqueKeysWithValues: previous.parts.map { ($0.sha256, $0) })
        }
        guard !(await Self.isRekordboxRunning()) else { throw CloudFailure(message: "Закройте Rekordbox перед проверкой базы.") }
        let before = try Self.databaseFiles(source)
        let sorted = before.keys.sorted()
        var records: [DatabaseFileRecord] = []
        var needed: [(path: String, size: Int64, hash: String)] = []
        var partMap: [String: DatabasePart] = [:]
        for (index, relative) in sorted.enumerated() {
            try Task.checkCancellation()
            if index % 128 == 0 {
                guard !(await Self.isRekordboxRunning()) else { throw CloudFailure(message: "Rekordbox открыт во время проверки базы.") }
                await onProgress(CloudMetadataProgress(fraction: 0.69 + 0.06 * Double(index) / Double(max(1, sorted.count)), verified: 3, stage: "База: проверено \(index)/\(sorted.count) файлов..."))
            }
            guard Self.validDatabasePath(relative), let signature = before[relative] else { throw CloudFailure(message: "Некорректный путь базы.") }
            let url = source.appendingPathComponent(relative)
            guard try CloudFileSignature.read(url) == signature else { throw CloudFailure(message: "Файл базы изменился: \(relative)") }
            let hash = try Self.hash(url).sha256
            guard try CloudFileSignature.read(url) == signature else { throw CloudFailure(message: "Файл базы изменился: \(relative)") }
            if let old = previousFiles[relative], old.sha256 == hash, old.sizeBytes == signature.size,
               old.slices.allSatisfy({ slice in
                   guard let part = previousParts[slice.partSHA256] else { return false }
                   return Self.verifiedDatabasePart(part, in: remoteParts)
               }) {
                records.append(old)
                for slice in old.slices { partMap[slice.partSHA256] = previousParts[slice.partSHA256] }
            } else { needed.append((relative, signature.size, hash)) }
        }
        let newBytes = needed.reduce(Int64(0)) { $0 + $1.size }
        let attrs = try fm.attributesOfFileSystem(forPath: fm.temporaryDirectory.path)
        guard let free = (attrs[.systemFreeSize] as? NSNumber)?.int64Value, free >= 100_000_000,
              newBytes <= free - 100_000_000 else { throw CloudFailure(message: "Недостаточно места на Mac для новых частей базы.") }
        let temp = fm.temporaryDirectory.appendingPathComponent("RekordboxDBParts-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        // Bounded raw packs: a file may span multiple parts; several small files share a part.
        // Store pending slices by part index until that part has its content hash.
        var buffer = Data(); buffer.reserveCapacity(Self.databasePartLimit)
        var hashes: [String] = []
        var staged: [String: CloudEntry] = [:]
        var pending: [(path: String, size: Int64, hash: String, slices: [(index: Int, offset: Int64, length: Int64)])] = []
        func flush() throws {
            guard !buffer.isEmpty else { return }
            try Task.checkCancellation()
            let hash = Self.catalogSHA(buffer)
            let part = DatabasePart(sha256: hash, sizeBytes: Int64(buffer.count))
            let name = Self.databasePartName(hash)
            partMap[hash] = part
            if !Self.verifiedDatabasePart(part, in: remoteParts), staged[hash] == nil {
                let url = temp.appendingPathComponent(name)
                try buffer.write(to: url, options: .atomic)
                let entry = try metadataEntry(url, expectedSHA256: hash)
                staged[hash] = CloudEntry(name: name, artist: "", source: url, remoteName: name, sha256: hash, md5: entry.md5, size: entry.size, signature: entry.signature)
            }
            hashes.append(hash)
            buffer.removeAll(keepingCapacity: true)
        }
        for (index, file) in needed.enumerated() {
            try Task.checkCancellation()
            if index % 128 == 0 {
                guard !(await Self.isRekordboxRunning()) else { throw CloudFailure(message: "Rekordbox открыт во время подготовки частей.") }
                await onProgress(CloudMetadataProgress(fraction: 0.75 + 0.04 * Double(index) / Double(max(1, needed.count)), verified: 3, stage: "База: подготовка изменений \(index)/\(needed.count)..."))
            }
            let url = source.appendingPathComponent(file.path)
            guard let signature = before[file.path], try CloudFileSignature.read(url) == signature else { throw CloudFailure(message: "Файл базы изменился: \(file.path)") }
            let handle = try FileHandle(forReadingFrom: url)
            var digest = SHA256()
            var read: Int64 = 0
            var slices: [(index: Int, offset: Int64, length: Int64)] = []
            do {
                while read < file.size {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        let amount = Int(min(Int64(Self.databasePartLimit - buffer.count), file.size - read))
                        guard let data = try handle.read(upToCount: amount), !data.isEmpty else { throw CloudFailure(message: "Файл базы прочитан не полностью: \(file.path)") }
                        let offset = Int64(buffer.count)
                        digest.update(data: data)
                        buffer.append(data)
                        slices.append((hashes.count, offset, Int64(data.count)))
                        read += Int64(data.count)
                        if buffer.count == Self.databasePartLimit { try flush() }
                    }
                }
                try handle.close()
            } catch { try? handle.close(); throw error }
            guard read == file.size, digest.finalize().map({ String(format: "%02x", $0) }).joined() == file.hash,
                  try CloudFileSignature.read(url) == signature else { throw CloudFailure(message: "SHA-256 исходного файла базы изменился: \(file.path)") }
            pending.append((file.path, file.size, file.hash, slices))
        }
        try flush()
        for file in pending {
            records.append(DatabaseFileRecord(relativePath: file.path, sizeBytes: file.size, sha256: file.hash,
                slices: file.slices.map { DatabaseSlice(partSHA256: hashes[$0.index], offset: $0.offset, length: $0.length) }))
        }
        guard !(await Self.isRekordboxRunning()), try Self.databaseFiles(source) == before else { throw CloudFailure(message: "База изменилась во время создания снимка. Повторите с закрытым Rekordbox.") }
        let manifest = DatabaseSnapshotManifest(schemaVersion: 2, format: "RekordboxMusicBackup-Parts",
            files: records.sorted { $0.relativePath < $1.relativePath }, parts: partMap.values.sorted { $0.sha256 < $1.sha256 })
        try Self.validateDatabaseManifest(manifest)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let manifestBytes = try encoder.encode(manifest)
        guard manifestBytes.count <= 100_000_000 else { throw CloudFailure(message: "Снимок базы слишком велик для текущего формата.") }
        let manifestHash = Self.catalogSHA(manifestBytes)
        let name = "DBSnapshot_" + manifestHash + ".json"
        let uploads = staged.values.sorted { $0.remoteName < $1.remoteName }
        let required = uploads.reduce(Int64(manifestBytes.count)) { $0 + $1.size }
        let cloudFree = try await freeBytes()
        guard cloudFree >= 1_000_000_000, required <= cloudFree - 1_000_000_000 else { throw CloudFailure(message: "Недостаточно места в облаке для частей базы (резерв 1 ГБ).") }
        await onProgress(CloudMetadataProgress(fraction: 0.79, verified: 3, stage: "База: изменено \(needed.count) из \(sorted.count) файлов; частей к отправке: \(uploads.count)"))
        try await sendDatabaseParts(uploads, folder: partsFolder, onProgress: onProgress)
        try Task.checkCancellation()
        await onProgress(CloudMetadataProgress(fraction: 0.88, verified: 3, stage: "База: проверка наличия и SHA-256 всех частей..."))
        let confirmed = try await inventory(partsFolder)
        for part in manifest.parts {
            try Task.checkCancellation()
            if !Self.verifiedDatabasePart(part, in: confirmed) {
                // A listing may lag; recheck the previously verified name directly.
                // For newly uploaded parts this is always the .backup name.
                let expectedName = Self.verifiedDatabasePartName(part, in: remoteParts) ?? Self.databasePartName(part.sha256)
                try await requireDatabaseResource(path: partsFolder + "/" + expectedName, size: part.sizeBytes, hash: part.sha256)
            }
        }
        // The manifest references only verified parts; it is the commit point.
        let url = temp.appendingPathComponent(name)
        try manifestBytes.write(to: url, options: .atomic)
        let file = try metadataEntry(url, expectedSHA256: manifestHash)
        let entry = CloudEntry(name: name, artist: "", source: url, remoteName: name, sha256: file.sha256, md5: file.md5, size: file.size, signature: file.signature)
        await onProgress(CloudMetadataProgress(fraction: 0.885, verified: 3, stage: "База: сохранение полного списка файлов..."))
        try await archiveMetadataEntry(entry, in: snapshotsFolder) {}
        try await requireDatabaseResource(path: snapshotsFolder + "/" + name, size: entry.size, hash: entry.sha256)
        await onProgress(CloudMetadataProgress(fraction: 0.89, verified: 4, stage: uploads.isEmpty ? "База уже сохранена; все части проверены" : "Снимок базы и все части сохранены и проверены"))
        return name
    }

    fileprivate func saveMetadata(plan: CloudPlan, reportURL: URL, databaseRoot: URL,
                      onProgress: @escaping @Sendable (CloudMetadataProgress) async -> Void) async throws -> CloudReportRetention {
        let earlyProgress: @Sendable (CloudMetadataProgress) async -> Void = { update in
            await onProgress(CloudMetadataProgress(fraction: update.fraction * 0.75, verified: update.verified, stage: update.stage))
        }
        let xml = try metadataEntry(plan.xmlURL, expectedSHA256: plan.xmlSHA256)
        let csv = try metadataEntry(reportURL)
        let xmlFolder = plan.folder + "/XML Backup"
        let csvFolder = plan.folder + "/CSV Reports"
        await earlyProgress(CloudMetadataProgress(fraction: 0.10, verified: 0, stage: "Подготовка папок в облаке..."))
        try await ensureFolder(xmlFolder)
        try await ensureFolder(csvFolder)
        await earlyProgress(CloudMetadataProgress(fraction: 0.20, verified: 0, stage: "Сохранение CSV..."))
        try await archiveMetadataEntry(csv, in: csvFolder) {
            await earlyProgress(CloudMetadataProgress(fraction: 0.40, verified: 0, stage: "Проверка контрольной суммы CSV..."))
        }
        try csv.checkSource()
        await earlyProgress(CloudMetadataProgress(fraction: 0.50, verified: 1, stage: "Сохранение XML..."))
        try await archiveMetadataEntry(xml, in: xmlFolder) {
            await earlyProgress(CloudMetadataProgress(fraction: 0.70, verified: 1, stage: "Проверка контрольной суммы XML..."))
        }
        try xml.checkSource()
        try csv.checkSource()
        await earlyProgress(CloudMetadataProgress(fraction: 0.80, verified: 2, stage: "Обновление накопительного каталога..."))
        let catalog = try await saveMusicCatalog(plan: plan, onProgress: earlyProgress)
        // Save the database before deleting any old local reports.
        let databaseName = try await saveRekordboxDatabase(root: databaseRoot, cloudRoot: plan.folder, onProgress: onProgress)
        await onProgress(CloudMetadataProgress(fraction: 0.90, verified: 4, stage: "Проверка старых локальных CSV..."))
        try Task.checkCancellation()
        var retention = await retainRecentCloudReports(current: reportURL, folder: csvFolder, onProgress: { update in
            await onProgress(CloudMetadataProgress(fraction: update.fraction, verified: 4, stage: update.stage))
        })
        try Task.checkCancellation()
        retention.catalogTotal = catalog.total
        retention.catalogAdded = catalog.added
        retention.databaseArchive = databaseName
        return retention
    }

    // MARK: - 13.6 U4: append-only, cumulative catalog snapshots.
    // Cloud copies are authoritative. Re-read all snapshots so concurrent or
    // older backups can never be silently discarded. Never overwrite/delete them.
    private static func catalogSHA(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private static func catalogFileName(_ hash: String) -> String {
        "MusicCatalog_" + hash + ".json"
    }
    static func catalogHashFromName(_ name: String) -> String? {
        guard name.hasPrefix("MusicCatalog_"), name.hasSuffix(".json") else { return nil }
        let hash = String(name.dropFirst("MusicCatalog_".count).dropLast(5))
        guard hash.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return hash
    }
    // Signed catalog downloads may redirect to another Yandex storage host.
    // The session still blocks automatic redirects for API calls and uploads.
    // Follow only validated HTTPS GET redirects explicitly, without OAuth or cookies.
    static func validCatalogDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return host == "yandex.net" || host.hasSuffix(".yandex.net") ||
               host == "yandex.ru" || host.hasSuffix(".yandex.ru")
    }
    private func downloadCatalogBytes(_ initialURL: URL) async throws -> Data {
        var url = initialURL
        var visited = Set<URL>()
        for hop in 0...5 {
            try Task.checkCancellation()
            guard Self.validCatalogDownloadURL(url), visited.insert(url).inserted else {
                throw CloudFailure(message: "Небезопасное или циклическое перенаправление при скачивании каталога.")
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpMethod = "GET"
            request.httpShouldHandleCookies = false
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let (bytes, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw CloudFailure(message: "Не получен HTTP-ответ при скачивании каталога.")
            }
            if http.statusCode == 200 { return bytes }
            if [301, 302, 303, 307, 308].contains(http.statusCode) {
                guard hop < 5, let location = http.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: location, relativeTo: url)?.absoluteURL,
                      Self.validCatalogDownloadURL(next) else {
                    throw CloudFailure(message: "Не удалось безопасно выполнить перенаправление скачивания каталога (HTTP \(http.statusCode)).")
                }
                url = next
                continue
            }
            throw CloudFailure(message: "Скачивание старого каталога: HTTP \(http.statusCode).")
        }
        throw CloudFailure(message: "Превышено число перенаправлений скачивания каталога.")
    }
    func readMusicCatalog(path: String, resource: CloudResource, hash: String,
                                  root: String) async throws -> MusicCatalogSnapshot {
        guard resource.type == "file", let size = resource.size, size >= 0,
              size <= 100_000_000, resource.sha256?.lowercased() == hash else {
            throw CloudFailure(message: "Контрольная сумма старого каталога не подтверждена.")
        }
        let (data, status) = try await api("/resources/download", query: [.init(name: "path", value: path)])
        guard status == 200 else { throw CloudHTTPError(status: status) }
        let link = try decoded(CloudUploadLink.self, data)
        guard let url = URL(string: link.href), Self.validCatalogDownloadURL(url),
              link.templated != true, (link.method ?? "GET").uppercased() == "GET" else {
            throw CloudFailure(message: "Получена неподдерживаемая ссылка скачивания каталога.")
        }
        let bytes = try await downloadCatalogBytes(url)
        guard Int64(bytes.count) == size else {
            throw CloudFailure(message: "Размер старого каталога не совпадает: получено \(bytes.count), ожидалось \(size) байт.")
        }
        guard Self.catalogSHA(bytes) == hash else {
            throw CloudFailure(message: "Содержимое старого каталога не прошло проверку SHA-256.")
        }
        let snapshot = try JSONDecoder().decode(MusicCatalogSnapshot.self, from: bytes)
        guard snapshot.schemaVersion == 1, snapshot.records.allSatisfy({ record in
            let prefix = root + "/"
            guard record.cloudPath.hasPrefix(prefix) else { return false }
            let name = String(record.cloudPath.dropFirst(prefix.count))
            return !name.isEmpty && name != "." && name != ".." && !name.contains("/") &&
                record.sha256.count == 64 && record.sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
                record.sizeBytes >= 0 && !record.originalPath.isEmpty
        }) else { throw CloudFailure(message: "Неизвестный формат или путь в старом каталоге.") }
        return snapshot
    }
    private func saveMusicCatalog(plan: CloudPlan,
                                  onProgress: @escaping @Sendable (CloudMetadataProgress) async -> Void) async throws -> (total: Int, added: Int) {
        let folder = plan.folder + "/Music Catalog"
        try await ensureFolder(folder)
        let resources = try await inventory(folder)
        // Keep any other user files in the folder untouched. Reject malformed
        // managed snapshot names instead of silently ignoring possible history.
        let names = resources.keys.filter { $0.hasPrefix("MusicCatalog_") && $0.hasSuffix(".json") }.sorted()
        var previous: [MusicCatalogRecord] = []
        for (index, name) in names.enumerated() {
            try Task.checkCancellation()
            guard let hash = Self.catalogHashFromName(name), let resource = resources[name] else {
                throw CloudFailure(message: "Некорректное имя старого каталога: \(name)")
            }
            await onProgress(CloudMetadataProgress(fraction: 0.80 + 0.04 * Double(index) / Double(max(1, names.count)), verified: 2, stage: "Чтение каталога: \(index + 1)/\(names.count)"))
            let snapshot = try await readMusicCatalog(path: folder + "/" + name, resource: resource, hash: hash, root: plan.folder)
            previous = try MusicCatalogSnapshot.merged(previous, snapshot.records)
        }
        // Reconfirm the music inventory without re-uploading audio or hashing it again.
        let music = try await inventory(plan.folder)
        var current: [MusicCatalogRecord] = []
        for entry in plan.entries where plan.saved.contains(entry.remoteName) {
            try Task.checkCancellation()
            guard let item = music[entry.remoteName], item.type == "file", item.size == entry.size,
                  item.sha256?.lowercased() == entry.sha256 else {
                throw CloudFailure(message: "Не подтверждён SHA-256 трека для каталога: \(entry.source.lastPathComponent)")
            }
            current.append(MusicCatalogRecord(title: entry.name, artist: entry.artist,
                originalFileName: entry.source.lastPathComponent, originalPath: entry.source.path,
                cloudPath: plan.folder + "/" + entry.remoteName, sha256: entry.sha256, sizeBytes: entry.size))
        }
        let combined = try MusicCatalogSnapshot.merged(previous, current)
        let added = combined.count - previous.count
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let bytes = try encoder.encode(MusicCatalogSnapshot(schemaVersion: 1, records: combined))
        let hash = Self.catalogSHA(bytes)
        let name = Self.catalogFileName(hash)
        if resources[name] != nil { return (combined.count, added) }
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("RekordboxCatalog-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        let url = temp.appendingPathComponent(name)
        try bytes.write(to: url, options: .atomic)
        let file = try metadataEntry(url)
        guard file.sha256 == hash else { throw CloudFailure(message: "Локальный каталог изменился перед загрузкой.") }
        let entry = CloudEntry(name: name, artist: "", source: file.source, remoteName: name,
            sha256: file.sha256, md5: file.md5, size: file.size, signature: file.signature)
        await onProgress(CloudMetadataProgress(fraction: 0.85, verified: 2, stage: "Сохранение каталога: \(combined.count) записей..."))
        try await archiveMetadataEntry(entry, in: folder) {
            await onProgress(CloudMetadataProgress(fraction: 0.88, verified: 2, stage: "Проверка SHA-256 каталога..."))
        }
        let (check, code) = try await api("/resources", query: [.init(name: "path", value: folder + "/" + name), .init(name: "fields", value: "type,size,sha256")])
        guard code == 200 else { throw CloudHTTPError(status: code) }
        let remote = try decoded(CloudResource.self, check)
        guard remote.type == "file", remote.size == entry.size, remote.sha256?.lowercased() == hash else {
            throw CloudFailure(message: "SHA-256 нового каталога не подтверждён.")
        }
        return (combined.count, added)
    }

    private static func cloudReportDirectory() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("Rekordbox Music Backup/Cloud Reports", isDirectory: true)
    }

    // Only the program's legacy or dated UUID report names are eligible.
    private static func isManagedReport(_ name: String) -> Bool {
        guard name.hasPrefix("Cloud_"), name.hasSuffix(".csv") else { return false }
        let stem = String(name.dropFirst(6).dropLast(4))
        if UUID(uuidString: stem) != nil { return true }
        guard stem.count == 56 else { return false }
        let date = String(stem.prefix(19))
        guard date.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil,
              stem.dropFirst(19).first == "_" else { return false }
        return UUID(uuidString: String(stem.suffix(36))) != nil
    }

    private static func reportFileName(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "Cloud_\(formatter.string(from: now))_\(UUID().uuidString).csv"
    }

    // Update 3: archive all previous managed reports to the selected cloud
    // folder before removing any local files. Never overwrite remote objects.
    private func retainRecentCloudReports(current: URL, folder: String,
                                          onProgress: @escaping @Sendable (CloudMetadataProgress) async -> Void) async -> CloudReportRetention {
        var result = CloudReportRetention()
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey]
        do {
            let directory = try Self.cloudReportDirectory().standardizedFileURL
            let protected = current.standardizedFileURL
            guard protected.deletingLastPathComponent() == directory else {
                throw CloudFailure(message: "Текущий отчёт находится вне папки Cloud Reports.")
            }
            let dirInfo = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard dirInfo.isDirectory == true, dirInfo.isSymbolicLink == false else {
                throw CloudFailure(message: "Папка отчётов не является обычной локальной папкой.")
            }
            let urls = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            var reports: [(url: URL, date: Date)] = []
            for url in urls where Self.isManagedReport(url.lastPathComponent) {
                let info = try url.resourceValues(forKeys: keys)
                guard info.isRegularFile == true, info.isSymbolicLink == false else { continue }
                let date = info.creationDate ?? info.contentModificationDate ?? .distantFuture
                reports.append((url.standardizedFileURL, date))
            }
            reports.sort { $0.date == $1.date ? $0.url.lastPathComponent > $1.url.lastPathComponent : $0.date > $1.date }
            result.retained = reports.count
            guard reports.contains(where: { $0.url == protected }) else {
                throw CloudFailure(message: "Текущий отчёт не найден среди файлов программы.")
            }

            // Phase 1: even reports that will be kept locally are archived.
            // No deletion is possible until EVERY previous report is verified.
            let previous = reports.filter { $0.url != protected }
            var confirmed: [URL: CloudEntry] = [:]
            for (index, report) in previous.enumerated() {
                try Task.checkCancellation()
                let fraction = 0.90 + 0.08 * Double(index) / Double(max(1, previous.count))
                let label = "Архив старых CSV: \(index + 1)/\(previous.count)"
                await onProgress(CloudMetadataProgress(fraction: fraction, verified: 3, stage: label + " — сохранение..."))
                let fresh = try report.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard fresh.isRegularFile == true, fresh.isSymbolicLink == false else {
                    throw CloudFailure(message: "Один из старых отчётов изменился.")
                }
                let entry = try metadataEntry(report.url)
                try await archiveMetadataEntry(entry, in: folder) {
                    await onProgress(CloudMetadataProgress(fraction: fraction, verified: 3, stage: label + " — проверка..."))
                }
                let path = folder + "/" + entry.remoteName
                let (data, status) = try await api("/resources", query: [.init(name: "path", value: path), .init(name: "fields", value: "type,size,sha256")])
                guard status == 200 else { throw CloudHTTPError(status: status) }
                let remote = try decoded(CloudResource.self, data)
                // For local cleanup, MD5 alone is deliberately insufficient.
                guard remote.type == "file", remote.size == entry.size,
                      remote.sha256?.lowercased() == entry.sha256 else {
                    throw CloudFailure(message: "SHA-256 или размер старого CSV не подтверждён: \(report.url.lastPathComponent)")
                }
                try entry.checkSource()
                confirmed[report.url] = entry
                result.verified += 1
                let completed = 0.90 + 0.08 * Double(index + 1) / Double(max(1, previous.count))
                await onProgress(CloudMetadataProgress(fraction: completed, verified: 3, stage: "Старых CSV проверено: \(index + 1)/\(previous.count)"))
            }

            // Phase 2: protect the latest three, the current report, and reports
            // with unknown dates. Recheck all candidates before any deletion.
            let candidates = reports.dropFirst(3).filter { $0.url != protected && $0.date != .distantFuture }
            await onProgress(CloudMetadataProgress(fraction: 0.99, verified: 3, stage: "Очистка проверенных локальных CSV..."))
            for report in candidates {
                guard let entry = confirmed[report.url] else { throw CloudFailure(message: "Нет подтверждённой облачной копии отчёта.") }
                let fresh = try report.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard fresh.isRegularFile == true, fresh.isSymbolicLink == false else {
                    throw CloudFailure(message: "Локальный отчёт изменился перед очисткой.")
                }
                try entry.checkSource()
            }
            try Task.checkCancellation()
            for report in candidates {
                guard let entry = confirmed[report.url] else { throw CloudFailure(message: "Нет подтверждённой облачной копии отчёта.") }
                let fresh = try report.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard fresh.isRegularFile == true, fresh.isSymbolicLink == false else {
                    throw CloudFailure(message: "Локальный отчёт изменился перед удалением.")
                }
                try entry.checkSource()
                try Task.checkCancellation()
                try fm.removeItem(at: report.url)
                result.removed += 1
                result.retained -= 1
            }
        } catch {
            // Any upload or verification failure occurs before local deletion.
            // A deletion failure leaves all remaining local reports untouched.
            result.failed = true
            result.failureReason = error.localizedDescription
        }
        return result
    }

    private func writeReport(_ results: [CopyResult], to reportURL: URL) throws {
        func csv(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let report = "\u{FEFF}Название,Исполнитель,Исходный путь,Путь в облаке,Статус\n" + results.map { [csv($0.name), csv($0.artist), csv($0.source), csv($0.destination), csv($0.status)].joined(separator: ",") }.joined(separator: "\n")
        try report.write(to: reportURL, atomically: true, encoding: .utf8)
    }

    // Cancelled workers may have finished the PUT before cancellation reached
    // their verification request. Rebuild the report from the fresh inventory.
    fileprivate func reconcile(_ previous: BackupSummary, with plan: CloudPlan) throws -> BackupSummary {
        var byDestination: [String: CopyResult] = [:]
        for item in previous.results where !item.destination.isEmpty {
            byDestination[item.destination] = item
        }
        var results = plan.skipped.map { CopyResult(name: $0.name, artist: $0.artist, source: $0.source, destination: "", status: $0.duplicate ? "Повторный источник" : "Файл не найден") }
        var failed = 0
        for entry in plan.entries {
            let path = plan.folder + "/" + entry.remoteName
            let old = byDestination[path]
            if plan.saved.contains(entry.remoteName) {
                let status = old.map { $0.status.hasPrefix("Ошибка:") ? "Проверен в облаке после остановки" : $0.status } ?? "Проверен в облаке после остановки"
                results.append(CopyResult(name: entry.name, artist: entry.artist, source: entry.source.path, destination: path, status: status))
            } else if let old, old.status.hasPrefix("Ошибка:") {
                results.append(old)
                failed += 1
            }
        }
        try writeReport(results, to: previous.reportURL)
        return BackupSummary(totalCount: plan.total, copiedCount: plan.saved.count,
            missingCount: plan.skipped.filter { !$0.duplicate }.count, failedCount: failed,
            duplicateCount: plan.skipped.filter { $0.duplicate }.count,
            reportURL: previous.reportURL, results: results)
    }

    fileprivate func run(plan original: CloudPlan, onProgress: @escaping @Sendable (BackupEngine.BackupProgress, CloudStorageProgress) -> Void) async throws -> BackupSummary {
        let plan = try await refresh(original)
        guard plan.remaining + 1_000_000_000 <= plan.free else { throw CloudFailure(message: "Недостаточно места в облаке с учётом резерва 1 ГБ.") }
        var results = plan.skipped.map { CopyResult(name: $0.name, artist: $0.artist, source: $0.source, destination: "", status: $0.duplicate ? "Повторный источник" : "Файл не найден") }
        var copied = 0, failed = 0
        let progress = CloudParallelProgress(plan: plan, callback: onProgress)
        for entry in plan.entries where plan.saved.contains(entry.remoteName) {
            copied += 1
            results.append(CopyResult(name: entry.name, artist: entry.artist, source: entry.source.path, destination: plan.folder + "/" + entry.remoteName, status: "Проверен в облаке ранее"))
        }
        progress.emit()
        let pending = plan.entries.filter { !plan.saved.contains($0.remoteName) }
        let parallelLimit = 4
        await withTaskGroup(of: CloudWorkerResult.self) { group in
            var next = 0
            var stop = false
            // Start at most four workers. Each completed worker frees a slot.
            while next < min(parallelLimit, pending.count), !Task.isCancelled {
                let entry = pending[next]
                next += 1
                group.addTask { [self] in await worker(entry, folder: plan.folder, progress: progress) }
            }
            while let outcome = await group.next() {
                switch outcome {
                case .success(let entry):
                    copied += 1
                    results.append(CopyResult(name: entry.name, artist: entry.artist, source: entry.source.path, destination: plan.folder + "/" + entry.remoteName, status: "Загружен, контрольная сумма проверена"))
                    progress.finish(entry, success: true)
                case .failure(let entry, let message):
                    failed += 1
                    results.append(CopyResult(name: entry.name, artist: entry.artist, source: entry.source.path, destination: plan.folder + "/" + entry.remoteName, status: "Ошибка: " + message))
                    progress.finish(entry, success: false, failure: true)
                    // Stop the whole batch on an unrecoverable error.
                    stop = true
                    group.cancelAll()
                case .cancelled(let entry):
                    progress.finish(entry, success: false)
                    stop = true
                    group.cancelAll()
                }
                if Task.isCancelled { stop = true; group.cancelAll() }
                if !stop, next < pending.count {
                    let entry = pending[next]
                    next += 1
                    group.addTask { [self] in await worker(entry, folder: plan.folder, progress: progress) }
                }
            }
        }
        progress.emit()
        let reportDir = try Self.cloudReportDirectory()
        try FileManager.default.createDirectory(at: reportDir, withIntermediateDirectories: true)
        let reportURL = reportDir.appendingPathComponent(Self.reportFileName())
        try writeReport(results, to: reportURL)
        return BackupSummary(totalCount: plan.total, copiedCount: copied, missingCount: plan.skipped.filter { !$0.duplicate }.count, failedCount: failed, duplicateCount: plan.skipped.filter { $0.duplicate }.count, reportURL: reportURL, results: results)
    }
}
