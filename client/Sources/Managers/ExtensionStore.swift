import Foundation
import SwiftUI

/// Discovers active server extensions (`/api/v1/extensions`), fetches card summaries over
/// pinned TLS (`SyncEngine`), and caches snapshots on disk with `NSFileProtectionComplete`
/// so extension cards load instantly offline.
@MainActor
final class ExtensionStore: ObservableObject {
    @Published private(set) var extensions: [ExtensionDescriptor] = []
    @Published private(set) var dexaSummary: DexaSummaryResponse?
    @Published private(set) var bloodTestsSummary: BloodTestsSummaryResponse?
    @Published private(set) var nutritionSummary: NutritionSummaryResponse?

    @Published var pinnedBloodCodes: [String] {
        didSet {
            defaults.set(pinnedBloodCodes.joined(separator: ","), forKey: Self.pinnedBloodKey)
        }
    }

    @Published var hiddenExtensionIds: Set<String> {
        didSet {
            defaults.set(Array(hiddenExtensionIds).sorted().joined(separator: ","), forKey: Self.hiddenExtKey)
        }
    }

    static let pinnedBloodKey = "extension_pinned_blood_codes"
    static let hiddenExtKey = "extension_hidden_ids"

    private let defaults: UserDefaults
    private let cacheFileURL: URL
    private static let writeQueue = DispatchQueue(label: "la.tsel.ownsoma.extensionscache", qos: .utility)

    private var fetchGuard = FetchGenerationGuard()
    private var refreshTask: Task<Void, Never>?
    private(set) var cachedServerURL: String?
    private(set) var lastUpdated: Date?

    init(cacheFileURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let savedBlood = defaults.string(forKey: Self.pinnedBloodKey) ?? ""
        self.pinnedBloodCodes = savedBlood
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let savedHidden = defaults.string(forKey: Self.hiddenExtKey) ?? ""
        self.hiddenExtensionIds = Set(
            savedHidden
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )

        if let customURL = cacheFileURL {
            self.cacheFileURL = customURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.cacheFileURL = support.appendingPathComponent("extensions_snapshot_v1.json")
        }

        loadCachedSnapshot()
    }

    var visibleExtensions: [ExtensionDescriptor] {
        extensions.filter { !hiddenExtensionIds.contains($0.id) }
    }

    /// Visible extensions that currently have a loaded summary ready to render on the dashboard.
    var renderableExtensions: [ExtensionDescriptor] {
        visibleExtensions.filter { ext in
            switch ext.id {
            case "dexa": return dexaSummary != nil
            case "blood-tests": return bloodTestsSummary != nil
            case "nutrition": return nutritionSummary != nil
            default: return false
            }
        }
    }

    func isExtensionVisible(_ id: String) -> Bool {
        !hiddenExtensionIds.contains(id)
    }

    func setExtensionVisible(_ id: String, visible: Bool) {
        if visible {
            hiddenExtensionIds.remove(id)
        } else {
            hiddenExtensionIds.insert(id)
        }
    }

    func togglePinnedBloodCode(_ code: String) {
        if let idx = pinnedBloodCodes.firstIndex(of: code) {
            pinnedBloodCodes.remove(at: idx)
        } else {
            pinnedBloodCodes.append(code)
        }
    }

    func cancel() {
        _ = fetchGuard.beginNext()
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// Clears stale cached summaries when switching to a different server URL or disconnecting.
    func syncServerScope(serverURL: URL?) {
        let normalized = serverURL?.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let cached = cachedServerURL, cached != normalized {
            clearCachedState()
        } else if normalized == nil, cachedServerURL != nil {
            clearCachedState()
        }
        cachedServerURL = normalized
    }

    func clearCachedState() {
        extensions = []
        dexaSummary = nil
        bloodTestsSummary = nil
        nutritionSummary = nil
        lastUpdated = nil
        let targetURL = cacheFileURL
        Self.writeQueue.async {
            try? FileManager.default.removeItem(at: targetURL)
        }
    }

    func triggerRefresh(serverURL: URL, apiKey: String, syncEngine: SyncEngine) {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            await self.refresh(serverURL: serverURL, apiKey: apiKey, syncEngine: syncEngine)
        }
    }

    func refresh(serverURL: URL, apiKey: String, syncEngine: SyncEngine) async {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        syncServerScope(serverURL: serverURL)

        let generation = fetchGuard.beginNext()
        let canonicalServer = serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        do {
            let catalogURL = serverURL.appendingPathComponent("api/v1/extensions")
            let (catData, catResp) = try await syncEngine.performAuthorizedRequest(url: catalogURL, apiKey: apiKey)
            guard fetchGuard.isCurrent(generation), !Task.isCancelled else { return }
            guard (200..<300).contains(catResp.statusCode) else { return }

            let catalog = try JSONDecoder().decode(ExtensionCatalogResponse.self, from: catData)
            guard fetchGuard.isCurrent(generation), !Task.isCancelled else { return }
            self.extensions = catalog.extensions

            let activeIds = Set(catalog.extensions.map(\.id))
            let pinnedCodesSnapshot = pinnedBloodCodes

            async let dexaResult: DexaSummaryResponse? = activeIds.contains("dexa")
                ? Self.fetchJSON(
                    url: serverURL.appendingPathComponent("api/v1/extensions/dexa/summary"),
                    apiKey: apiKey,
                    syncEngine: syncEngine
                )
                : nil

            async let bloodResult: BloodTestsSummaryResponse? = {
                guard activeIds.contains("blood-tests") else { return nil }
                var comps = URLComponents(
                    url: serverURL.appendingPathComponent("api/v1/extensions/blood-tests/summary"),
                    resolvingAgainstBaseURL: false
                )
                if !pinnedCodesSnapshot.isEmpty {
                    comps?.queryItems = [URLQueryItem(name: "codes", value: pinnedCodesSnapshot.joined(separator: ","))]
                }
                guard let url = comps?.url else { return nil }
                return await Self.fetchJSON(url: url, apiKey: apiKey, syncEngine: syncEngine)
            }()

            async let nutritionResult: NutritionSummaryResponse? = activeIds.contains("nutrition")
                ? Self.fetchJSON(
                    url: serverURL.appendingPathComponent("api/v1/extensions/nutrition/summary"),
                    apiKey: apiKey,
                    syncEngine: syncEngine
                )
                : nil

            let (fetchedDexa, fetchedBlood, fetchedNutrition) = await (dexaResult, bloodResult, nutritionResult)
            guard fetchGuard.isCurrent(generation), !Task.isCancelled else { return }

            if activeIds.contains("dexa") {
                if let fetchedDexa { self.dexaSummary = fetchedDexa }
            } else {
                self.dexaSummary = nil
            }

            if activeIds.contains("blood-tests") {
                if let fetchedBlood { self.bloodTestsSummary = fetchedBlood }
            } else {
                self.bloodTestsSummary = nil
            }

            if activeIds.contains("nutrition") {
                if let fetchedNutrition { self.nutritionSummary = fetchedNutrition }
            } else {
                self.nutritionSummary = nil
            }

            self.cachedServerURL = canonicalServer
            self.lastUpdated = Date()
            saveSnapshotToDisk(serverURL: canonicalServer)
        } catch {
            // Preserve offline cached snapshot when server is temporarily unreachable.
        }
    }

    func quickLogMeal(
        serverURL: URL,
        apiKey: String,
        syncEngine: SyncEngine,
        request payload: NutritionQuickLogRequest
    ) async -> Bool {
        do {
            let url = serverURL.appendingPathComponent("api/v1/extensions/nutrition/records")
            let body = try JSONEncoder().encode(payload)
            let (_, resp) = try await syncEngine.performAuthorizedRequest(
                url: url,
                method: "POST",
                apiKey: apiKey,
                body: body
            )
            guard (200..<300).contains(resp.statusCode) else { return false }
            await refresh(serverURL: serverURL, apiKey: apiKey, syncEngine: syncEngine)
            return true
        } catch {
            return false
        }
    }

    private nonisolated static func fetchJSON<T: Decodable>(url: URL, apiKey: String, syncEngine: SyncEngine) async -> T? {
        do {
            let (data, resp) = try await syncEngine.performAuthorizedRequest(url: url, apiKey: apiKey)
            guard (200..<300).contains(resp.statusCode) else { return nil }
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            return nil
        }
    }

    private func loadCachedSnapshot() {
        guard let data = try? Data(contentsOf: cacheFileURL),
              let snap = try? JSONDecoder().decode(ExtensionSnapshotCache.self, from: data) else {
            return
        }
        self.cachedServerURL = snap.serverURL
        self.extensions = snap.extensions
        self.dexaSummary = snap.dexa
        self.bloodTestsSummary = snap.bloodTests
        self.nutritionSummary = snap.nutrition
        self.lastUpdated = snap.savedAt
    }

    private func saveSnapshotToDisk(serverURL: String?) {
        let snap = ExtensionSnapshotCache(
            savedAt: Date(),
            serverURL: serverURL,
            extensions: extensions,
            dexa: dexaSummary,
            bloodTests: bloodTestsSummary,
            nutrition: nutritionSummary
        )
        let targetURL = cacheFileURL
        Self.writeQueue.async {
            guard let data = try? JSONEncoder().encode(snap) else { return }
            let dir = targetURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: targetURL, options: [.atomic, .completeFileProtection])
        }
    }
}
