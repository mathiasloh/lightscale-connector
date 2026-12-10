import AppKit
import ConnectorCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct ConnectorApp: App {
    @StateObject private var model = ConnectorModel()

    var body: some Scene {
        Window("Lightscale Connector", id: "connector") {
            ConnectorView(model: model)
        }
        .defaultSize(width: 960, height: 680)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Help and Maintenance…") { model.showingMaintenance = true }
                    .disabled(model.sourceBusy)
            }
        }
    }
}

@MainActor
final class ConnectorModel: ObservableObject {
    let installation = Installation(home: FileManager.default.homeDirectoryForCurrentUser)
    var store: ConfigStore { ConfigStore(folder: installation.plugins) }

    @Published private(set) var source: URL?
    var effectivePayload: URL { installation.payload(for: source) }
    @Published var repository = ""
    @Published var branch = ""
    @Published var showingBuild = false
    @Published private(set) var pinned: PinnedSource?
    @Published private(set) var sourceBusy = false
    @Published private(set) var sourceResult: String?
    @Published private(set) var sourceStage: String?
    @Published private(set) var sourceLog = ""
    private var sourceBuild: SourceBuild { SourceBuild(home: installation.home) }
    private var buildProgress: SourceBuild.Progress {
        { [weak self] update in await self?.updateSource(update) }
    }

    private func updateSource(_ update: SourceBuild.Update) {
        switch update {
        case .stage(let stage):
            sourceStage = stage
            logSource(stage)
        case .output(let output):
            logSource(output)
        }
    }

    private func logSource(_ step: String) {
        sourceLog += step + "\n"
    }

    func fetchSource() {
        guard !sourceBusy, pinned == nil else { return }
        sourceResult = nil
        sourceStage = nil
        sourceLog = ""
        let request: GitHubBranch
        do { request = try GitHubBranch(repository: repository, branch: branch) }
        catch { sourceResult = error.localizedDescription; return }
        sourceBusy = true
        let builder = sourceBuild
        let progress = buildProgress
        let work = Task.detached { try await builder.fetch(request, progress: progress) }
        Task {
            defer { sourceBusy = false }
            do {
                pinned = try await work.value
                sourceResult = "Branch fetched. Nothing has been built or selected."
            } catch {
                logSource(error.localizedDescription)
                sourceResult = "Fetch failed. The effective source is unchanged. See the log for details."
            }
        }
    }

    func discardFetch() {
        guard !sourceBusy, let pin = pinned else { return }
        pinned = nil
        sourceBusy = true
        sourceStage = "Discarding the staged fetch …"
        let builder = sourceBuild
        let work = Task.detached { try builder.discard(pin) }
        Task {
            defer { sourceBusy = false }
            do {
                try await work.value
                sourceResult = "Fetch discarded."
            } catch {
                logSource(error.localizedDescription)
                sourceResult = "Could not remove the staged fetch. The effective source is unchanged."
            }
        }
    }

    func buildSource(_ approved: PinnedSource) {
        guard !sourceBusy, pinned == approved else { return }
        pinned = nil
        sourceBusy = true
        sourceResult = nil
        sourceStage = nil
        let builder = sourceBuild
        let progress = buildProgress
        let work = Task.detached { try await builder.build(approved, progress: progress) }
        Task {
            defer { sourceBusy = false }
            do {
                source = try await work.value
                refresh()
                sourceResult = "Built and selected commit \(approved.commit). No config was created and nothing was launched."
            } catch {
                logSource(error.localizedDescription)
                sourceResult = "Build failed. The effective source is unchanged. See the log for details."
            }
        }
    }

    @Published private(set) var executable: URL?
    @Published private(set) var games: [SteamGame] = []
    @Published private(set) var game: SteamGame?
    @Published private(set) var gameProblem: String?
    @Published private(set) var setup: Setup?
    @Published private(set) var installed = false
    @Published private(set) var installedIDs: [UInt32] = []
    @Published var checked = false
    @Published private(set) var options = LaunchOptions()
    @Published private(set) var optionProblem: String?
    @Published private(set) var problem: String?
    @Published private(set) var status: String?
    @Published var undo: UInt32?
    @Published var showingUndo = false
    @Published var showingMaintenance = false
    @Published private(set) var existingConfigs: [ExistingConfig] = []
    @Published private(set) var selectedConfig: ExistingConfig?
    @Published private(set) var catalogProblem: String?
    @Published private(set) var existingStatus: String?

    private var steamStore: SteamLaunchStore { SteamLaunchStore(home: installation.home) }
    @Published private(set) var steamAccounts: [SteamAccount] = []
    @Published private(set) var chosenSteamAccount: UInt64?
    @Published private(set) var steamSnapshot: SteamLaunchSnapshot?
    @Published private(set) var steamPreview: LaunchMerge.Preview?
    @Published private(set) var steamProblem: String?
    @Published private(set) var steamPreviewStale = false
    @Published private(set) var steamPresence = SteamLaunchStore.SteamPresence.unknown

    var canOverrideSelectedConfig: Bool {
        guard installed, let setup, let selectedConfig, selectedConfig.launch != nil else { return false }
        return selectedConfig.file == store.path(setup.game.id) && selectedConfig.identifier == setup.toggle
    }

    var hasSteamChanges: Bool {
        guard let steamSnapshot, let steamPreview else { return false }
        return !steamSnapshot.before.utf8.elementsEqual(steamPreview.after.utf8)
    }
    @Published private(set) var steamBackup: URL?
    @Published var showingSteamApply = false
    private var pendingSteamApply: (SteamLaunchSnapshot, String)?

    func selectExisting(_ config: ExistingConfig?) {
        selectedConfig = config
        checked = false
        status = nil
        existingStatus = nil
        reloadSteamOptions()
    }

    func selectSteamAccount(_ account: UInt64?) {
        chosenSteamAccount = account
        reloadSteamOptions()
    }

    func reloadSteamOptions() {
        cancelSteamApply()
        steamSnapshot = nil
        steamAccounts = []
        steamPreview = nil
        steamProblem = nil
        steamPreviewStale = false
        steamPresence = .unknown
        steamBackup = nil
        status = nil
        guard let game, selectedConfig != nil else { return }
        do {
            steamAccounts = try steamStore.accounts()
            if let chosenSteamAccount, !steamAccounts.contains(where: { $0.id == chosenSteamAccount }) {
                self.chosenSteamAccount = nil
                throw Problem("The selected Steam account is no longer listed. Review the account and reload.")
            }
            guard steamAccounts.count == 1 || chosenSteamAccount != nil else { return }
            steamSnapshot = try steamStore.read(appID: game.id, accountID: chosenSteamAccount)
            updateSteamMerge()
            updateSteamPresence()
        } catch { steamProblem = error.localizedDescription }
    }

    private func mergeSteamOptions(_ snapshot: SteamLaunchSnapshot) throws -> LaunchMerge.Preview {
        guard let game, snapshot.appID == game.id else { throw Problem("The selected game changed. Reload launch options.") }
        let verified = try SteamGame(manifest: game.manifest, executable: game.executable)
        let configs = try store.existingConfigs(for: verified, installation: installation)
        let knownHooks = configs.flatMap(\.hookPaths).filter { ($0 as NSString).lastPathComponent == "lsfghook.dll" }
            .map { URL(fileURLWithPath: $0) }
        guard let config = selectedConfig,
              let match = configs.first(where: { $0.isSameDescriptor(as: config) }), let launch = match.launch else {
            throw Problem("The descriptor, payload or conflict status changed. Recheck and choose a config again.")
        }
        try installation.check(payload: launch.dll.deletingLastPathComponent())
        if canOverrideSelectedConfig {
            guard let setup, setup.game == verified, try store.isInstalled(setup) else {
                throw Problem("Can't verify the installed Connector descriptor. Recheck configs before merging.")
            }
            return try LaunchMerge.preview(snapshot.before, setup: setup, options: options,
                                           knownHooks: knownHooks, home: installation.home, configs: configs)
        }
        return try LaunchMerge.preview(snapshot.before, launch: launch, knownHooks: knownHooks,
                                       home: installation.home, configs: configs)
    }

    private func updateSteamMerge() {
        guard let steamSnapshot, !steamPreviewStale else { return }
        cancelSteamApply()
        steamPreview = nil
        steamProblem = nil
        steamBackup = nil
        guard selectedConfig?.launch != nil else { return }
        do { steamPreview = try mergeSteamOptions(steamSnapshot) }
        catch { steamProblem = error.localizedDescription }
    }

    private func updateSteamPresence() {
        guard steamSnapshot != nil else { return }
        steamPresence = (try? SteamLaunchStore.detectSteamPresence()) ?? .unknown
    }

    @discardableResult
    private func recheckSteamPreview(_ snapshot: SteamLaunchSnapshot) -> Bool {
        guard !steamPreviewStale else { return false }
        do { try steamStore.recheck(snapshot); return true }
        catch {
            markSteamPreviewStale(error)
            return false
        }
    }

    func steamContextChanged() {
        if let steamSnapshot { recheckSteamPreview(steamSnapshot) }
        updateSteamPresence()
    }

    private func markSteamPreviewStale(_ error: Error) {
        cancelSteamApply()
        steamPreviewStale = true
        status = nil
        steamProblem = error.localizedDescription
    }

    private func verifiedSteamProposal(_ snapshot: SteamLaunchSnapshot, merged: String) -> Bool {
        guard recheckSteamPreview(snapshot) else { return false }
        do {
            guard try mergeSteamOptions(snapshot).after.utf8.elementsEqual(merged.utf8) else {
                throw Problem("The Lightscale settings changed. Reload and review the new launch options.")
            }
            return true
        } catch {
            markSteamPreviewStale(error)
            return false
        }
    }

    func copyMergedSteamOptions() {
        guard !sourceBusy, hasSteamChanges, let snapshot = steamSnapshot, let merged = steamPreview?.after,
              verifiedSteamProposal(snapshot, merged: merged) else { return }
        steamProblem = nil
        copy(merged)
    }

    func confirmSteamApply() {
        guard !sourceBusy, hasSteamChanges, let snapshot = steamSnapshot, let merged = steamPreview?.after,
              verifiedSteamProposal(snapshot, merged: merged) else { return }
        updateSteamPresence()
        guard steamPresence.allowsApply else { return }
        pendingSteamApply = (snapshot, merged)
        showingSteamApply = true
    }

    func cancelSteamApply() {
        showingSteamApply = false
        pendingSteamApply = nil
    }

    func applySteamOptions() {
        guard !sourceBusy, let (snapshot, merged) = pendingSteamApply else { return }
        cancelSteamApply()
        guard verifiedSteamProposal(snapshot, merged: merged) else { return }
        status = nil
        do {
            let backup = try steamStore.apply(snapshot, merged: merged)
            reloadSteamOptions()
            steamBackup = backup
            status = "Applied and verified on disk. You may reopen Steam."
        } catch let error as SteamLaunchStore.StalePreview {
            markSteamPreviewStale(error)
        } catch {
            // Preserve write/readback errors, including the recovery path, even if the snapshot is now invalid.
            if (try? steamStore.recheck(snapshot)) == nil { markSteamPreviewStale(error) }
            else { steamProblem = error.localizedDescription }
            updateSteamPresence()
        }
    }

    func trash(_ config: ExistingConfig) {
        do {
            try store.moveToTrash(config)
            refresh()
            existingStatus = "Moved \(config.file.lastPathComponent) to the Trash. Check Steam launch options and NotProton switches separately."
        } catch {
            refresh()
            existingStatus = error.localizedDescription
        }
    }

    private func refreshExisting() {
        existingConfigs = []
        catalogProblem = nil
        existingStatus = nil
        do {
            guard let game else { selectedConfig = nil; return }
            let verified = try SteamGame(manifest: game.manifest, executable: game.executable)
            existingConfigs = try store.existingConfigs(for: verified, installation: installation)
            if let selectedConfig {
                self.selectedConfig = existingConfigs.first { $0.isSameDescriptor(as: selectedConfig) }
            }
        } catch {
            selectedConfig = nil
            catalogProblem = error.localizedDescription
        }
    }

    func setOption(_ setting: LaunchSetting, to value: String?) {
        do {
            try options.set(setting, to: value)
            optionProblem = nil
            status = nil
            updateSteamMerge()
        } catch { optionProblem = error.localizedDescription }
    }

    func resetOptions() {
        options = LaunchOptions()
        optionProblem = nil
        status = nil
        updateSteamMerge()
    }

    func remove(_ id: UInt32) {
        do {
            try store.remove(id)
            refresh()
            status = "Removed config for Steam App ID \(id). Restore the Steam launch options separately."
        } catch { problem = error.localizedDescription }
    }

    func chooseSource() {
        let panel = NSOpenPanel()
        panel.message = "Choose a trusted built Lightscale.app or complete hook folder."
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        source = url
        refresh()
    }

    func useOfficialSource() {
        source = nil
        refresh()
    }

    func useSharedSource() {
        source = installation.payload
        refresh()
    }

    func chooseExecutable() {
        let panel = NSOpenPanel()
        panel.message = "Choose the 64-bit Windows game executable."
        if let exe = UTType(filenameExtension: "exe") { panel.allowedContentTypes = [exe] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        executable = nil
        games = []
        game = nil
        setup = nil
        selectExisting(nil)
        refreshExisting()
        installed = false
        checked = false
        resetOptions()
        do {
            try SteamGame.checkExecutable(url)
            executable = url
            games = try SteamGame.matches(for: url)
            if games.count == 1 { game = games.first }
            refresh()
        } catch { problem = error.localizedDescription }
    }

    func selectGame(_ match: SteamGame?) {
        if match != game {
            resetOptions()
            selectExisting(nil)
        }
        game = match
        refresh()
    }

    func chooseManifest() {
        guard let executable else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose appmanifest_<AppID>.acf in the Steam library’s steamapps folder."
        if let acf = UTType(filenameExtension: "acf") { panel.allowedContentTypes = [acf] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let match = try SteamGame(manifest: url, executable: executable)
            if !games.contains(match) { games.append(match) }
            selectGame(match)
        } catch { gameProblem = error.localizedDescription }
    }

    func refresh() {
        setup = nil
        installed = false
        checked = false
        status = nil
        problem = nil
        gameProblem = nil
        refreshExisting()
        defer { reloadSteamOptions() }
        do {
            installedIDs = try store.installedIDs()
            guard let game else {
                if executable != nil, games.isEmpty {
                    problem = "No installed Steam manifest matches that file. Choose its manifest explicitly or recheck the executable."
                }
                return
            }
            let verified = try SteamGame(manifest: game.manifest, executable: game.executable)
            let payload = effectivePayload
            let candidate = try Setup(game: verified, payload: payload)
            try installation.check(payload: payload)
            installed = try store.isInstalled(candidate)
            setup = candidate
        } catch { problem = error.localizedDescription }
    }

    func create() {
        guard checked, let setup else { return }
        do {
            let verified = try SteamGame(manifest: setup.game.manifest, executable: setup.game.executable)
            let payload = effectivePayload
            let current = try Setup(game: verified, payload: payload)
            guard current == setup else { throw Problem("The game setup or payload path changed. Recheck before creating the config.") }
            try installation.check(payload: payload)
            try store.install(current)
            refresh()
            if installed {
                let path = store.path(current.game.id)
                selectExisting(existingConfigs.first { $0.file == path && $0.identifier == current.toggle })
                status = "Config created. It does not opt in until you update the Steam launch options."
            }
        } catch { problem = error.localizedDescription }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(text, forType: .string) {
            status = "Copied. Nothing has been written to Steam."
        } else {
            status = "Couldn’t copy to the clipboard. Select and copy the text instead."
        }
    }
}
