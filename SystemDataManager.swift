import Foundation

enum CleanMode {
    /// Cada item de primeiro nível da raiz é uma unidade (pastas apagadas inteiras).
    case topLevelItems
    /// Ficheiros regulares em qualquer nível da raiz.
    case regularFiles
    /// Bundles completos com a extensão indicada (ex.: "xcarchive"); nunca ficheiros soltos dentro deles.
    case bundles(extension: String)
}

struct CleanTarget {
    let name: String
    let path: String
    let minAgeDays: Int
    let mode: CleanMode
    /// Itens cujo nome comece por um destes prefixos são sempre ignorados.
    let excludedNamePrefixes: [String]
}

struct CleanResult {
    var scannedBytes: UInt64 = 0
    var deletedBytes: UInt64 = 0
    var deletedItems: Int = 0
    var errors: [String] = []
}

struct SnapshotInfo {
    let id: String
    let date: Date?
}

struct SnapshotCleanResult {
    var found: Int = 0
    var eligible: Int = 0
    var deleted: Int = 0
    var skippedForSafety: Bool = false
    var errors: [String] = []
}

struct CleanError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

enum Action {
    case status
    case clean
    case installDaemon
    case uninstallDaemon
}

struct Config {
    var action: Action = .status
    var dryRun: Bool = true
    var verbose: Bool = false
    var retentionDays: Int = 7
    var intervalHours: Int = 24
    var includeSnapshots: Bool = false
    var snapshotRetentionDays: Int = 7
    var snapshotConfirmPhrase: String = ""
    var includeArchives: Bool = false
}

enum ExitCode {
    static let success: Int32 = 0
    static let partialErrors: Int32 = 1
    static let invalidArgument: Int32 = 2
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

final class SystemDataManager {
    private let fileManager = FileManager.default
    private let homeDirectory: String
    private static let snapshotConfirmationPhrase = "YES_DELETE_SNAPSHOTS"
    private static let userCachesMinAgeDays = 3
    private static let protectedCachePrefixes = ["com.apple.", "CloudKit"]

    init() {
        self.homeDirectory = NSHomeDirectory()
    }

    func run(config: Config) -> Int32 {
        switch config.action {
        case .status:
            return status(config: config)
        case .clean:
            return clean(config: config)
        case .installDaemon:
            return installDaemon(config: config)
        case .uninstallDaemon:
            return uninstallDaemon()
        }
    }

    private func status(config: Config) -> Int32 {
        let targets = makeTargets(config: config)
        var result = CleanResult()

        for target in targets {
            scanTarget(target, result: &result, dryRun: true, verbose: config.verbose)
        }

        print("Status de limpeza (somente leitura):")
        print("- Espaço potencial de limpeza: \(format(bytes: result.scannedBytes))")
        print("- Itens elegíveis: \(result.deletedItems)")
        print("- Erros de acesso: \(result.errors.count)")
        printErrorDetails(result.errors)

        var hasErrors = !result.errors.isEmpty

        if config.includeSnapshots {
            let snapshotResult = processSnapshots(dryRun: true, retentionDays: config.snapshotRetentionDays, verbose: config.verbose, allowDelete: false)
            print("\nSnapshots APFS (Time Machine):")
            print("- Total encontrados: \(snapshotResult.found)")
            print("- Elegíveis por idade (>\(config.snapshotRetentionDays) dias): \(snapshotResult.eligible)")
            if !snapshotResult.errors.isEmpty {
                hasErrors = true
                print("- Erros de snapshot: \(snapshotResult.errors.count)")
                for error in snapshotResult.errors {
                    printError("  - snapshot: \(error)")
                }
            }
        }
        print("\nUse --clean para executar a limpeza.")
        return hasErrors ? ExitCode.partialErrors : ExitCode.success
    }

    private func clean(config: Config) -> Int32 {
        let targets = makeTargets(config: config)
        var result = CleanResult()

        for target in targets {
            scanTarget(target, result: &result, dryRun: config.dryRun, verbose: config.verbose)
        }

        print(config.dryRun ? "Simulação de limpeza concluída:" : "Limpeza concluída:")
        print("- Espaço analisado: \(format(bytes: result.scannedBytes))")
        print(config.dryRun ? "- Espaço estimado para liberar: \(format(bytes: result.scannedBytes))" : "- Espaço liberado: \(format(bytes: result.deletedBytes))")
        print("- Itens \(config.dryRun ? "elegíveis" : "removidos"): \(result.deletedItems)")
        print("- Erros de acesso: \(result.errors.count)")
        printErrorDetails(result.errors)

        var hasErrors = !result.errors.isEmpty

        if config.includeSnapshots {
            let canDeleteSnapshots = config.snapshotConfirmPhrase == Self.snapshotConfirmationPhrase
            let snapshotResult = processSnapshots(
                dryRun: config.dryRun,
                retentionDays: config.snapshotRetentionDays,
                verbose: config.verbose,
                allowDelete: canDeleteSnapshots
            )

            print("\nSnapshots APFS (Time Machine):")
            print("- Total encontrados: \(snapshotResult.found)")
            print("- Elegíveis por idade (>\(config.snapshotRetentionDays) dias): \(snapshotResult.eligible)")
            print("- Snapshots removidos: \(snapshotResult.deleted)")

            if snapshotResult.skippedForSafety {
                print("- Remoção bloqueada por segurança.")
                print("  Use --confirm-snapshot-cleanup \(Self.snapshotConfirmationPhrase)")
            }

            if !snapshotResult.errors.isEmpty {
                hasErrors = true
                print("- Erros de snapshot: \(snapshotResult.errors.count)")
                for error in snapshotResult.errors {
                    printError("  - snapshot: \(error)")
                }
            }
        }

        if config.dryRun {
            print("\nExecute novamente com --clean --no-dry-run para apagar os arquivos.")
        }
        return hasErrors ? ExitCode.partialErrors : ExitCode.success
    }

    private func printErrorDetails(_ errors: [String]) {
        guard !errors.isEmpty else { return }
        printError("\nDetalhes de erros:")
        for error in errors {
            printError("- \(error)")
        }
    }

    private func makeTargets(config: Config) -> [CleanTarget] {
        var targets = [
            CleanTarget(
                name: "Cache do usuário",
                path: "\(homeDirectory)/Library/Caches",
                minAgeDays: Self.userCachesMinAgeDays,
                mode: .topLevelItems,
                excludedNamePrefixes: Self.protectedCachePrefixes
            ),
            CleanTarget(
                name: "Logs antigos do usuário",
                path: "\(homeDirectory)/Library/Logs",
                minAgeDays: config.retentionDays,
                mode: .regularFiles,
                excludedNamePrefixes: []
            ),
            CleanTarget(
                name: "Xcode DerivedData",
                path: "\(homeDirectory)/Library/Developer/Xcode/DerivedData",
                minAgeDays: 0,
                mode: .topLevelItems,
                excludedNamePrefixes: []
            ),
            CleanTarget(
                name: "Simulator Caches",
                path: "\(homeDirectory)/Library/Developer/CoreSimulator/Caches",
                minAgeDays: 0,
                mode: .topLevelItems,
                excludedNamePrefixes: []
            ),
            CleanTarget(
                name: "Temporary Directory",
                path: NSTemporaryDirectory(),
                minAgeDays: 1,
                mode: .topLevelItems,
                excludedNamePrefixes: []
            )
        ]

        if config.includeArchives {
            targets.append(
                CleanTarget(
                    name: "Xcode Archives antigos",
                    path: "\(homeDirectory)/Library/Developer/Xcode/Archives",
                    minAgeDays: max(config.retentionDays, 14),
                    mode: .bundles(extension: "xcarchive"),
                    excludedNamePrefixes: []
                )
            )
        }

        return targets
    }

    private func scanTarget(_ target: CleanTarget, result: inout CleanResult, dryRun: Bool, verbose: Bool) {
        let expandedPath = (target.path as NSString).expandingTildeInPath
        var isDir: ObjCBool = false

        guard fileManager.fileExists(atPath: expandedPath, isDirectory: &isDir), isDir.boolValue else {
            return
        }

        guard let canonicalRoot = canonicalPath(expandedPath) else {
            result.errors.append("\(target.name) (\(expandedPath)): não foi possível resolver o caminho real da raiz; alvo ignorado")
            return
        }

        if verbose {
            print("[\(dryRun ? "DRY-RUN" : "CLEAN")] \(target.name): \(expandedPath)")
        }

        let items: [URL]
        do {
            items = try itemsToClean(for: target, rootPath: expandedPath, errors: &result.errors)
        } catch {
            result.errors.append("\(target.name) (\(expandedPath)): falha ao ler o diretório: \(error.localizedDescription)")
            return
        }

        for url in items {
            do {
                try validateInsideRoot(url, canonicalRoot: canonicalRoot)
                let size = try sizeOfItem(at: url)
                result.scannedBytes += size

                if dryRun {
                    result.deletedItems += 1
                } else {
                    // Revalidar imediatamente antes de apagar para reduzir a janela de corrida.
                    try validateInsideRoot(url, canonicalRoot: canonicalRoot)
                    try fileManager.removeItem(at: url)
                    result.deletedItems += 1
                    result.deletedBytes += size
                }

                if verbose {
                    let action = dryRun ? "elegível" : "removido"
                    print("  - \(url.path) (\(format(bytes: size))) [\(action)]")
                }
            } catch {
                result.errors.append("\(url.path): \(error.localizedDescription)")
            }
        }
    }

    /// Lista os itens elegíveis. Falhas ao ler a raiz são propagadas; falhas por item
    /// são registadas em `errors` e o item é ignorado (nunca tratado como antigo).
    private func itemsToClean(for target: CleanTarget, rootPath: String, errors: inout [String]) throws -> [URL] {
        let rootURL = URL(fileURLWithPath: rootPath)
        let minAgeDays = target.minAgeDays
        let cutoff = Date().addingTimeInterval(TimeInterval(-minAgeDays * 24 * 60 * 60))

        switch target.mode {
        case .topLevelItems:
            let children = try fileManager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
            var items: [URL] = []
            for url in children {
                if isExcluded(url, prefixes: target.excludedNamePrefixes) {
                    continue
                }
                guard minAgeDays > 0 else {
                    items.append(url)
                    continue
                }
                do {
                    if try isItem(url, olderThan: cutoff) {
                        items.append(url)
                    }
                } catch {
                    errors.append("\(url.path): data de modificação ilegível (\(error.localizedDescription)); item ignorado")
                }
            }
            return items

        case .regularFiles:
            let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey]
            var enumerationErrors: [String] = []
            guard let enumerator = fileManager.enumerator(at: rootURL, includingPropertiesForKeys: Array(resourceKeys), options: [.skipsHiddenFiles], errorHandler: { failedURL, error in
                enumerationErrors.append("\(failedURL.path): \(error.localizedDescription)")
                return true
            }) else {
                throw CleanError("não foi possível percorrer o diretório")
            }

            var items: [URL] = []
            for case let fileURL as URL in enumerator {
                let values: URLResourceValues
                do {
                    values = try fileURL.resourceValues(forKeys: resourceKeys)
                } catch {
                    errors.append("\(fileURL.path): \(error.localizedDescription); item ignorado")
                    continue
                }

                if isExcluded(fileURL, prefixes: target.excludedNamePrefixes) {
                    if values.isDirectory == true {
                        enumerator.skipDescendants()
                    }
                    continue
                }

                guard values.isRegularFile == true else { continue }

                if minAgeDays <= 0 {
                    items.append(fileURL)
                    continue
                }
                guard let modDate = values.contentModificationDate else {
                    errors.append("\(fileURL.path): data de modificação indisponível; item ignorado")
                    continue
                }
                if modDate < cutoff {
                    items.append(fileURL)
                }
            }
            errors.append(contentsOf: enumerationErrors)
            return items

        case .bundles(let bundleExtension):
            let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey]
            var enumerationErrors: [String] = []
            guard let enumerator = fileManager.enumerator(at: rootURL, includingPropertiesForKeys: Array(resourceKeys), options: [.skipsHiddenFiles], errorHandler: { failedURL, error in
                enumerationErrors.append("\(failedURL.path): \(error.localizedDescription)")
                return true
            }) else {
                throw CleanError("não foi possível percorrer o diretório")
            }

            var items: [URL] = []
            for case let url as URL in enumerator {
                let values: URLResourceValues
                do {
                    values = try url.resourceValues(forKeys: resourceKeys)
                } catch {
                    errors.append("\(url.path): \(error.localizedDescription); item ignorado")
                    continue
                }

                guard values.isDirectory == true,
                      url.pathExtension.caseInsensitiveCompare(bundleExtension) == .orderedSame else {
                    continue
                }

                // O bundle é uma unidade: nunca descer nem apagar ficheiros soltos dentro dele.
                enumerator.skipDescendants()

                if isExcluded(url, prefixes: target.excludedNamePrefixes) {
                    continue
                }
                if minAgeDays <= 0 {
                    items.append(url)
                    continue
                }
                do {
                    if try isItem(url, olderThan: cutoff) {
                        items.append(url)
                    }
                } catch {
                    errors.append("\(url.path): data de modificação ilegível (\(error.localizedDescription)); bundle ignorado")
                }
            }
            errors.append(contentsOf: enumerationErrors)
            return items
        }
    }

    private func isExcluded(_ url: URL, prefixes: [String]) -> Bool {
        let name = url.lastPathComponent
        return prefixes.contains { name.hasPrefix($0) }
    }

    /// Verdadeiro só se o item e todo o seu conteúdo forem anteriores a `cutoff`.
    /// Qualquer falha de leitura lança erro, para que o chamador ignore o item.
    private func isItem(_ url: URL, olderThan cutoff: Date) throws -> Bool {
        return try latestModificationDate(of: url, stoppingAtOrAfter: cutoff) < cutoff
    }

    /// Data de modificação mais recente do item; para pastas, considera toda a subárvore
    /// (incluindo ficheiros ocultos). Pára cedo se encontrar uma data >= `stopDate`.
    private func latestModificationDate(of url: URL, stoppingAtOrAfter stopDate: Date? = nil) throws -> Date {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
        guard var latest = values.contentModificationDate else {
            throw CleanError("data de modificação indisponível")
        }
        guard values.isDirectory == true else {
            return latest
        }
        if let stopDate, latest >= stopDate {
            return latest
        }

        var enumerationError: Error?
        guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: [], errorHandler: { failedURL, error in
            enumerationError = CleanError("\(failedURL.path): \(error.localizedDescription)")
            return false
        }) else {
            throw CleanError("não foi possível percorrer o conteúdo")
        }

        for case let childURL as URL in enumerator {
            let childValues = try childURL.resourceValues(forKeys: [.contentModificationDateKey])
            guard let childDate = childValues.contentModificationDate else {
                throw CleanError("\(childURL.path): data de modificação indisponível")
            }
            if childDate > latest {
                latest = childDate
            }
            if let stopDate, latest >= stopDate {
                return latest
            }
        }

        if let enumerationError {
            throw enumerationError
        }
        return latest
    }

    private func canonicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else {
            return nil
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func isPath(_ path: String, inside root: String, allowEqual: Bool) -> Bool {
        if path == root {
            return allowEqual
        }
        let rootWithSlash = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(rootWithSlash)
    }

    /// Garante que o item (e, se for symlink, o seu alvo resolvido) fica dentro da raiz esperada.
    private func validateInsideRoot(_ url: URL, canonicalRoot: String) throws {
        let parentPath = url.deletingLastPathComponent().path
        guard let canonicalParent = canonicalPath(parentPath),
              isPath(canonicalParent, inside: canonicalRoot, allowEqual: true) else {
            throw CleanError("diretório pai resolve para fora da raiz \(canonicalRoot); item ignorado")
        }
        guard let resolved = canonicalPath(url.path) else {
            throw CleanError("não foi possível resolver o alvo (symlink quebrado?); item ignorado")
        }
        guard isPath(resolved, inside: canonicalRoot, allowEqual: false) else {
            throw CleanError("alvo resolvido \(resolved) fica fora da raiz \(canonicalRoot); item ignorado")
        }
    }

    private func sizeOfItem(at url: URL) throws -> UInt64 {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey])

        if values.isDirectory == true {
            var total: UInt64 = 0
            var enumerationError: Error?
            guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .totalFileAllocatedSizeKey], options: [.skipsHiddenFiles], errorHandler: { failedURL, error in
                enumerationError = CleanError("\(failedURL.path): \(error.localizedDescription)")
                return false
            }) else {
                throw CleanError("não foi possível calcular o tamanho")
            }

            for case let childURL as URL in enumerator {
                let childValues = try childURL.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
                if let allocated = childValues.totalFileAllocatedSize {
                    total += UInt64(allocated)
                } else if let fileSize = childValues.fileSize {
                    total += UInt64(fileSize)
                }
            }

            if let enumerationError {
                throw enumerationError
            }
            return total
        }

        if let allocated = values.totalFileAllocatedSize {
            return UInt64(allocated)
        }
        if let fileSize = values.fileSize {
            return UInt64(fileSize)
        }
        return 0
    }

    private func format(bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }

    private func processSnapshots(dryRun: Bool, retentionDays: Int, verbose: Bool, allowDelete: Bool) -> SnapshotCleanResult {
        var result = SnapshotCleanResult()
        let snapshotList = listLocalSnapshots()
        let snapshots = snapshotList.snapshots
        let cutoff = Date().addingTimeInterval(TimeInterval(-max(retentionDays, 0) * 24 * 60 * 60))
        let eligible = snapshots.filter { info in
            guard let date = info.date else { return false }
            return date < cutoff
        }

        result.found = snapshots.count
        result.eligible = eligible.count
        if let listError = snapshotList.errorMessage {
            result.errors.append(listError)
        }

        if dryRun || eligible.isEmpty {
            return result
        }

        guard allowDelete else {
            result.skippedForSafety = true
            return result
        }

        for snapshot in eligible {
            if verbose {
                print("  - Removendo snapshot: \(snapshot.id)")
            }

            let commandResult = runProcess(executable: "/usr/bin/tmutil", arguments: ["deletelocalsnapshots", snapshot.id])
            if commandResult.exitCode == 0 {
                result.deleted += 1
            } else {
                let stderr = commandResult.stderr.isEmpty ? "falha sem detalhes" : commandResult.stderr
                result.errors.append("\(snapshot.id): \(stderr)")
            }
        }

        return result
    }

    private func listLocalSnapshots() -> (snapshots: [SnapshotInfo], errorMessage: String?) {
        let commandResult = runProcess(executable: "/usr/bin/tmutil", arguments: ["listlocalsnapshots", "/"])
        guard commandResult.exitCode == 0 else {
            let err = commandResult.stderr.isEmpty ? "Não foi possível listar snapshots locais com tmutil." : commandResult.stderr
            return ([], err)
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current

        let lines = commandResult.stdout
            .split(whereSeparator: \.isNewline)
            .map(String.init)

        var snapshots: [SnapshotInfo] = []
        for line in lines {
            let prefix = "com.apple.TimeMachine."
            let suffix = ".local"
            guard line.hasPrefix(prefix), line.hasSuffix(suffix) else { continue }

            let id = String(line.dropFirst(prefix.count).dropLast(suffix.count))
            let date = formatter.date(from: id)
            snapshots.append(SnapshotInfo(id: id, date: date))
        }

        return (snapshots, nil)
    }

    private final class PipeOutput: @unchecked Sendable {
        var data = Data()
    }

    private func runProcess(executable: String, arguments: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        do {
            try proc.run()

            // Ler as duas pipes até EOF antes de waitUntilExit: se o processo encher o buffer
            // de uma pipe enquanto esperamos pela saída, ficaria bloqueado para sempre.
            // stderr é lido noutra thread para que nenhuma das pipes bloqueie a outra.
            let stderrHandle = stderrPipe.fileHandleForReading
            let stderrOutput = PipeOutput()
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                stderrOutput.data = stderrHandle.readDataToEndOfFile()
                group.leave()
            }
            let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.wait()
            proc.waitUntilExit()

            let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
            let stderr = String(data: stderrOutput.data, encoding: .utf8) ?? ""

            return (proc.terminationStatus, stdout.trimmingCharacters(in: .whitespacesAndNewlines), stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return (1, "", error.localizedDescription)
        }
    }

    private func installDaemon(config: Config) -> Int32 {
        let launchAgentDir = "\(homeDirectory)/Library/LaunchAgents"
        let appSupportDir = "\(homeDirectory)/Library/Application Support/SystemDataManager"
        let binaryPath = "\(appSupportDir)/SystemDataManager"
        let plistPath = "\(launchAgentDir)/com.eduardo.systemdatamanager.plist"

        do {
            try fileManager.createDirectory(atPath: launchAgentDir, withIntermediateDirectories: true)
            try fileManager.createDirectory(atPath: appSupportDir, withIntermediateDirectories: true)

            let currentExecutable = URL(fileURLWithPath: CommandLine.arguments[0]).standardized.path
            if fileManager.fileExists(atPath: binaryPath) {
                try fileManager.removeItem(atPath: binaryPath)
            }
            try fileManager.copyItem(atPath: currentExecutable, toPath: binaryPath)

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/chmod")
            process.arguments = ["755", binaryPath]
            try process.run()
            process.waitUntilExit()

            let plist = makeLaunchAgentPlist(
                binaryPath: binaryPath,
                retentionDays: config.retentionDays,
                intervalHours: max(1, config.intervalHours),
                includeArchives: config.includeArchives
            )
            try plist.write(toFile: plistPath, atomically: true, encoding: .utf8)

            _ = runLaunchctl(["unload", plistPath])
            let loadCode = runLaunchctl(["load", plistPath])

            print("Automação instalada em: \(plistPath)")
            print("Binário fixo em: \(binaryPath)")
            print("Execução agendada a cada \(max(1, config.intervalHours)) hora(s).")
            if loadCode == 0 {
                print("launchd carregado com sucesso.")
                return ExitCode.success
            }
            printError("Arquivo criado, mas não foi possível carregar com launchctl automaticamente (código \(loadCode)).")
            return ExitCode.partialErrors
        } catch {
            printError("Falha ao instalar automação: \(error.localizedDescription)")
            return ExitCode.partialErrors
        }
    }

    private func uninstallDaemon() -> Int32 {
        let plistPath = "\(homeDirectory)/Library/LaunchAgents/com.eduardo.systemdatamanager.plist"
        let appSupportDir = "\(homeDirectory)/Library/Application Support/SystemDataManager"

        _ = runLaunchctl(["unload", plistPath])

        do {
            if fileManager.fileExists(atPath: plistPath) {
                try fileManager.removeItem(atPath: plistPath)
            }
            if fileManager.fileExists(atPath: appSupportDir) {
                try fileManager.removeItem(atPath: appSupportDir)
            }
            print("Automação removida.")
            return ExitCode.success
        } catch {
            printError("Falha ao remover automação: \(error.localizedDescription)")
            return ExitCode.partialErrors
        }
    }

    private func makeLaunchAgentPlist(binaryPath: String, retentionDays: Int, intervalHours: Int, includeArchives: Bool) -> String {
        let archivesArgument = includeArchives ? "\n        <string>--include-archives</string>" : ""
        return """
<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
    <key>Label</key>
    <string>com.eduardo.systemdatamanager</string>
    <key>ProgramArguments</key>
    <array>
        <string>\(binaryPath)</string>
        <string>--clean</string>
        <string>--no-dry-run</string>
        <string>--retention-days</string>
        <string>\(retentionDays)</string>\(archivesArgument)
    </array>
    <key>StartInterval</key>
    <integer>\(intervalHours * 3600)</integer>
    <key>RunAtLoad</key>
    <true/>
    <key>StandardOutPath</key>
    <string>\(homeDirectory)/Library/Logs/SystemDataManager.log</string>
    <key>StandardErrorPath</key>
    <string>\(homeDirectory)/Library/Logs/SystemDataManager.error.log</string>
</dict>
</plist>
"""
    }

    private func runLaunchctl(_ args: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = args
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return 1
        }
    }
}

let maxDaysArgument = 36_500
let maxHoursArgument = 8_760

func failArgument(_ message: String) -> Never {
    printError("Erro: \(message)")
    printError("Use --help para ver as opções disponíveis.")
    exit(ExitCode.invalidArgument)
}

func requireValue(_ args: [String], _ index: Int, for option: String) -> String {
    guard index + 1 < args.count else {
        failArgument("a opção \(option) requer um valor.")
    }
    let value = args[index + 1]
    if value.hasPrefix("--") {
        failArgument("a opção \(option) requer um valor, mas recebeu a opção '\(value)'.")
    }
    return value
}

func requireInt(_ args: [String], _ index: Int, for option: String, range: ClosedRange<Int>) -> Int {
    let raw = requireValue(args, index, for: option)
    guard let value = Int(raw), range.contains(value) else {
        failArgument("valor inválido para \(option): '\(raw)' (esperado inteiro entre \(range.lowerBound) e \(range.upperBound)).")
    }
    return value
}

func parseConfig() -> Config {
    var config = Config()
    var index = 1
    let args = CommandLine.arguments

    while index < args.count {
        let arg = args[index]
        switch arg {
        case "--status":
            config.action = .status
        case "--clean":
            config.action = .clean
        case "--dry-run":
            config.dryRun = true
        case "--no-dry-run":
            config.dryRun = false
        case "--verbose":
            config.verbose = true
        case "--install-daemon":
            config.action = .installDaemon
        case "--uninstall-daemon":
            config.action = .uninstallDaemon
        case "--retention-days":
            config.retentionDays = requireInt(args, index, for: arg, range: 0...maxDaysArgument)
            index += 1
        case "--interval-hours":
            config.intervalHours = requireInt(args, index, for: arg, range: 1...maxHoursArgument)
            index += 1
        case "--include-snapshots":
            config.includeSnapshots = true
        case "--include-archives":
            config.includeArchives = true
        case "--snapshot-retention-days":
            config.snapshotRetentionDays = requireInt(args, index, for: arg, range: 0...maxDaysArgument)
            index += 1
        case "--confirm-snapshot-cleanup":
            config.snapshotConfirmPhrase = requireValue(args, index, for: arg)
            index += 1
        case "--help", "-h":
            printHelp()
            exit(ExitCode.success)
        default:
            failArgument("argumento desconhecido: '\(arg)'.")
        }
        index += 1
    }

    return config
}

func printHelp() {
    print("""
SystemDataManager (macOS)

Uso:
  SystemDataManager --status [--retention-days N] [--include-archives] [--verbose]
  SystemDataManager --clean [--dry-run|--no-dry-run] [--retention-days N] [--verbose] [--include-snapshots] [--include-archives]
  SystemDataManager --install-daemon [--interval-hours N] [--retention-days N] [--include-archives]
  SystemDataManager --uninstall-daemon

Opções:
  --status            Mostra o espaço que pode ser limpo (padrão).
  --clean             Executa limpeza dos diretórios configurados.
  --dry-run           Simula limpeza sem apagar arquivos (padrão no modo clean).
  --no-dry-run        Remove arquivos de fato.
  --retention-days N  Dias mínimos para limpar logs/archives (padrão: 7).
  --interval-hours N  Intervalo da automação em horas (padrão: 24).
  --include-archives  Inclui Xcode Archives (.xcarchive inteiros, com pelo menos max(N, 14) dias).
  --include-snapshots Inclui análise/limpeza de snapshots APFS locais.
  --snapshot-retention-days N  Idade mínima dos snapshots para limpar (padrão: 7).
  --confirm-snapshot-cleanup TOKEN  Obrigatório para apagar snapshots.
                          TOKEN esperado: YES_DELETE_SNAPSHOTS
  --install-daemon    Instala automação com launchd.
  --uninstall-daemon  Remove automação e binário instalado.
  --verbose           Mostra cada item processado.

Notas:
  ~/Library/Caches: só itens com pelo menos 3 dias (considerando todo o conteúdo);
  com.apple.* e CloudKit são sempre ignorados.

Códigos de saída:
  0  Sucesso.
  1  Concluído com erros parciais (detalhes em stderr).
  2  Argumento inválido ou desconhecido.
""")
}

let config = parseConfig()
let manager = SystemDataManager()
exit(manager.run(config: config))
