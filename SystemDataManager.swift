import Foundation

enum CleanMode {
    /// Cada item de primeiro nível da raiz é uma unidade (pastas apagadas inteiras).
    case topLevelItems
    /// Ficheiros regulares em qualquer nível da raiz.
    case regularFiles
    /// Bundles completos com a extensão indicada (ex.: "xcarchive"); nunca ficheiros soltos dentro deles.
    case bundles(extension: String)
}

enum CleanCategory: Hashable {
    case userCaches
    case userLogs
    case derivedData
    case simulatorCaches
    case temporaryFiles
    case archives
}

struct CleanTarget {
    let category: CleanCategory
    let name: String
    let path: String
    let minAgeDays: Int
    let mode: CleanMode
    /// Itens cujo nome comece por um destes prefixos são sempre ignorados.
    let excludedNamePrefixes: [String]
}

/// Motivo para não tocar num item ou numa categoria. Não é um erro.
enum SkipReason {
    /// EPERM: o macOS (TCC) bloqueia o acesso; resolve-se com Acesso Total ao Disco.
    case fullDiskAccess
    /// EACCES: permissões do próprio ficheiro; o Acesso Total ao Disco não ajuda.
    case permission
    case unreadable
    /// O item, ou o seu alvo, fica fora da pasta esperada.
    case unsafe
    /// A categoria aponta para uma pasta pessoal (ex.: DerivedData em symlink para ~/Documents).
    case personalFolder

    init(_ error: Error) {
        if let cleanError = error as? CleanError {
            self = cleanError.reason
            return
        }
        if let code = posixCode(of: error) {
            switch code {
            case EPERM: self = .fullDiskAccess
            case EACCES: self = .permission
            default: self = .unreadable
            }
            return
        }
        let nsError = error as NSError
        let isPermission = nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoPermissionError
        self = isPermission ? .permission : .unreadable
    }
}

struct SkippedItem {
    let path: String
    let reason: SkipReason
    let detail: String

    init(_ url: URL, _ error: Error) {
        path = url.path
        reason = SkipReason(error)
        detail = error.localizedDescription
    }

    /// Uma linha por motivo, sem caminhos (ex.: "3 itens ignorados por falta de permissão").
    static func summary(of items: [SkippedItem]) -> [String] {
        func line(_ count: Int, _ why: String) -> String? {
            guard count > 0 else { return nil }
            return "\(count) \(count == 1 ? "item ignorado" : "itens ignorados") \(why)"
        }
        return [
            line(items.filter { $0.reason == .fullDiskAccess || $0.reason == .permission }.count, "por falta de permissão"),
            line(items.filter { $0.reason == .unreadable }.count, "por não ser possível ler a data ou o conteúdo"),
            line(items.filter { $0.reason == .unsafe }.count, "por segurança")
        ].compactMap { $0 }
    }
}

/// Categoria cuja pasta não pôde ser lida ou foi recusada.
struct UnreadableTarget {
    let name: String
    let reason: SkipReason
    private let detail: String

    init(name: String, error: Error) {
        self.name = name
        reason = SkipReason(error)
        detail = error.localizedDescription
    }

    var message: String {
        switch reason {
        case .fullDiskAccess: return "Não lido: falta Acesso Total ao Disco"
        case .permission: return "Não lido: sem permissão de leitura"
        case .unreadable: return "Não foi possível ler a pasta"
        case .unsafe: return "Ignorado: aponta para uma pasta não permitida"
        case .personalFolder: return "Recusado: \(detail)"
        }
    }
}

/// Código POSIX na origem de um erro do Foundation, se existir.
func posixCode(of error: Error) -> Int32? {
    var current: NSError? = error as NSError
    while let nsError = current {
        if nsError.domain == NSPOSIXErrorDomain {
            return Int32(nsError.code)
        }
        current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    let nsError = error as NSError
    let isMissing = nsError.domain == NSCocoaErrorDomain
        && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(nsError.code)
    return isMissing ? ENOENT : nil
}

/// Item que devia ter sido apagado e continua no disco.
struct RemovalFailure {
    enum Reason: CaseIterable {
        case protected, permission, inUse, readOnlyDisk, other

        var text: String {
            switch self {
            case .protected: return "por bloqueio ou proteção do macOS"
            case .permission: return "por falta de permissão"
            case .inUse: return "por estar em uso"
            case .readOnlyDisk: return "por o disco ser só de leitura"
            case .other: return "por outro motivo"
            }
        }
    }

    let path: String
    let reason: Reason
    let detail: String

    init(_ url: URL, _ error: Error) {
        path = url.path
        detail = error.localizedDescription
        switch posixCode(of: error) {
        case EPERM: reason = .protected
        case EACCES: reason = .permission
        // ENOTEMPTY/ENOENT só chegam aqui se o conteúdo continuar a mudar depois de novas tentativas.
        case EBUSY, ETXTBSY, ENOTEMPTY, ENOENT: reason = .inUse
        case EROFS: reason = .readOnlyDisk
        default: reason = .other
        }
    }

    /// Uma linha por causa (ex.: "2 itens não apagados por falta de permissão").
    /// `examples` é o número de caminhos a mostrar em cada linha.
    static func summary(of failures: [RemovalFailure], examples: Int = 0) -> [String] {
        Reason.allCases.compactMap { reason in
            let group = failures.filter { $0.reason == reason }
            guard !group.isEmpty else { return nil }
            let line = "\(group.count) \(group.count == 1 ? "item não apagado" : "itens não apagados") \(reason.text)"
            guard examples > 0 else { return line }
            let paths = group.prefix(examples).map { ($0.path as NSString).abbreviatingWithTildeInPath }
            let rest = group.count - paths.count
            return line + ": " + paths.joined(separator: ", ") + (rest > 0 ? " e mais \(rest)" : "")
        }
    }
}

struct CleanResult {
    var scannedBytes: UInt64 = 0
    var deletedBytes: UInt64 = 0
    var deletedItems: Int = 0
    /// Itens que não foram lidos ou validados, e por isso nunca são apagados.
    var skipped: [SkippedItem] = []
    var unreadableTargets: [UnreadableTarget] = []
    /// Só falhas reais de remoção.
    var errors: [RemovalFailure] = []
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
    let reason: SkipReason

    init(_ message: String, reason: SkipReason = .unreadable) {
        self.message = message
        self.reason = reason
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
    var runNow: Bool = false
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
    private static let protectedCachePrefixes = ["com.apple.", "CloudKit", "familycircled", "FamilyCircle"]
    private static let launchAgentLabel = "com.eduardo.systemdatamanager"
    /// Únicas pastas dentro da pasta pessoal onde uma categoria pode estar.
    private static let cleanableHomeFolders = ["Library/Caches", "Library/Logs", "Library/Developer"]
    /// Recusadas também quando estão noutro disco, através de um symlink.
    private static let personalFolders = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public"]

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
        printSkipped(result, verbose: config.verbose)

        var hasErrors = false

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
        print("- Itens não apagados: \(result.errors.count)")
        printSkipped(result, verbose: config.verbose)
        printFailures(result.errors, verbose: config.verbose)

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

    private func printSkipped(_ result: CleanResult, verbose: Bool) {
        for target in result.unreadableTargets {
            print("- \(target.name): \(target.message)")
        }
        for line in SkippedItem.summary(of: result.skipped) {
            print("- \(line)")
        }
        guard !result.skipped.isEmpty else { return }
        if verbose {
            print("\nItens ignorados:")
            for item in result.skipped {
                print("- \(item.path): \(item.detail)")
            }
        } else {
            print("  (use --verbose para ver quais)")
        }
    }

    private func printFailures(_ failures: [RemovalFailure], verbose: Bool) {
        guard !failures.isEmpty else { return }
        printError("\nItens que não foi possível apagar:")
        for line in RemovalFailure.summary(of: failures, examples: verbose ? 0 : 3) {
            printError("- \(line)")
        }
        guard verbose else { return }
        for failure in failures {
            printError("  - \(failure.path): \(failure.detail)")
        }
    }

    func makeTargets(config: Config) -> [CleanTarget] {
        var targets = [
            CleanTarget(
                category: .userCaches,
                name: "Cache do usuário",
                path: "\(homeDirectory)/Library/Caches",
                minAgeDays: Self.userCachesMinAgeDays,
                mode: .topLevelItems,
                excludedNamePrefixes: Self.protectedCachePrefixes
            ),
            CleanTarget(
                category: .userLogs,
                name: "Logs antigos do usuário",
                path: "\(homeDirectory)/Library/Logs",
                minAgeDays: config.retentionDays,
                mode: .regularFiles,
                excludedNamePrefixes: []
            ),
            CleanTarget(
                category: .derivedData,
                name: "Xcode DerivedData",
                path: "\(homeDirectory)/Library/Developer/Xcode/DerivedData",
                minAgeDays: 0,
                mode: .topLevelItems,
                excludedNamePrefixes: []
            ),
            CleanTarget(
                category: .simulatorCaches,
                name: "Simulator Caches",
                path: "\(homeDirectory)/Library/Developer/CoreSimulator/Caches",
                minAgeDays: 0,
                mode: .topLevelItems,
                excludedNamePrefixes: []
            ),
            CleanTarget(
                category: .temporaryFiles,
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
                    category: .archives,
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

    func scanTarget(_ target: CleanTarget, result: inout CleanResult, dryRun: Bool, verbose: Bool) {
        let expandedPath = (target.path as NSString).expandingTildeInPath

        // A raiz pode ser um symlink (ex.: DerivedData movido para um disco externo). Tudo o que se
        // segue usa o caminho real, porque listar o próprio symlink falha mesmo com permissão.
        let canonicalRoot: String
        do {
            canonicalRoot = try canonicalPath(expandedPath)
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: canonicalRoot, isDirectory: &isDir), isDir.boolValue else {
                return
            }
            try validateRoot(canonicalRoot)
            // Verifica já o acesso à raiz, para distinguir uma categoria ilegível de itens ilegíveis.
            _ = try fileManager.contentsOfDirectory(atPath: canonicalRoot)
        } catch let error as POSIXError where error.code == .ENOENT {
            return
        } catch {
            result.unreadableTargets.append(UnreadableTarget(name: target.name, error: error))
            return
        }

        if verbose {
            print("[\(dryRun ? "DRY-RUN" : "CLEAN")] \(target.name): \(expandedPath)")
        }

        let items: [URL]
        do {
            items = try itemsToClean(for: target, rootPath: canonicalRoot, skipped: &result.skipped)
                .filter { !isSystemProtected($0) }
        } catch {
            result.unreadableTargets.append(UnreadableTarget(name: target.name, error: error))
            return
        }

        for url in items {
            let size: UInt64
            do {
                try validateInsideRoot(url, canonicalRoot: canonicalRoot)
                size = try sizeOfItem(at: url)
                // Revalidar imediatamente antes de apagar para reduzir a janela de corrida.
                if !dryRun {
                    try validateInsideRoot(url, canonicalRoot: canonicalRoot)
                }
            } catch {
                // O que não se consegue ler ou validar nunca é apagado.
                result.skipped.append(SkippedItem(url, error))
                continue
            }

            result.scannedBytes += size
            if !dryRun {
                do {
                    guard try removeItem(at: url, canonicalRoot: canonicalRoot) else { continue }
                } catch {
                    result.errors.append(RemovalFailure(url, error))
                    // Uma pasta pode ter sido apagada só em parte: conta o que foi mesmo libertado.
                    if let remaining = try? sizeOfItem(at: url), remaining < size {
                        result.deletedBytes += size - remaining
                    }
                    continue
                }
                result.deletedBytes += size
            }
            result.deletedItems += 1

            if verbose {
                let action = dryRun ? "elegível" : "removido"
                print("  - \(url.path) (\(format(bytes: size))) [\(action)]")
            }
        }

        // O que entretanto desapareceu não ficou por limpar.
        result.skipped.removeAll { isMissing($0.path) }
    }

    /// Apaga o item; devolve `false` se ele já não existia. Volta a tentar se o conteúdo
    /// mudar durante a remoção (outra app a criar ou a apagar ficheiros na mesma pasta).
    private func removeItem(at url: URL, canonicalRoot: String) throws -> Bool {
        var attemptsLeft = 3
        while true {
            do {
                try fileManager.removeItem(at: url)
                return true
            } catch {
                if isMissing(url.path) {
                    return false
                }
                attemptsLeft -= 1
                let code = posixCode(of: error)
                guard attemptsLeft > 0, code == ENOENT || code == ENOTEMPTY else { throw error }
                try validateInsideRoot(url, canonicalRoot: canonicalRoot)
            }
        }
    }

    private func isMissing(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) != 0 && errno == ENOENT
    }

    /// Pastas e ficheiros que o macOS marca como não removíveis (ex.: as pastas dos seus serviços
    /// no diretório temporário, com "sunlnk"). Nem o Acesso Total ao Disco permite apagá-los.
    private func isSystemProtected(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return info.st_flags & UInt32(SF_NOUNLINK | SF_IMMUTABLE | SF_APPEND | SF_RESTRICTED) != 0
    }

    /// Lista os itens elegíveis. Falhas ao ler a raiz são propagadas; falhas por item
    /// são registadas em `skipped` e o item é ignorado (nunca tratado como antigo).
    private func itemsToClean(for target: CleanTarget, rootPath: String, skipped: inout [SkippedItem]) throws -> [URL] {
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
                    skipped.append(SkippedItem(url, error))
                }
            }
            return items

        case .regularFiles:
            let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey]
            var enumerationSkips: [SkippedItem] = []
            guard let enumerator = fileManager.enumerator(at: rootURL, includingPropertiesForKeys: Array(resourceKeys), options: [.skipsHiddenFiles], errorHandler: { failedURL, error in
                enumerationSkips.append(SkippedItem(failedURL, error))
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
                    skipped.append(SkippedItem(fileURL, error))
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
                    skipped.append(SkippedItem(fileURL, CleanError("data de modificação indisponível")))
                    continue
                }
                if modDate < cutoff {
                    items.append(fileURL)
                }
            }
            skipped.append(contentsOf: enumerationSkips)
            return items

        case .bundles(let bundleExtension):
            let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey]
            var enumerationSkips: [SkippedItem] = []
            guard let enumerator = fileManager.enumerator(at: rootURL, includingPropertiesForKeys: Array(resourceKeys), options: [.skipsHiddenFiles], errorHandler: { failedURL, error in
                enumerationSkips.append(SkippedItem(failedURL, error))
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
                    skipped.append(SkippedItem(url, error))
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
                    skipped.append(SkippedItem(url, error))
                }
            }
            skipped.append(contentsOf: enumerationSkips)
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
        guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: [], errorHandler: { _, error in
            enumerationError = error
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

    private func canonicalPath(_ path: String) throws -> String {
        guard let resolved = realpath(path, nil) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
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

    /// Identifica uma pasta independentemente do caminho usado. Comparar texto não chega: a mesma
    /// pasta pode ser alcançada, por exemplo, por /Users/x e por /System/Volumes/Data/Users/x.
    private struct FileIdentity: Hashable {
        let device: dev_t
        let inode: ino_t

        init(_ path: String, followingSymlink: Bool = true) throws {
            var info = stat()
            guard (followingSymlink ? stat(path, &info) : lstat(path, &info)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    /// Identidade da pasta, seguida das de todas as pastas que a contêm, até "/".
    private func identityChain(_ path: String) throws -> [FileIdentity] {
        var current = try canonicalPath(path)
        var chain = [try FileIdentity(current)]
        while current != "/" {
            current = (current as NSString).deletingLastPathComponent
            chain.append(try FileIdentity(current))
        }
        return chain
    }

    /// Devolve `nil` se o ficheiro não existir; as restantes falhas são propagadas.
    private func ifExists<T>(_ body: () throws -> T) throws -> T? {
        do {
            return try body()
        } catch let error as POSIXError where error.code == .ENOENT {
            return nil
        }
    }

    /// Recusa raízes cujo caminho real seja um volume inteiro, uma pasta que contenha a pasta pessoal,
    /// ou uma pasta pessoal. Destinos noutros discos (ex.: DerivedData num SSD externo) são aceites.
    private func validateRoot(_ canonicalRoot: String) throws {
        let isVolume = try URL(fileURLWithPath: canonicalRoot).resourceValues(forKeys: [.isVolumeKey]).isVolume
        let root = try identityChain(canonicalRoot)
        let home = try identityChain(homeDirectory)
        guard isVolume != true, !home.dropFirst().contains(root[0]) else {
            throw CleanError("a raiz resolve para \(canonicalRoot)", reason: .unsafe)
        }

        let displayPath = (canonicalRoot as NSString).abbreviatingWithTildeInPath
        let personalFolderError = CleanError("aponta para uma pasta pessoal (\(displayPath))", reason: .personalFolder)

        if let homeIndex = root.firstIndex(of: home[0]) {
            // Sem seguir symlinks: se ~/Library/Caches apontar para ~/Documents, o destino não passa a ser permitido.
            let cleanable = try Self.cleanableHomeFolders.compactMap { folder in
                try ifExists { try FileIdentity("\(homeDirectory)/\(folder)", followingSymlink: false) }
            }
            guard root[..<homeIndex].contains(where: cleanable.contains) else {
                throw personalFolderError
            }
        }

        for folder in Self.personalFolders {
            guard let personal = try ifExists({ try identityChain("\(homeDirectory)/\(folder)") }) else { continue }
            guard !root.contains(personal[0]), !personal.contains(root[0]) else {
                throw personalFolderError
            }
        }
    }

    /// Garante que o item (e, se for symlink, o seu alvo resolvido) fica dentro da raiz esperada.
    private func validateInsideRoot(_ url: URL, canonicalRoot: String) throws {
        let parentPath = url.deletingLastPathComponent().path
        guard isPath(try canonicalPath(parentPath), inside: canonicalRoot, allowEqual: true) else {
            throw CleanError("diretório pai resolve para fora da raiz \(canonicalRoot)", reason: .unsafe)
        }
        let resolved = try canonicalPath(url.path)
        guard isPath(resolved, inside: canonicalRoot, allowEqual: false) else {
            throw CleanError("alvo resolvido \(resolved) fica fora da raiz \(canonicalRoot)", reason: .unsafe)
        }
    }

    private func sizeOfItem(at url: URL) throws -> UInt64 {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey])

        if values.isDirectory == true {
            var total: UInt64 = 0
            var enumerationError: Error?
            guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .totalFileAllocatedSizeKey], options: [.skipsHiddenFiles], errorHandler: { _, error in
                // Ficheiros que desaparecem a meio da contagem já não ocupam espaço.
                if posixCode(of: error) == ENOENT { return true }
                enumerationError = error
                return false
            }) else {
                throw CleanError("não foi possível calcular o tamanho")
            }

            for case let childURL as URL in enumerator {
                let childValues: URLResourceValues
                do {
                    childValues = try childURL.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
                } catch where posixCode(of: error) == ENOENT {
                    continue
                }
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

    func format(bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }

    func processSnapshots(dryRun: Bool, retentionDays: Int, verbose: Bool, allowDelete: Bool) -> SnapshotCleanResult {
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
        let plistPath = "\(launchAgentDir)/\(Self.launchAgentLabel).plist"

        do {
            try fileManager.createDirectory(atPath: launchAgentDir, withIntermediateDirectories: true)
            try fileManager.createDirectory(atPath: appSupportDir, withIntermediateDirectories: true)

            // Bundle.main e não argv[0], que não traz o caminho quando o comando é encontrado através do PATH.
            guard let executableURL = Bundle.main.executableURL else {
                throw CleanError("não foi possível determinar o caminho do executável")
            }
            let currentExecutable = executableURL.resolvingSymlinksInPath().path
            let currentIdentity = try FileIdentity(currentExecutable)
            let installedIdentity = try ifExists { try FileIdentity(binaryPath) }

            // Reinstalação a partir da cópia instalada: apagar o destino apagaria também a origem.
            let alreadyInstalled = installedIdentity == currentIdentity
            if !alreadyInstalled {
                if installedIdentity != nil {
                    try fileManager.removeItem(atPath: binaryPath)
                }
                try fileManager.copyItem(atPath: currentExecutable, toPath: binaryPath)
            }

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
            if alreadyInstalled {
                print("O binário instalado é o que está em execução: não foi copiado, só a configuração foi atualizada.")
            }
            print("Execução agendada a cada \(max(1, config.intervalHours)) hora(s).")
            guard loadCode == 0 else {
                printError("Arquivo criado, mas não foi possível carregar com launchctl automaticamente (código \(loadCode)).")
                return ExitCode.partialErrors
            }
            print("launchd carregado com sucesso.")

            guard config.runNow else {
                print("Nenhuma limpeza foi executada agora; a primeira será dentro de \(max(1, config.intervalHours)) hora(s).")
                return ExitCode.success
            }
            let startCode = runLaunchctl(["start", Self.launchAgentLabel])
            guard startCode == 0 else {
                printError("Automação instalada, mas não foi possível iniciar a limpeza imediata (código \(startCode)).")
                return ExitCode.partialErrors
            }
            print("Limpeza imediata iniciada em segundo plano (--run-now). Resultado em: \(homeDirectory)/Library/Logs/SystemDataManager.log")
            return ExitCode.success
        } catch {
            printError("Falha ao instalar automação: \(error.localizedDescription)")
            return ExitCode.partialErrors
        }
    }

    private func uninstallDaemon() -> Int32 {
        let plistPath = "\(homeDirectory)/Library/LaunchAgents/\(Self.launchAgentLabel).plist"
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

    /// RunAtLoad fica desligado: com ele, o launchd limparia logo ao instalar e em cada início de sessão.
    private func makeLaunchAgentPlist(binaryPath: String, retentionDays: Int, intervalHours: Int, includeArchives: Bool) -> String {
        let archivesArgument = includeArchives ? "\n        <string>--include-archives</string>" : ""
        return """
<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
    <key>Label</key>
    <string>\(Self.launchAgentLabel)</string>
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
    <false/>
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
        case "--run-now":
            config.runNow = true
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
  SystemDataManager --install-daemon [--interval-hours N] [--retention-days N] [--include-archives] [--run-now]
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
  --install-daemon    Instala automação com launchd. Não limpa de imediato: a primeira limpeza
                      real acontece ao fim do primeiro intervalo.
  --run-now           Com --install-daemon, executa também uma limpeza real logo após instalar.
  --uninstall-daemon  Remove automação e binário instalado.
  --verbose           Mostra cada item processado e cada item ignorado.

Notas:
  ~/Library/Caches: só itens com pelo menos 3 dias (considerando todo o conteúdo);
  com.apple.*, CloudKit, familycircled e FamilyCircle são sempre excluídos.
  Categorias que apontem (symlink) para uma pasta pessoal, ex.: ~/Documents, são recusadas;
  destinos num disco externo são aceites.
  Itens sem permissão ou ilegíveis são ignorados, nunca apagados, e não contam como erro.

Códigos de saída:
  0  Sucesso.
  1  Concluído com erros parciais, ex.: falha ao remover um item (detalhes em stderr).
  2  Argumento inválido ou desconhecido.
""")
}

// A app gráfica compila este ficheiro com -D GUI e fornece o seu próprio ponto de entrada (@main).
// O parser rejeita expressões de nível superior mesmo num #if inativo, daí o exit estar numa declaração.
#if !GUI
let config = parseConfig()
let manager = SystemDataManager()
let cliExit: Never = exit(manager.run(config: config))
#endif
