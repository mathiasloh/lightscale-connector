import AppKit
import ConnectorCore
import SwiftUI

// Use the property wrapper on SDKs whose standalone Command Line Tools lack the State macro plugin.
private typealias ViewState<Value> = SwiftUI.State<Value>

struct ConnectorView: View {
    @ObservedObject var model: ConnectorModel
    @ScaledMetric(relativeTo: .body) private var formLabelWidth: CGFloat = 176
    @ScaledMetric(relativeTo: .body) private var formControlWidth: CGFloat = 180
    @ScaledMetric(relativeTo: .body) private var textFieldWidth: CGFloat = 280
    @Environment(\.scenePhase) private var scenePhase
    @ViewState private var compactDetail = false
    @ViewState private var showingNewConfig = false
    @ViewState private var trashConfirmation: ExistingConfig?
    private let gutter: CGFloat = 22

    var body: some View {
        GeometryReader { proxy in
            if model.showingMaintenance {
                editor(title: "Advanced", close: { model.showingMaintenance = false }) {
                    sourceSection
                    support
                    if let status = model.status { feedback(status) }
                    if let problem = model.problem { warning(problem) }
                }
            } else if let game = model.game {
                VStack(spacing: 0) {
                    workspaceHeader(game)
                    Divider()
                    if showingNewConfig {
                        editor(title: "New Config", close: { showingNewConfig = false }) {
                            sourceSection
                            launchOptions
                            if let problem = model.problem {
                                warning(problem)
                                Button("Recheck Setup", action: model.refresh).disabled(model.sourceBusy)
                            }
                            if let setup = model.setup { connection(setup) }
                            if let status = model.status { feedback(status) }
                        }
                    } else if model.existingConfigs.isEmpty {
                        emptyConfigs
                    } else if proxy.size.width >= 820 {
                        HStack(spacing: 0) {
                            configList(compact: false).frame(width: 254)
                            Divider()
                            configDetail
                        }
                    } else if compactDetail, model.selectedConfig != nil {
                        VStack(spacing: 0) {
                            backBar("Configs") { compactDetail = false }
                            configDetail
                        }
                    } else {
                        configList(compact: true)
                    }
                }
            } else if model.executable != nil {
                ScrollView { gameSection.padding(gutter).frame(maxWidth: 620) }
                    .frame(maxWidth: .infinity)
            } else {
                emptyGame
            }
        }
        .disclosureGroupStyle(PaneDisclosureStyle())
        .frame(minWidth: 390, minHeight: 500)
        .onAppear(perform: model.refresh)
        .onChange(of: model.game) {
            compactDetail = false
            showingNewConfig = false
        }
        .onChange(of: scenePhase) { if scenePhase == .active { model.steamContextChanged() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .receive(on: RunLoop.main), perform: steamApplicationChanged)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .receive(on: RunLoop.main), perform: steamApplicationChanged)
        .sheet(item: $trashConfirmation, content: trashSheet)
        .alert("Remove this Connector config?", isPresented: $model.showingUndo, presenting: model.undo) { id in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { model.remove(id) }
        } message: { id in
            Text("Close the game first. Only the unchanged Connector file for Steam App ID \(id) will be removed. Restore Steam’s launch options and clear any matching NotProton switch manually.")
        }
        .alert("Apply these Steam launch options?", isPresented: $model.showingSteamApply, presenting: model.steamSnapshot) { _ in
            Button("Cancel", role: .cancel, action: model.cancelSteamApply)
            Button("Steam Is Quit — Apply", action: model.applySteamOptions)
        } message: { snapshot in
            Text("\(snapshot.account.label) · App ID \(snapshot.appID)\n\nQuit the game and choose Steam → Quit Steam. The Connector saves a backup first and changes only the previewed launch options. Keep Steam closed until Apply finishes: reopening it could overwrite the change.")
        }
        .alert("Run this Lightscale build?", isPresented: $model.showingBuild, presenting: model.pinned) { pin in
            Button("Cancel", role: .cancel) {}
            Button("Build This Commit") { model.buildSource(pin) }
        } message: { pin in
            Text("\(pin.request.repository) · \(pin.request.branch)\n\(pin.commit)\n\nThe Connector will fetch the four pinned submodules and run scripts/build-app.sh. The build can fetch additional dependencies and read or change files you can access. Only approve code you trust. It is not sandboxed.")
        }
    }

    private var emptyGame: some View {
        VStack(spacing: 10) {
            Image(systemName: "gamecontroller").font(.largeTitle).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Connect a Steam game").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            helper("Choose the 64-bit rendering EXE, not the game’s launcher.")
            Button("Choose Game EXE…", action: model.chooseExecutable)
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(model.sourceBusy)
                .padding(.top, 4)
            if let problem = model.problem { warning(problem) }
        }
        .multilineTextAlignment(.center)
        .padding(gutter).frame(maxWidth: 500)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var gameSection: some View {
        card("Choose the Steam app") {
            if let executable = model.executable { path(executable) }
            if model.games.count > 1 {
                Picker("Matching Steam app", selection: Binding(get: { model.game }, set: model.selectGame)) {
                    Text("Choose the associated app").tag(nil as SteamGame?)
                    ForEach(model.games, id: \.self) { match in
                        Text("\(match.name) (\(match.id))").tag(Optional(match))
                    }
                }
            }
            if let problem = model.gameProblem ?? model.problem { warning(problem) }
            ViewThatFits(in: .horizontal) {
                HStack { chooseManifest; changeGame }
                VStack(alignment: .leading) { chooseManifest; changeGame }
            }
        }.disabled(model.sourceBusy)
    }

    private var changeGame: some View { Button("Change Game EXE…", action: model.chooseExecutable) }
    private var chooseManifest: some View { Button("Choose Steam Manifest…", action: model.chooseManifest) }

    private func workspaceHeader(_ game: SteamGame) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    gameHeading(game).fixedSize()
                    Spacer(minLength: 0)
                    workspaceControls
                }
                VStack(alignment: .leading, spacing: 8) {
                    gameHeading(game)
                    workspaceControls
                }
            }
            if model.sourceBusy { ProgressView(model.sourceStage ?? "Working on source…").controlSize(.small) }
            if let problem = model.gameProblem { warning(problem) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, gutter).padding(.vertical, 10)
        .background(.bar)
    }

    private func gameHeading(_ game: SteamGame) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(game.name).font(.headline).accessibilityAddTraits(.isHeader)
            Text("\(game.executable.lastPathComponent) · Steam \(game.id)").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var workspaceControls: some View {
        HStack(spacing: 8) {
            Menu {
                changeGame
                chooseManifest
                if model.games.count > 1 {
                    Picker("Steam app", selection: Binding(get: { model.game }, set: model.selectGame)) {
                        ForEach(model.games, id: \.self) { match in
                            Text("\(match.name) (\(match.id))").tag(Optional(match))
                        }
                    }
                }
                Divider()
                Button("Recheck Configs", action: model.refresh)
            } label: {
                Label("Game", systemImage: "gamecontroller")
            }
            .accessibilityLabel("Game and config actions")
            if !model.existingConfigs.isEmpty && !showingNewConfig {
                Button(action: startNewConfig) { Label("New Config…", systemImage: "plus") }
            }
            Button { model.showingMaintenance = true } label: {
                Label("Advanced…", systemImage: "slider.horizontal.3")
            }
        }
        .labelStyle(.titleAndIcon)
        .fixedSize()
        .disabled(model.sourceBusy)
    }

    private func startNewConfig() {
        model.checked = false
        showingNewConfig = true
    }

    private func editor<Content: View>(title: String, close: @escaping () -> Void,
                                       @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            backBar("Back", action: close)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    content()
                }
                .frame(maxWidth: 670, alignment: .leading)
                .padding(gutter).frame(maxWidth: .infinity)
            }
        }
    }

    private func backBar(_ title: String, action: @escaping () -> Void) -> some View {
        HStack {
            Button(action: action) { Label(title, systemImage: "chevron.left") }
                .keyboardShortcut("[", modifiers: .command)
            Spacer()
        }
        .padding(.horizontal, gutter).padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var emptyConfigs: some View {
        ScrollView {
            VStack(spacing: 10) {
                if let problem = model.catalogProblem {
                    warning(problem)
                    Button("Recheck Configs", action: model.refresh).buttonStyle(.borderedProminent)
                } else {
                    Image(systemName: "doc").font(.largeTitle).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("No matching configs").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    helper("Create a config for this game to preview its Steam launch options.")
                    Button("New Config…", action: startNewConfig).buttonStyle(.borderedProminent)
                }
                if let status = model.existingStatus { feedback(status) }
                if let status = model.status { feedback(status) }
            }
            .multilineTextAlignment(.center)
            .padding(gutter).frame(maxWidth: 500).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .disabled(model.sourceBusy)
    }

    private func configList(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Matching configs").font(.headline).accessibilityAddTraits(.isHeader)
                helper("Choose a config to preview, not enable it.")
            }
            .padding(.horizontal, gutter).padding(.vertical, 12)
            if compact {
                List(model.existingConfigs) { config in
                    Button { select(config) } label: {
                        HStack {
                            configLabel(config)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.selectedConfig?.id == config.id ? .isSelected : [])
                    .contextMenu { trashAction(config) }
                }
                .listStyle(.inset)
            } else {
                List(selection: Binding(get: { model.selectedConfig?.id }, set: { id in
                    if let config = model.existingConfigs.first(where: { $0.id == id }) { select(config) }
                    else { model.selectExisting(nil) }
                })) {
                    ForEach(model.existingConfigs) { config in
                        configLabel(config)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .contextMenu { trashAction(config) }
                            .tag(config.id)
                    }
                }
                .listStyle(.sidebar)
                // Keep native row selection, but let the pane’s background show through.
                .scrollContentBackground(.hidden)
            }
            if let status = model.existingStatus {
                Divider()
                feedback(status).padding(.horizontal, gutter).padding(.vertical, 8)
            }
        }
        .background(.bar)
        .disabled(model.sourceBusy)
    }

    private func configLabel(_ config: ExistingConfig) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(config.name).font(.callout.weight(.medium))
            Text(config.issue == nil ? config.file.lastPathComponent : "\(config.file.lastPathComponent) · Review required")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func select(_ config: ExistingConfig) {
        model.selectExisting(config)
        compactDetail = true
    }

    @ViewBuilder private var configDetail: some View {
        if let config = model.selectedConfig {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        detailHeading(config)
                        if model.steamAccounts.count > 1 { steamAccountPicker }
                        Divider()
                        changes(config)
                        if let problem = model.steamProblem { warning(problem) }
                        if let snapshot = model.steamSnapshot { exactComparison(snapshot) }
                        if let backup = model.steamBackup {
                            helper("Backup of the previous settings file:")
                            path(backup)
                        }
                        Divider()
                        descriptorDetails(config)
                        if model.canOverrideSelectedConfig { launchOptions }
                    }
                    .frame(maxWidth: 780, alignment: .leading)
                    .padding(gutter).frame(maxWidth: .infinity, alignment: .topLeading)
                }
                steamActionBar
            }
        } else {
            ContentUnavailableView("Choose a config to preview", systemImage: "doc.text",
                                   description: Text("Selection does not change Steam or enable a NotProton switch."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detailHeading(_ config: ExistingConfig) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    helper("Previewing")
                    Text(config.name).font(.title2.weight(.semibold))
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                if let snapshot = model.steamSnapshot {
                    VStack(alignment: .leading, spacing: 3) {
                        helper(model.steamPreviewStale ? "Previously saved by Steam" : "Last saved by Steam")
                        Text(model.steamPreview?.savedConfigName ?? "No confirmed descriptor match")
                            .font(.callout.weight(.medium))
                        Text("\(snapshot.account.label) · App ID \(snapshot.appID)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu { trashAction(config) } label: {
                Label("More", systemImage: "ellipsis").labelStyle(.titleAndIcon)
            }
            .fixedSize()
            .accessibilityLabel("More actions for \(config.name)")
            .disabled(model.sourceBusy)
        }
    }

    private func trashAction(_ config: ExistingConfig) -> some View {
        Button("Move to Trash…", role: .destructive) { trashConfirmation = config }
            .disabled(!config.canTrash || model.sourceBusy)
    }

    private func trashSheet(_ config: ExistingConfig) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Move this descriptor to the Trash?").font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(config.name).font(.headline)
            code(config.file.path)
            Text("Close the game first. Only this descriptor file moves. The hook, game files, and Steam options stay as they are. Check Steam launch options and any matching NotProton switch separately.")
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { trashConfirmation = nil }.keyboardShortcut(.cancelAction)
                Button("Move to Trash", role: .destructive) {
                    trashConfirmation = nil
                    model.trash(config)
                }
                .disabled(model.sourceBusy || !config.canTrash)
            }
        }
        .padding(gutter).frame(minWidth: 340, idealWidth: 455, maxWidth: 480)
    }

    private var steamAccountPicker: some View {
        formRow("Steam account") {
            Picker("Steam account", selection: Binding(get: { model.chosenSteamAccount }, set: model.selectSteamAccount)) {
                Text("Choose a Steam account").tag(nil as UInt64?)
                ForEach(model.steamAccounts) { account in
                    Text(account.label).tag(Optional(account.id))
                }
            }
            .labelsHidden()
            .disabled(model.sourceBusy)
        }
    }

    private func changes(_ config: ExistingConfig) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(model.steamPreviewStale ? "Changes in previous preview" : "Changes")
                .font(.headline).accessibilityAddTraits(.isHeader)
            if let issue = config.issue {
                warning(issue)
            } else if let preview = model.steamPreview {
                if model.hasSteamChanges {
                    ForEach(Array(preview.changes.enumerated()), id: \.offset) { item in
                        changeLabel(item.element)
                    }
                    helper("Keeps the launcher, game arguments, and other saved tuning.")
                } else {
                    helper("The saved launch options already match this proposal.")
                }
            } else if model.steamProblem == nil {
                helper("Choose the Steam account to see the proposed changes.")
            } else {
                helper("No valid preview. Review the Steam settings message below.")
            }
        }
    }

    private func changeLabel(_ change: LaunchMerge.Change) -> some View {
        switch change {
        case .hookPath:
            Label("Update the Lightscale hook folder in WINEDLLPATH.", systemImage: "shippingbox")
        case .inlineSwitch:
            Label("Update the inline Lightscale switch for this config.", systemImage: "switch.2")
        case .overrides(let keys):
            Label("Set launch overrides: \(keys.joined(separator: ", ")).", systemImage: "slider.horizontal.3")
        case .commandPlaceholder:
            Label("Add the Steam command placeholder (%command%).", systemImage: "terminal")
        }
    }

    private func exactComparison(_ snapshot: SteamLaunchSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Exact launch options").font(.headline).accessibilityAddTraits(.isHeader)
            if model.steamPreviewStale {
                Label("Previous snapshot; reload before using this text.", systemImage: "clock.arrow.circlepath")
                    .font(.callout).foregroundStyle(.secondary)
            }
            exactPanel("Before · last saved by Steam", value: snapshot.before)
            exactPanel("After · proposed", value: model.steamPreview?.after)
        }
    }

    private func exactPanel(_ title: String, value: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let value, !value.isEmpty { code(value) }
            else if value == nil { helper("No valid proposal") }
            else { helper("Empty") }
        }
    }

    private func descriptorDetails(_ config: ExistingConfig) -> some View {
        DisclosureGroup("Descriptor and hook details") {
            detail {
                Text("Descriptor file")
                path(config.file)
                Text("NotProton switch")
                code(config.identifier)
                Text("Hook payload")
                if config.hookPaths.isEmpty { helper("No hook DLL path declared.") }
                ForEach(Array(config.hookPaths.enumerated()), id: \.offset) { item in code(item.element) }
                if let game = model.game {
                    Text("Rendering EXE")
                    path(game.executable)
                    Text("Steam installation")
                    path(game.install)
                }
                helper("Selection doesn’t enable a NotProton switch. Use one config at a time and check Rosetta and D3DMetal separately. Use only with offline games without anti-cheat.")
                if !config.canTrash {
                    helper("Review this file manually. Only an unshared file containing one Lightscale-only descriptor can be moved here.")
                }
            }
        }
    }

    private var steamActionStatus: (title: String, icon: String, detail: String?) {
        if model.steamPreviewStale {
            return ("Preview needs reloading", "clock.arrow.circlepath", "Reload and review Before and After before copying or applying. Reload does not quit Steam.")
        }
        if model.steamPreview == nil {
            if model.steamSnapshot == nil && model.steamAccounts.count > 1 && model.steamProblem == nil {
                return ("Choose a Steam account", "person.crop.circle", nil)
            }
            return ("Copy and Apply unavailable", "nosign", nil)
        }
        if !model.hasSteamChanges { return ("No changes needed", "equal.circle", nil) }
        let title: String
        switch model.steamPresence {
        case .closed:
            return ("No Steam processes detected", "power", "Apply only with the game and Steam fully quit. Keep them closed until Apply finishes.")
        case .helperOnly:
            return ("Only verified Steam ipcserver remains", "power", "This Steam helper may stay running. Keep the game and Steam client closed until Apply finishes.")
        case .blocked(let process): title = "Blocked by \(process)"
        case .unknown: title = "Steam status unknown — Apply blocked"
        }
        return (title, "exclamationmark.circle",
                "In Steam: Library → game → Properties → General → Launch Options. Paste only if the field exactly matches Before. If it differs, don’t paste; reload and review.")
    }

    private var steamActionBar: some View {
        let status = steamActionStatus
        return VStack(alignment: .leading, spacing: 7) {
            Label(status.title, systemImage: status.icon).font(.callout.weight(.semibold))
            if let detail = status.detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.status { feedback(message) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { steamButtons }
                VStack(alignment: .trailing, spacing: 6) { steamButtons }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, gutter).padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .disabled(model.sourceBusy)
    }

    @ViewBuilder private var steamButtons: some View {
        if model.steamPreviewStale {
            reloadButton.buttonStyle(.borderedProminent)
        } else {
            reloadButton
            if model.hasSteamChanges {
                if model.steamPresence.allowsApply {
                    copyButton
                    applyButton.buttonStyle(.borderedProminent)
                } else {
                    applyButton.disabled(true)
                    copyButton.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var reloadButton: some View {
        Button("Reload Preview", action: model.reloadSteamOptions)
            .help("Read the last-saved Steam launch options again. This does not quit Steam.")
            .fixedSize()
    }

    private var copyButton: some View {
        Button("Copy Merged", action: model.copyMergedSteamOptions)
            .help("Copy the exact After text. This does not write to Steam.")
            .fixedSize()
    }

    private var applyButton: some View {
        Button("Apply to Steam…", action: model.confirmSteamApply)
            .fixedSize()
    }

    private func steamApplicationChanged(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == "com.valvesoftware.steam" else { return }
        model.steamContextChanged()
    }

    private func feedback(_ message: String) -> some View {
        Label(message, systemImage: "info.circle").font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private var sourceSection: some View {
        card("Lightscale source") {
            Label(model.source == nil ? "Installed Lightscale app" : (model.source == model.installation.payload ? "Shared hook payload" : model.source!.lastPathComponent), systemImage: "shippingbox")
                .fontWeight(.semibold)
            DisclosureGroup("Source details and alternatives") {
                detail {
                    Text("Effective hook folder").font(.callout)
                    path(model.effectivePayload)
                    Text("Choose only a trusted, complete payload. File checks do not verify compatibility. Keep each custom build in a stable location; don’t replace a build in use.")
                        .foregroundStyle(.secondary)
                    DisclosureGroup("Switching an existing setup") { detail { switchInstructions } }
                    ViewThatFits(in: .horizontal) {
                        HStack { chooseSource; officialSource; sharedSource }
                        VStack(alignment: .leading) { chooseSource; officialSource; sharedSource }
                    }.disabled(model.sourceBusy)
                    Divider()
                    DisclosureGroup("Fetch and build from GitHub") { detail { githubSource } }
                }
            }
        }
    }

    private var chooseSource: some View { Button("Choose Local Source…", action: model.chooseSource) }
    private var officialSource: some View {
        Button("Use Installed App", action: model.useOfficialSource).disabled(model.source == nil)
    }
    private var sharedSource: some View {
        Button("Use Shared Payload", action: model.useSharedSource).disabled(model.source == model.installation.payload)
    }

    private var githubSource: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                formRow("GitHub owner/repo") {
                    TextField("GitHub owner/repo", text: $model.repository, prompt: Text("owner/repo"))
                        .frame(idealWidth: textFieldWidth)
                }
                formRow("Branch") {
                    TextField("Branch", text: $model.branch, prompt: Text("fix/my-branch"))
                        .frame(idealWidth: textFieldWidth)
                }
            }.disabled(model.sourceBusy || model.pinned != nil)
            if let pin = model.pinned {
                Text("\(pin.request.repository) · \(pin.request.branch)").textSelection(.enabled)
                Text("Full commit: \(pin.commit)").font(.callout.monospaced()).textSelection(.enabled)
                warning("Review this exact commit first. The build runs repository and dependency code with your permissions, not in a sandbox.")
                ViewThatFits(in: .horizontal) {
                    HStack { reviewBuild; discardFetch }
                    VStack(alignment: .leading) { reviewBuild; discardFetch }
                }.disabled(model.sourceBusy)
            } else {
                Button("Fetch Branch", action: model.fetchSource).disabled(model.sourceBusy)
            }
            if model.sourceBusy {
                ProgressView(model.sourceStage ?? "Working on source…").controlSize(.small)
            }
            if let result = model.sourceResult { Text(result).textSelection(.enabled) }
            if !model.sourceLog.isEmpty {
                DisclosureGroup("Fetch and build log") {
                    ScrollView { code(model.sourceLog) }.frame(maxHeight: 180)
                }
            }
            DisclosureGroup("Fetch and build requirements") {
                detail {
                    Text("Use a public GitHub branch, not a tag or commit ID. Fetching resolves the branch without checking it out or running its code. Building uses the displayed commit even if the branch moves.")
                    Text("Builds need Apple silicon, full Xcode 16 or later with Metal tools, Swift 6, Python 3 and Homebrew llvm and lld@21. See the README for storage and tool paths.")
                }.foregroundStyle(.secondary)
            }
        }
    }

    private var reviewBuild: some View { Button("Review and Build…") { model.showingBuild = true } }
    private var discardFetch: some View { Button("Discard Fetch", action: model.discardFetch) }

    private var launchOptions: some View {
        VStack(alignment: .leading) {
            DisclosureGroup(model.options.isEmpty ? "Launch overrides (optional)" : "Launch overrides (custom)") {
                detail {
                    helper("Overrides go in Steam’s launch options, not in Lightscale profiles. Use Lightscale setting leaves that option unchanged.")
                    option(.frameGeneration)
                    option(.mode).help("Applies when frame generation is on.")
                    option(.dlssReplacement)
                    if model.options[.dlssReplacement] == "nss" {
                        warning("NSS needs a compatible DLSS setup and installed NSS assets. Review Arm’s license and acceptable-use terms in Lightscale’s Help menu before using it.")
                    }
                    option(.displayScaling)
                    option(.hud)
                    if let problem = model.optionProblem { warning(problem) }
                    DisclosureGroup("Advanced overrides") {
                        detail {
                            option(.motionDetail).help("Applies when frame generation is on.")
                            option(.pacingBuffer).help("Applies when frame generation is on.")
                            option(.nssQuality).help("Applies when DLSS replacement uses NSS.")
                            option(.scalerSharpness).help("Applies to LS1, FSR 1, NIS and BCAS.")
                            option(.hudSize).help("Applies when the performance HUD is on.")
                        }
                    }
                    DisclosureGroup("Options managed outside the Connector") {
                        detail {
                            Text("In Lightscale: LS1’s single-pass Performance setting, per-game profiles, and FSR replacement via OptiScaler. FSR replacement changes game files; don’t add a second hook for this setup.")
                            Text("Lightscale’s own play session manages Game Mode and Cursor fix. For this setup, choose the game program here and manage the runner, graphics and GPTK in NotProton or its runner, not through launch overrides.")
                            Text("Set an FPS limit in the game for this setup. The Connector does not enable Lightscale’s normal-setup frame-rate limit.")
                        }.foregroundStyle(.secondary)
                    }
                    if !model.options.isEmpty {
                        Button("Reset Launch Overrides", action: model.resetOptions)
                    }
                }
            }
        }.disabled(model.sourceBusy)
    }

    private func option(_ setting: LaunchSetting) -> some View {
        formRow(setting.title) {
            Picker(setting.title, selection: Binding(get: { model.options[setting] }, set: { model.setOption(setting, to: $0) })) {
                Text("Use Lightscale setting").tag(nil as String?)
                ForEach(setting.choices, id: \.value) { choice in
                    Text(choice.label).tag(Optional(choice.value))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    private func formRow<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        FormRowLayout(labelWidth: formLabelWidth, minimumControlWidth: formControlWidth) {
            Text(title).accessibilityHidden(true)
            control()
        }
    }

    private func connection(_ setup: Setup) -> some View {
        card("Review and create") {
            warning("Use only with offline games without anti-cheat. Do not enable another frame-generation hook for this game at the same time.")
            if model.installed {
                Label("A Connector config already exists for this setup", systemImage: "checkmark.circle")
                if let config = model.existingConfigs.first(where: { $0.file == model.store.path(setup.game.id) && $0.identifier == setup.toggle }) {
                    Button("Preview This Config") {
                        select(config)
                        showingNewConfig = false
                    }
                }
                helper("To change its source, use Advanced → Undo or switch sources before creating a replacement.")
            } else {
                Toggle("This is the rendering EXE, and I’ve selected NotProton’s Rosetta tool (not FEX) and D3DMetal for this game.", isOn: $model.checked)
                    .disabled(model.problem != nil)
                Button("Create Config") {
                    model.create()
                    if model.installed, model.selectedConfig != nil {
                        compactDetail = true
                        showingNewConfig = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.checked || model.problem != nil)
                DisclosureGroup("Preview launch option") {
                    detail { code(setup.launchOption(options: model.options)) }
                }
            }
            DisclosureGroup("Config details") {
                detail {
                    Text("The config targets this EXE by name and requires inline opt-in. Leave its NotProton switch alone. Creating the config does not change Steam, install a game proxy, or launch the game.")
                    path(model.store.path(setup.game.id))
                    code(setup.descriptor)
                }
            }
        }.disabled(model.sourceBusy)
    }

    private var support: some View {
        card("Help and maintenance") {
            DisclosureGroup("Setup help and troubleshooting") {
                detail {
                    Text("Install Rosetta and an unmodified NotProton v1.3.0 Rosetta tool, runner and plugin host. Import your licensed Lossless.dll in Lightscale. The Connector checks prerequisites but cannot verify the game’s live settings or compatibility.")
                    if let setup = model.setup {
                        Text("After launching manually, check for this plugin and exact EXE in the NotProton log. Check a fresh Lightscale log for ‘lsfghook loaded’, ‘frame generation ready’ and generated-frame stats. A load line alone doesn’t prove frame generation is working.")
                        path(setup.game.runnerLog)
                        path(model.installation.lightscaleLog)
                    }
                    Button("Recheck Setup", action: model.refresh)
                }
            }
            DisclosureGroup("Undo or switch sources") {
                detail {
                    switchInstructions
                    if model.installedIDs.isEmpty {
                        Text("No unchanged Connector configs found.").foregroundStyle(.secondary)
                    }
                    ForEach(model.installedIDs, id: \.self) { id in
                        formRow("Steam App ID \(id)") {
                            Button("Remove Config…", role: .destructive) {
                                model.undo = id
                                model.showingUndo = true
                            }.accessibilityLabel("Remove config for Steam App ID \(id)")
                        }
                    }
                }
            }
        }.disabled(model.sourceBusy)
    }

    private var switchInstructions: some View {
        Text("Close the game. Restore your saved Steam launch options or remove only the Connector toggle, its Lightscale path, and overrides you added. Restore previous override values; preserve other path entries, wrappers, arguments and exactly one %command%. Turn off any matching NotProton switch you used. Use Remove Config in Undo or switch sources to remove the unchanged config before creating one for another source.")
            .foregroundStyle(.secondary)
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
        } label: {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
        }
    }

    private func detail<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
    }

    private func helper(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func path(_ url: URL) -> some View {
        Text(url.path).font(.callout.monospaced()).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    private func code(_ text: String) -> some View {
        Text(verbatim: text).font(.callout.monospaced()).fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Keep the disclosure row and its contents on the same pane gutter.
private struct PaneDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { configuration.isExpanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold)).frame(width: 12)
                        .accessibilityHidden(true)
                    configuration.label
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded {
                configuration.content.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Reflows the same label and control so resizing does not replace the focused view.
private struct FormRowLayout: Layout {
    let labelWidth: CGFloat
    let minimumControlWidth: CGFloat
    private let columnGap: CGFloat = 12
    private let stackedGap: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let row = measure(width: proposal.width, subviews: subviews)
        let height = row.stacked ? row.label.height + stackedGap + row.control.height : max(row.label.height, row.control.height)
        return CGSize(width: row.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let row = measure(width: bounds.width, subviews: subviews)
        let labelY = row.stacked ? bounds.minY : bounds.midY - row.label.height / 2
        let controlX = row.stacked ? bounds.minX : bounds.minX + labelWidth + columnGap
        let controlY = row.stacked ? bounds.minY + row.label.height + stackedGap : bounds.midY - row.control.height / 2
        subviews[0].place(at: CGPoint(x: bounds.minX, y: labelY), anchor: .topLeading, proposal: row.labelProposal)
        subviews[1].place(at: CGPoint(x: controlX, y: controlY), anchor: .topLeading, proposal: row.controlProposal)
    }

    private func measure(width proposedWidth: CGFloat?, subviews: Subviews) -> (
        width: CGFloat, stacked: Bool, label: CGSize, control: CGSize,
        labelProposal: ProposedViewSize, controlProposal: ProposedViewSize
    ) {
        let controlStart = labelWidth + columnGap
        let idealControlWidth = subviews[1].sizeThatFits(.unspecified).width
        let idealWidth = controlStart + max(idealControlWidth, minimumControlWidth)
        let width = proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth
        let stacked = width < controlStart + minimumControlWidth
        let labelProposal = ProposedViewSize(width: stacked ? width : labelWidth, height: nil)
        let available = stacked ? width : width - controlStart
        let controlProposal = ProposedViewSize(width: min(idealControlWidth, available), height: nil)
        return (width, stacked, subviews[0].sizeThatFits(labelProposal), subviews[1].sizeThatFits(controlProposal), labelProposal, controlProposal)
    }
}
