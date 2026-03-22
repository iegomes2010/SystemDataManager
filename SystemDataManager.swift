import Foundation

struct CleanTarget {
    let name: String
    let path: String
    let minAgeDays: Int
    let recursive: Bool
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
}

final class SystemDataManager {
    private let fileManager = FileManager.default
    private let homeDirectory: String
    private static let snapshotConfirmationPhrase = "YES_DELETE_SNAPSHOTS"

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
        let targets = makeTargets(retentionDays: config.retentionDays)
        var result = CleanResult()

        for target in targets {
            scanTarget(target, result: &result, dryRun: true, verbose: config.verbose)
        }

        print("Status de limpeza (somente leitura):")
        print("- Espaço potencial de limpeza: \(format(bytes: result.scannedBytes))")
        print("- Erros de acesso: \(result.errors.count)")
        if !result.errors.isEmpty {
            print("\nDetalhes de erros:")
            for error in result.errors {
                print("- \(error)")
            }
        }

        if config.includeSnapshots {
            let snapshotResult = processSnapshots(dryRun: true, retentionDays: config.snapshotRetentionDays, verbose: config.verbose, allowDelete: false)
            print("\nSnapshots APFS (Time Machine):")
            print("- Total encontrados: \(snapshotResult.found)")
            print("- Elegíveis por idade (>\(config.snapshotRetentionDays) dias): \(snapshotResult.eligible)")
            if !snapshotResult.errors.isEmpty {
                print("- Erros de snapshot: \(snapshotResult.errors.count)")
                for error in snapshotResult.errors {
                    print("  - \(error)")
                }
            }
        }
        print("\nUse --clean para executar a limpeza.")
        return 0
    }

    private func clean(config: Config) -> Int32 {
        let targets = makeTargets(retentionDays: config.retentionDays)
        var result = CleanResult()

        for target in targets {
            scanTarget(target, result: &result, dryRun: config.dryRun, verbose: config.verbose)
        }

        print(config.dryRun ? "Simulação de limpeza concluída:" : "Limpeza concluída:")
        print("- Espaço analisado: \(format(bytes: result.scannedBytes))")
        print(config.dryRun ? "- Espaço estimado para liberar: \(format(bytes: result.scannedBytes))" : "- Espaço liberado: \(format(bytes: result.deletedBytes))")
        print("- Itens \(config.dryRun ? "elegíveis" : "removidos"): \(result.deletedItems)")
        print("- Erros de acesso: \(result.errors.count)")

        if !result.errors.isEmpty {
            print("\nDetalhes de erros:")
            for error in result.errors {
                print("- \(error)")
            }
        }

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
                print("- Erros de snapshot: \(snapshotResult.errors.count)")
                for error in snapshotResult.errors {
                    print("  - \(error)")
                }
            }
        }

        if config.dryRun {
            print("\nExecute novamente com --clean --no-dry-run para apagar os arquivos.")
        }
        return 0
    }

    private func makeTargets(retentionDays: Int) -> [CleanTarget] {
        return [
            CleanTarget(
                name: "Cache do usuário",
                path: "\(homeDirectory)/Library/Caches",
                minAgeDays: 0,
                recursive: false
            ),
            CleanTarget(
                name: "Logs antigos do usuário",
                path: "\(homeDirectory)/Library/Logs",
                minAgeDays: retentionDays,
                recursive: true
            ),
            CleanTarget(
                name: "Xcode DerivedData",
                path: "\(homeDirectory)/Library/Developer/Xcode/DerivedData",
                minAgeDays: 0,
                recursive: false
            ),
            CleanTarget(
                name: "Xcode Archives antigos",
                path: "\(homeDirectory)/Library/Developer/Xcode/Archives",
                minAgeDays: max(retentionDays, 14),
                recursive: true
            ),
            CleanTarget(
                name: "Simulator Caches",
                path: "\(homeDirectory)/Library/Developer/CoreSimulator/Caches",
                minAgeDays: 0,
                recursive: false
            ),
            CleanTarget(
                name: "Temporary Directory",
                path: NSTemporaryDirectory(),
                minAgeDays: 1,
                recursive: false
            )
        ]
    }

    private func scanTarget(_ target: CleanTarget, result: inout CleanResult, dryRun: Bool, verbose: Bool) {
        let expandedPath = (target.path as NSString).expandingTildeInPath
        var isDir: ObjCBool = false

        guard fileManager.fileExists(atPath: expandedPath, isDirectory: &isDir), isDir.boolValue else {
            return
        }

        if verbose {
            print("[\(dryRun ? "DRY-RUN" : "CLEAN")] \(target.name): \(expandedPath)")
        }

        let items = itemsToClean(in: expandedPath, minAgeDays: target.minAgeDays, recursive: target.recursive)

        for url in items {
            do {
                let size = try sizeOfItem(at: url)
                result.scannedBytes += size
                result.deletedItems += 1

                if !dryRun {
                    try fileManager.removeItem(at: url)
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

    private func itemsToClean(in rootPath: String, minAgeDays: Int, recursive: Bool) -> [URL] {
        let rootURL = URL(fileURLWithPath: rootPath)
        let cutoff = Date().addingTimeInterval(TimeInterval(-minAgeDays * 24 * 60 * 60))

        if !recursive {
            do {
                let children = try fileManager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
                return children.filter { url in
                    guard minAgeDays > 0 else { return true }
                    let modDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
                    return modDate < cutoff
                }
            } catch {
                return []
            }
        }

        var items: [URL] = []
        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey]

        guard let enumerator = fileManager.enumerator(at: rootURL, includingPropertiesForKeys: Array(resourceKeys), options: [.skipsHiddenFiles]) else {
            return []
        }

        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: resourceKeys)
            if values?.isRegularFile == true {
                if minAgeDays <= 0 {
                    items.append(fileURL)
                } else {
                    let modDate = values?.contentModificationDate ?? Date.distantPast
                    if modDate < cutoff {
                        items.append(fileURL)
                    }
                }
            }
        }

        return items
    }

    private func sizeOfItem(at url: URL) throws -> UInt64 {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey])

        if values.isDirectory == true {
            var total: UInt64 = 0
            guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .totalFileAllocatedSizeKey], options: [.skipsHiddenFiles]) else {
                return 0
            }

            for case let childURL as URL in enumerator {
                let childValues = try? childURL.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
                if let allocated = childValues?.totalFileAllocatedSize {
                    total += UInt64(allocated)
                } else if let fileSize = childValues?.fileSize {
                    total += UInt64(fileSize)
                }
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
            proc.waitUntilExit()

            let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
            let stderr = String(data: stderrData, encoding: .utf8) ?? ""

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

            let plist = makeLaunchAgentPlist(binaryPath: binaryPath, retentionDays: config.retentionDays, intervalHours: max(1, config.intervalHours))
            try plist.write(toFile: plistPath, atomically: true, encoding: .utf8)

            _ = runLaunchctl(["unload", plistPath])
            let loadCode = runLaunchctl(["load", plistPath])

            print("Automação instalada em: \(plistPath)")
            print("Binário fixo em: \(binaryPath)")
            print("Execução agendada a cada \(max(1, config.intervalHours)) hora(s).")
            print(loadCode == 0 ? "launchd carregado com sucesso." : "Arquivo criado, mas não foi possível carregar com launchctl automaticamente.")
            return 0
        } catch {
            print("Falha ao instalar automação: \(error.localizedDescription)")
            return 1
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
            return 0
        } catch {
            print("Falha ao remover automação: \(error.localizedDescription)")
            return 1
        }
    }

    private func makeLaunchAgentPlist(binaryPath: String, retentionDays: Int, intervalHours: Int) -> String {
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
        <string>\(retentionDays)</string>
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
            if index + 1 < args.count, let days = Int(args[index + 1]), days >= 0 {
                config.retentionDays = days
                index += 1
            }
        case "--interval-hours":
            if index + 1 < args.count, let hours = Int(args[index + 1]), hours > 0 {
                config.intervalHours = hours
                index += 1
            }
        case "--include-snapshots":
            config.includeSnapshots = true
        case "--snapshot-retention-days":
            if index + 1 < args.count, let days = Int(args[index + 1]), days >= 0 {
                config.snapshotRetentionDays = days
                index += 1
            }
        case "--confirm-snapshot-cleanup":
            if index + 1 < args.count {
                config.snapshotConfirmPhrase = args[index + 1]
                index += 1
            }
        case "--help", "-h":
            printHelp()
            exit(0)
        default:
            break
        }
        index += 1
    }

    return config
}

func printHelp() {
    print("""
SystemDataManager (macOS)

Uso:
  SystemDataManager --status [--retention-days N] [--verbose]
  SystemDataManager --clean [--dry-run|--no-dry-run] [--retention-days N] [--verbose] [--include-snapshots]
  SystemDataManager --install-daemon [--interval-hours N] [--retention-days N]
  SystemDataManager --uninstall-daemon

Opções:
  --status            Mostra o espaço que pode ser limpo (padrão).
  --clean             Executa limpeza dos diretórios configurados.
  --dry-run           Simula limpeza sem apagar arquivos (padrão no modo clean).
  --no-dry-run        Remove arquivos de fato.
  --retention-days N  Dias mínimos para limpar logs/archives (padrão: 7).
  --interval-hours N  Intervalo da automação em horas (padrão: 24).
  --include-snapshots Inclui análise/limpeza de snapshots APFS locais.
  --snapshot-retention-days N  Idade mínima dos snapshots para limpar (padrão: 7).
  --confirm-snapshot-cleanup TOKEN  Obrigatório para apagar snapshots.
                          TOKEN esperado: YES_DELETE_SNAPSHOTS
  --install-daemon    Instala automação com launchd.
  --uninstall-daemon  Remove automação e binário instalado.
  --verbose           Mostra cada item processado.
""")
}

let config = parseConfig()
let manager = SystemDataManager()
exit(manager.run(config: config))
