import SwiftUI

@main
struct SystemDataManagerApp: App {
    var body: some Scene {
        // Janela única: evita duas limpezas em simultâneo.
        Window("SystemDataManager", id: "main") {
            ContentView()
        }
        .windowResizability(.contentSize)
    }
}

// MARK: - Modelo

struct DiskStatus {
    let free: Int64
    let total: Int64

    static func current() -> DiskStatus? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ]), let total = values.volumeTotalCapacity, total > 0 else {
            return nil
        }
        // "ImportantUsage" inclui o espaço que o macOS pode recuperar, tal como o Finder;
        // devolve 0 em volumes que não o suportam.
        let important = values.volumeAvailableCapacityForImportantUsage ?? 0
        let free = important > 0 ? important : Int64(values.volumeAvailableCapacity ?? 0)
        return DiskStatus(free: min(free, Int64(total)), total: Int64(total))
    }
}

@MainActor
final class CleanerModel: ObservableObject {
    enum Phase {
        case idle, analysing, analysed, cleaning, cleaned
    }

    @Published var includeArchives = false {
        didSet { if includeArchives != oldValue { resetResults() } }
    }
    @Published var includeSnapshots = false {
        didSet { if includeSnapshots != oldValue { resetResults() } }
    }
    /// Texto em vez de número, para que o valor visível seja sempre o valor usado.
    @Published var retentionText = String(Config().retentionDays) {
        didSet { if retentionText != oldValue { resetResults() } }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var results: [CleanCategory: CleanResult] = [:]
    @Published private(set) var snapshotResult: SnapshotCleanResult?
    @Published private(set) var currentCategory: CleanCategory?
    @Published private(set) var isProcessingSnapshots = false
    @Published private(set) var disk = DiskStatus.current()

    static let retentionRange = 0...maxDaysArgument

    /// `nil` se o texto não for um número de dias válido.
    var retentionDays: Int? {
        guard let days = Int(retentionText), Self.retentionRange.contains(days) else { return nil }
        return days
    }

    var targets: [CleanTarget] {
        var config = Config()
        config.retentionDays = retentionDays ?? config.retentionDays
        config.includeArchives = includeArchives
        return SystemDataManager().makeTargets(config: config)
    }

    var isBusy: Bool { phase == .analysing || phase == .cleaning }
    var canAnalyse: Bool { !isBusy && retentionDays != nil }
    var canClean: Bool { phase == .analysed && (itemCount > 0 || eligibleSnapshots > 0) }

    var reclaimableBytes: UInt64 { results.values.reduce(0) { $0 + $1.scannedBytes } }
    var deletedBytes: UInt64 { results.values.reduce(0) { $0 + $1.deletedBytes } }
    var itemCount: Int { results.values.reduce(0) { $0 + $1.deletedItems } }
    var eligibleSnapshots: Int { snapshotResult?.eligible ?? 0 }
    var failures: [RemovalFailure] {
        targets.flatMap { results[$0.category]?.errors ?? [] }
    }
    var snapshotErrors: [String] { snapshotResult?.errors ?? [] }

    var skipped: [SkippedItem] {
        targets.flatMap { results[$0.category]?.skipped ?? [] }
    }

    func refreshDisk() {
        disk = DiskStatus.current()
    }

    func analyse() async {
        guard canAnalyse else { return }
        await process(dryRun: true, withSnapshots: includeSnapshots)
    }

    /// `deleteSnapshots` só deve ser verdadeiro depois da confirmação extra.
    func clean(deleteSnapshots: Bool) async {
        guard canClean else { return }
        await process(dryRun: false, withSnapshots: includeSnapshots && deleteSnapshots)
    }

    private func process(dryRun: Bool, withSnapshots: Bool) async {
        guard let days = retentionDays else { return }
        let targets = self.targets

        phase = dryRun ? .analysing : .cleaning
        results = [:]
        snapshotResult = nil

        for target in targets {
            currentCategory = target.category
            results[target.category] = await Task.detached(priority: .userInitiated) {
                var result = CleanResult()
                SystemDataManager().scanTarget(target, result: &result, dryRun: dryRun, verbose: false)
                return result
            }.value
        }
        currentCategory = nil

        if withSnapshots {
            isProcessingSnapshots = true
            snapshotResult = await Task.detached(priority: .userInitiated) {
                SystemDataManager().processSnapshots(
                    dryRun: dryRun,
                    retentionDays: days,
                    verbose: false,
                    allowDelete: !dryRun
                )
            }.value
            isProcessingSnapshots = false
        }

        phase = dryRun ? .analysed : .cleaned
        refreshDisk()
    }

    /// Uma análise só é válida para as opções com que foi feita.
    private func resetResults() {
        results = [:]
        snapshotResult = nil
        phase = .idle
    }
}

// MARK: - Textos

private func formatted(_ bytes: UInt64) -> String {
    SystemDataManager().format(bytes: bytes)
}

private func counted(_ count: Int, _ singular: String, _ plural: String) -> String {
    "\(count) \(count == 1 ? singular : plural)"
}

private let fullDiskAccessHint = "Pode conceder Acesso Total ao Disco em Definições do Sistema › Privacidade e Segurança e voltar a abrir a app."

private extension CleanCategory {
    var title: String {
        switch self {
        case .userCaches: return "Caches do utilizador"
        case .userLogs: return "Registos antigos"
        case .derivedData: return "Xcode DerivedData"
        case .simulatorCaches: return "Caches do Simulador"
        case .temporaryFiles: return "Ficheiros temporários"
        case .archives: return "Xcode Archives"
        }
    }

    var symbol: String {
        switch self {
        case .userCaches: return "folder"
        case .userLogs: return "doc.text"
        case .derivedData: return "hammer"
        case .simulatorCaches: return "iphone"
        case .temporaryFiles: return "clock"
        case .archives: return "archivebox"
        }
    }
}

// MARK: - Vistas

struct ContentView: View {
    @StateObject private var model = CleanerModel()
    @State private var confirmingClean = false
    @State private var confirmingSnapshots = false
    @State private var showingErrors = false
    @State private var showingSkipped = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DiskView(disk: model.disk)
            categories
            options
                .disabled(model.isBusy)
            footer
        }
        .padding(20)
        .frame(width: 520)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshDisk()
        }
    }

    private var categories: some View {
        GroupBox("Categorias") {
            VStack(spacing: 0) {
                ForEach(model.targets, id: \.category) { target in
                    if target.category != model.targets.first?.category {
                        Divider()
                    }
                    CategoryRow(
                        symbol: target.category.symbol,
                        title: target.category.title,
                        detail: unreadable(target.category)?.message ?? ageDescription(target.minAgeDays),
                        value: value(for: target.category),
                        isRunning: model.currentCategory == target.category
                    )
                    .help(unreadable(target.category)?.reason == .fullDiskAccess ? fullDiskAccessHint : "")
                }
                if model.includeSnapshots {
                    Divider()
                    CategoryRow(
                        symbol: "camera",
                        title: "Snapshots APFS",
                        detail: ageDescription(model.retentionDays ?? 0),
                        value: snapshotValue,
                        isRunning: model.isProcessingSnapshots
                    )
                }
            }
            .padding(.horizontal, 6)
        }
    }

    private var options: some View {
        GroupBox("Opções") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Dias de retenção")
                    Spacer()
                    TextField("Dias de retenção", text: $model.retentionText)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 64)
                    Stepper("Dias de retenção", value: retentionStepperValue, in: CleanerModel.retentionRange)
                        .labelsHidden()
                }
                if model.retentionDays == nil {
                    Text("Indique um número inteiro entre \(String(CleanerModel.retentionRange.lowerBound)) e \(String(CleanerModel.retentionRange.upperBound)).")
                        .font(.caption)
                        .foregroundColor(.red)
                } else {
                    Text("Aplica-se aos registos, aos Xcode Archives (mínimo de 14 dias) e aos snapshots.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Toggle("Incluir Xcode Archives", isOn: $model.includeArchives)
                Toggle("Incluir snapshots APFS (Time Machine)", isOn: $model.includeSnapshots)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(statusText)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.isBusy && !problemSummary.isEmpty {
                    Button {
                        showingErrors = true
                    } label: {
                        Text(problemSummary.joined(separator: "\n"))
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help("Ver o que falhou")
                    .popover(isPresented: $showingErrors) {
                        DetailList(
                            title: "O que falhou",
                            hint: nil,
                            lines: RemovalFailure.summary(of: model.failures, examples: 3)
                                + model.snapshotErrors.map { "Snapshots: \($0)" }
                        )
                    }
                }
                if !model.isBusy && !model.skipped.isEmpty {
                    Button {
                        showingSkipped = true
                    } label: {
                        Text(SkippedItem.summary(of: model.skipped).joined(separator: "\n"))
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .help("Ver os itens ignorados")
                    .popover(isPresented: $showingSkipped) {
                        DetailList(
                            title: "Itens ignorados",
                            hint: "Estes itens não foram nem serão apagados."
                                + (model.skipped.contains { $0.reason == .fullDiskAccess } ? " " + fullDiskAccessHint : ""),
                            lines: model.skipped.map { "\(($0.path as NSString).abbreviatingWithTildeInPath): \($0.detail)" }
                        )
                    }
                }
            }
            Spacer()
            Button("Analisar") {
                Task { await model.analyse() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canAnalyse)
            .alert("Limpar os itens encontrados?", isPresented: $confirmingClean) {
                Button("Cancelar", role: .cancel) {}
                Button(model.eligibleSnapshots > 0 ? "Continuar" : "Limpar", role: .destructive) {
                    if model.eligibleSnapshots > 0 {
                        // Só depois de este alerta fechar é que o seguinte pode ser apresentado.
                        DispatchQueue.main.async { confirmingSnapshots = true }
                    } else {
                        Task { await model.clean(deleteSnapshots: false) }
                    }
                }
            } message: {
                Text("\(counted(model.itemCount, "item será apagado", "itens serão apagados")) de forma definitiva, num total de cerca de \(formatted(model.reclaimableBytes)). Esta ação não pode ser anulada.\n\nConvém fechar o Xcode e o Simulador antes de continuar.")
            }
            Button("Limpar…", role: .destructive) {
                confirmingClean = true
            }
            .disabled(!model.canClean)
            .help(model.canClean ? "Apagar os itens encontrados" : "Analise primeiro para saber o que pode ser limpo")
            .alert("Apagar também os snapshots APFS?", isPresented: $confirmingSnapshots) {
                Button("Cancelar", role: .cancel) {}
                Button("Limpar sem apagar snapshots") {
                    Task { await model.clean(deleteSnapshots: false) }
                }
                Button("Apagar snapshots", role: .destructive) {
                    Task { await model.clean(deleteSnapshots: true) }
                }
            } message: {
                Text("\(counted(model.eligibleSnapshots, "snapshot local do Time Machine será apagado", "snapshots locais do Time Machine serão apagados")), além dos restantes itens. Deixará de ser possível restaurar ficheiros a partir deles.")
            }
        }
    }

    private var retentionStepperValue: Binding<Int> {
        Binding(
            get: { model.retentionDays ?? Config().retentionDays },
            set: { model.retentionText = String($0) }
        )
    }

    /// Uma linha por causa, em vez de uma por item.
    private var problemSummary: [String] {
        let snapshotCount = model.snapshotErrors.count
        return RemovalFailure.summary(of: model.failures)
            + (snapshotCount > 0 ? [counted(snapshotCount, "erro nos snapshots", "erros nos snapshots")] : [])
    }

    private var statusText: String {
        switch model.phase {
        case .idle:
            return "Analise para ver o espaço que pode libertar."
        case .analysing:
            return "A analisar…"
        case .analysed:
            return model.canClean ? "Pode libertar \(formatted(model.reclaimableBytes))." : "Não há nada para limpar."
        case .cleaning:
            return "A limpar…"
        case .cleaned:
            return "Limpeza concluída: \(formatted(model.deletedBytes)) libertados."
        }
    }

    private func ageDescription(_ days: Int) -> String {
        days == 0 ? "Sem idade mínima" : "Com mais de \(counted(days, "dia", "dias"))"
    }

    private func unreadable(_ category: CleanCategory) -> UnreadableTarget? {
        model.results[category]?.unreadableTargets.first
    }

    private func value(for category: CleanCategory) -> String {
        guard let result = model.results[category], result.unreadableTargets.isEmpty else { return "—" }
        let isCleaning = model.phase == .cleaning || model.phase == .cleaned
        return formatted(isCleaning ? result.deletedBytes : result.scannedBytes)
    }

    private var snapshotValue: String {
        guard let result = model.snapshotResult else {
            return model.phase == .cleaned ? "Não apagados" : "—"
        }
        if model.phase == .cleaned {
            return counted(result.deleted, "apagado", "apagados")
        }
        return "\(result.eligible) de \(result.found)"
    }
}

private struct DiskView: View {
    let disk: DiskStatus?

    var body: some View {
        GroupBox("Disco") {
            Group {
                if let disk {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(formatted(UInt64(max(disk.free, 0)))) livres")
                                .font(.title2.weight(.semibold))
                            Spacer()
                            Text("de \(formatted(UInt64(disk.total)))")
                                .foregroundColor(.secondary)
                        }
                        ProgressView(value: Double(disk.total - disk.free), total: Double(disk.total))
                            .accessibilityLabel("Espaço ocupado")
                    }
                } else {
                    Text("Não foi possível ler o estado do disco.")
                        .foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }
}

private struct CategoryRow: View {
    let symbol: String
    let title: String
    let detail: String
    let value: String
    let isRunning: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundColor(.accentColor)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            if isRunning {
                ProgressView()
                    .controlSize(.small)
            } else {
                Text(value)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}

private struct DetailList: View {
    let title: String
    let hint: String?
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding()
        .frame(width: 440, height: 280)
    }
}
