import SwiftUI

struct SettingsView: View {
    @AppStorage("customServerURL") private var customServerURL = ""
    @AppStorage(DashboardCardPreferences.modeStorageKey) private var deckModeRaw = DashboardDeckMode.all.rawValue
    @AppStorage(DashboardCardPreferences.selectedStorageKey) private var selectedCardsRaw = DashboardCardPreferences.defaultSelectedRaw
    @AppStorage(DashboardCardPreferences.orderStorageKey) private var cardOrderRaw = DashboardCardPreferences.defaultOrderRaw
    @AppStorage(GaitProfileOverrides.formStorageKey) private var gaitFormRaw = "auto"
    @AppStorage(GaitProfileOverrides.buildStorageKey) private var gaitBuildRaw = "auto"
    @AppStorage(GaitProfileOverrides.heightStorageKey) private var gaitHeightRaw: Double = 0
    @AppStorage(GaitProfileOverrides.weightStorageKey) private var gaitWeightRaw: Double = 0
    @EnvironmentObject private var serverDiscoveryManager: ServerDiscoveryManager
    @EnvironmentObject private var healthQueryManager: HealthQueryManager
    @EnvironmentObject private var syncEngine: SyncEngine
    @EnvironmentObject private var extensionStore: ExtensionStore
    
    @State private var apiKey: String = ServerResolver.loadApiKey()
    @State private var draftCustomServerURL: String = ""
    @State private var apiKeySaveError: String?
    @State private var apiKeyPersistTask: Task<Void, Never>?
    @State private var hasUnflushedApiKey = false
    @State private var isRevealingApiKey = false
    @State private var isShowingQRScanner = false
    @State private var isShowingCardPicker = false
    @State private var isShowingGaitProfile = false
    @State private var isShowingResetConfirmation = false
    @State private var connectionStatusMessage: String?
    @State private var connectionStatusSuccess = false
    @State private var isTestingConnection = false
    @State private var testConnectionTask: Task<Void, Never>?
    @State private var testConnectionGuard = FetchGenerationGuard()
    @State private var pinResetTrigger = 0
    
    @State private var approvedServers: [String] = ServerResolver.approvedServers()
    
    var body: some View {
        Form {
            Section(header: Text("Authentication"), footer: Text("The API key shared with your local server (stored in Keychain).")) {
                HStack {
                    if isRevealingApiKey {
                        TextField("API Key", text: $apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .onSubmit { flushApiKeyIfNeeded() }
                    } else {
                        SecureField("API Key", text: $apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .onSubmit { flushApiKeyIfNeeded() }
                    }
                    Button(action: { isRevealingApiKey.toggle() }) {
                        Image(systemName: isRevealingApiKey ? "eye.slash" : "eye")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                    Button(action: { isShowingQRScanner = true }) {
                        Image(systemName: "qrcode.viewfinder")
                            .foregroundColor(.blue)
                    }
                    .buttonStyle(.borderless)
                }

                if let apiKeySaveError {
                    Label(apiKeySaveError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(.red)
                }

                if let resolvedURL = ServerResolver.resolve(
                    override: customServerURL,
                    discovered: serverDiscoveryManager.activeServerURL
                ), !apiKey.isEmpty {
                    Button(action: {
                        startTestConnection(url: resolvedURL)
                    }) {
                        HStack {
                            Text("Test Connection")
                            Spacer()
                            if isTestingConnection {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTestingConnection)
                }

                if let status = connectionStatusMessage {
                    Label(
                        status,
                        systemImage: connectionStatusSuccess ? "checkmark.circle.fill" : "xmark.octagon.fill"
                    )
                    .font(.caption)
                    .foregroundColor(connectionStatusSuccess ? .green : .red)
                }
            }
            
            Section(header: Text("Approved Servers"), footer: Text("Automatically sync when discovering these Bonjour servers.")) {
                if approvedServers.isEmpty {
                    Text("No servers approved yet.")
                        .foregroundColor(.secondary)
                        .italic()
                } else {
                    ForEach(approvedServers, id: \.self) { server in
                        Text(server)
                    }
                    .onDelete { indexSet in
                        // Drop the pinned certificate too, so re-approving a server with a
                        // rotated cert works instead of failing the pin check forever.
                        for index in indexSet {
                            if let host = URL(string: approvedServers[index])?.host {
                                let targetHost = ServerResolver.canonicalHost(host)
                                ServerTrustStore.shared.forget(host: host)
                                // Removes every stored entry for this host, including
                                // differently-cased ones left by older builds.
                                ServerResolver.revokeApproval(matchingHost: host)
                                if let activeHost = serverDiscoveryManager.activeServerURL?.host,
                                   ServerResolver.canonicalHost(activeHost) == targetHost {
                                    serverDiscoveryManager.activeServerURL = nil
                                }
                            }
                        }
                        approvedServers = ServerResolver.approvedServers()
                    }
                }
            }
            
            Section(header: Text("Server Override"), footer: Text("Enter an https:// URL and tap Apply Override, or leave blank to use automatic mDNS discovery (_datadonor._tcp).")) {
                TextField("https://192.168.1.5:8443", text: $draftCustomServerURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .onSubmit {
                        applyCustomOverride()
                    }

                if ServerResolver.overrideIsInvalid(draftCustomServerURL) {
                    Label(
                        "Invalid URL. Use https:// (cleartext http:// is blocked), e.g. https://192.168.1.5:8443",
                        systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(.orange)
                }

                if hasPendingOverrideChange {
                    Button("Apply Override") {
                        applyCustomOverride()
                    }
                    .disabled(ServerResolver.overrideIsInvalid(draftCustomServerURL))
                }

                if !customServerURL.isEmpty || !draftCustomServerURL.isEmpty {
                    Button("Clear Override", role: .destructive) {
                        draftCustomServerURL = ""
                        customServerURL = ""
                    }
                }

                let _ = pinResetTrigger
                if let overrideHost = ServerResolver.parseOverride(customServerURL)?.host,
                   ServerTrustStore.shared.storedPin(for: overrideHost) != nil {
                    Button("Reset Certificate Pin") {
                        ServerTrustStore.shared.forget(host: overrideHost)
                        pinResetTrigger &+= 1
                        connectionStatusMessage = "Cleared pinned certificate for \(overrideHost). Test Connection to trust its new certificate."
                        connectionStatusSuccess = true
                    }
                }

                if customServerURL.isEmpty {
                    HStack {
                        Text("Active:")
                            .foregroundColor(.secondary)
                        Spacer()
                        if let active = serverDiscoveryManager.activeServerURL {
                            Text(active.absoluteString)
                                .foregroundColor(.green)
                        } else {
                            Text("Searching...")
                                .foregroundColor(.orange)
                        }
                    }
                } else {
                    HStack {
                        Text("Committed Override:")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(customServerURL)
                            .font(.caption)
                            .foregroundColor(.green)
                            .lineLimit(1)
                    }
                }
            }

            Section(
                header: Text("Dashboard Cards"),
                footer: Text("Choose which cards appear in My Cards view vs All Cards view, reorder cards, or customize the Gait Biomechanics stencil profile.")
            ) {
                let prefs = cardPreferencesBinding.wrappedValue
                Button {
                    isShowingCardPicker = true
                } label: {
                    HStack {
                        Label("Visible Cards & Order", systemImage: "rectangle.stack.fill")
                            .foregroundColor(.primary)
                        Spacer()
                        Text(prefs.mode == .all ? "All Cards" : "\(prefs.selectedCount) of \(prefs.totalCount)")
                            .foregroundColor(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary.opacity(0.6))
                    }
                }

                let gaitOv = gaitOverridesBinding.wrappedValue
                Button {
                    isShowingGaitProfile = true
                } label: {
                    HStack {
                        Label("Gait Body Stencil", systemImage: "figure.walk")
                            .foregroundColor(.primary)
                        Spacer()
                        Text(gaitOv.hasAnyOverride ? "Custom" : "Auto (Health)")
                            .foregroundColor(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary.opacity(0.6))
                    }
                }
            }

            Section(
                header: Text("Sync State"),
                footer: Text("Clears local HealthKit checkpoints so the next sync re-uploads your full health history.")
            ) {
                Button(role: .destructive) {
                    isShowingResetConfirmation = true
                } label: {
                    Text("Reset Sync State")
                }
                .disabled(healthQueryManager.isSyncing)
            }
            
            Section(header: Text("Debugging")) {
                NavigationLink("View Logs", destination: LogViewer())
            }

            Section(header: Text("About")) {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(Self.appVersionDescription)
                        .foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            apiKey = ServerResolver.loadApiKey()
            draftCustomServerURL = customServerURL
            approvedServers = ServerResolver.approvedServers()
        }
        .onChange(of: apiKey) { _, _ in
            scheduleDebouncedApiKeySave()
            cancelTestConnection(clearMessage: true)
        }
        .onChange(of: customServerURL) { _, newValue in
            if draftCustomServerURL != newValue {
                draftCustomServerURL = newValue
            }
            cancelTestConnection(clearMessage: true)
        }
        .onDisappear {
            flushApiKeyIfNeeded()
            cancelTestConnection(clearMessage: false)
        }
        .alert("Reset Sync State?", isPresented: $isShowingResetConfirmation) {
            Button("Reset", role: .destructive) {
                healthQueryManager.resetAllAnchors()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will clear all local sync checkpoints and re-sync your full HealthKit archive on the next run.")
        }
        .sheet(isPresented: $isShowingQRScanner) {
            QRScannerView { scannedKey in
                apiKeyPersistTask?.cancel()
                apiKey = scannedKey
                hasUnflushedApiKey = false
                persistApiKey(scannedKey)
                isShowingQRScanner = false
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $isShowingCardPicker) {
            DashboardCardPickerSheet(
                preferences: cardPreferencesBinding,
                extensionStore: extensionStore
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isShowingGaitProfile) {
            let cachedGait = VitalsSnapshotCache().load()?.gait
            let baseDetected = cachedGait?.detectedBodyProfile ?? .empty
            let effectiveDetected = baseDetected.applying(
                dexaBodyFatPercent: extensionStore.dexaSummary?.biaCalibration?.calibratedFatPct
                    ?? extensionStore.dexaSummary?.latest?.fatPct,
                dexaWeightKg: extensionStore.dexaSummary?.latest?.weightKg
            )
            GaitBodyProfileSheet(
                detected: effectiveDetected,
                summaryPreview: cachedGait,
                overrides: gaitOverridesBinding
            )
            .presentationDetents([.medium, .large])
        }
    }

    private var gaitOverridesBinding: Binding<GaitProfileOverrides> {
        Binding(
            get: {
                GaitProfileOverrides(
                    formRaw: gaitFormRaw,
                    buildRaw: gaitBuildRaw,
                    heightCmRaw: gaitHeightRaw,
                    weightKgRaw: gaitWeightRaw
                )
            },
            set: { updated in
                gaitFormRaw = updated.formRawValue
                gaitBuildRaw = updated.buildRawValue
                gaitHeightRaw = updated.heightRawValue
                gaitWeightRaw = updated.weightRawValue
            }
        )
    }

    private var cardPreferencesBinding: Binding<DashboardCardPreferences> {
        Binding(
            get: {
                DashboardCardPreferences(
                    modeRaw: deckModeRaw,
                    selectedRaw: selectedCardsRaw,
                    orderRaw: cardOrderRaw
                )
            },
            set: { updated in
                deckModeRaw = updated.modeRawValue
                selectedCardsRaw = updated.selectedRawValue
                cardOrderRaw = updated.orderRawValue
            }
        )
    }

    private var hasPendingOverrideChange: Bool {
        let trimmedDraft = draftCustomServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedDraft.isEmpty {
            return !customServerURL.isEmpty
        }
        if let parsed = ServerResolver.parseOverride(trimmedDraft) {
            return ServerResolver.canonical(parsed) != customServerURL
        }
        return false
    }

    private func applyCustomOverride() {
        let trimmed = draftCustomServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            customServerURL = ""
            draftCustomServerURL = ""
            return
        }
        guard let parsed = ServerResolver.parseOverride(trimmed) else { return }
        let canonical = ServerResolver.canonical(parsed)
        ServerResolver.approve(parsed)
        approvedServers = ServerResolver.approvedServers()
        customServerURL = canonical
        draftCustomServerURL = canonical
    }

    private func scheduleDebouncedApiKeySave() {
        hasUnflushedApiKey = true
        apiKeyPersistTask?.cancel()
        apiKeyPersistTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            flushApiKeyIfNeeded()
        }
    }

    private func flushApiKeyIfNeeded() {
        apiKeyPersistTask?.cancel()
        apiKeyPersistTask = nil
        guard hasUnflushedApiKey else { return }
        hasUnflushedApiKey = false
        persistApiKey(apiKey)
    }

    private func persistApiKey(_ value: String) {
        if ServerResolver.saveApiKey(value) {
            apiKeySaveError = nil
        } else {
            apiKeySaveError = "Could not save API key to Keychain. Unlock your device and try again."
        }
    }

    private static var appVersionDescription: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }

    private func cancelTestConnection(clearMessage: Bool) {
        _ = testConnectionGuard.beginNext()
        testConnectionTask?.cancel()
        testConnectionTask = nil
        isTestingConnection = false
        if clearMessage {
            connectionStatusMessage = nil
        }
    }

    private func startTestConnection(url: URL) {
        flushApiKeyIfNeeded()
        testConnectionTask?.cancel()
        let generation = testConnectionGuard.beginNext()
        let keySnapshot = apiKey
        let engine = syncEngine

        isTestingConnection = true
        connectionStatusMessage = nil

        testConnectionTask = Task { @MainActor in
            defer {
                if testConnectionGuard.isCurrent(generation) {
                    isTestingConnection = false
                }
            }
            let result = await engine.checkConnection(url: url, apiKey: keySnapshot)
            guard !Task.isCancelled, testConnectionGuard.isCurrent(generation) else { return }

            switch result {
            case .ok:
                connectionStatusSuccess = true
                connectionStatusMessage = "Connected and authenticated with \(url.host ?? url.absoluteString)."
            case .unauthorized:
                connectionStatusSuccess = false
                connectionStatusMessage = "Server responded, but rejected the API key."
            case .serverError(let code):
                connectionStatusSuccess = false
                connectionStatusMessage = "Server returned HTTP \(code)."
            case .unreachable(let reason):
                connectionStatusSuccess = false
                connectionStatusMessage = "Connection failed: \(reason)"
            }
        }
    }
}

