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
    @Published private(set) var isLoading = false
    @Published private(set) var lastUpdated: Date?

    @Published var pinnedBloodCodes: [String] {
        didSet {
            UserDefaults.standard.set(pinnedBloodCodes.joined(separator: ","), forKey: Self.pinnedBloodKey)
        }
    }

    @Published var hiddenExtensionIds: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(hiddenExtensionIds).sorted().joined(separator: ","), forKey: Self.hiddenExtKey)
        }
    }

    static let pinnedBloodKey = "extension_pinned_blood_codes"
    static let hiddenExtKey = "extension_hidden_ids"

    private let cacheFileURL: URL

    init(cacheFileURL: URL? = nil) {
        let savedBlood = UserDefaults.standard.string(forKey: Self.pinnedBloodKey) ?? ""
        self.pinnedBloodCodes = savedBlood
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let savedHidden = UserDefaults.standard.string(forKey: Self.hiddenExtKey) ?? ""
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

    func refresh(serverURL: URL, apiKey: String, syncEngine: SyncEngine) async {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let catalogURL = serverURL.appendingPathComponent("api/v1/extensions")
            let (catData, catResp) = try await syncEngine.performAuthorizedRequest(url: catalogURL, apiKey: apiKey)
            guard (200..<300).contains(catResp.statusCode) else { return }

            let decoder = JSONDecoder()
            let catalog = try decoder.decode(ExtensionCatalogResponse.self, from: catData)
            self.extensions = catalog.extensions

            let activeIds = Set(catalog.extensions.map(\.id))

            if activeIds.contains("dexa") {
                if let summary: DexaSummaryResponse = await fetchJSON(
                    url: serverURL.appendingPathComponent("api/v1/extensions/dexa/summary"),
                    apiKey: apiKey,
                    syncEngine: syncEngine
                ) {
                    self.dexaSummary = summary
                }
            } else {
                self.dexaSummary = nil
            }

            if activeIds.contains("blood-tests") {
                var comps = URLComponents(url: serverURL.appendingPathComponent("api/v1/extensions/blood-tests/summary"), resolvingAgainstBaseURL: false)
                if !pinnedBloodCodes.isEmpty {
                    comps?.queryItems = [URLQueryItem(name: "codes", value: pinnedBloodCodes.joined(separator: ","))]
                }
                if let url = comps?.url,
                   let summary: BloodTestsSummaryResponse = await fetchJSON(url: url, apiKey: apiKey, syncEngine: syncEngine) {
                    self.bloodTestsSummary = summary
                }
            } else {
                self.bloodTestsSummary = nil
            }

            if activeIds.contains("nutrition") {
                if let summary: NutritionSummaryResponse = await fetchJSON(
                    url: serverURL.appendingPathComponent("api/v1/extensions/nutrition/summary"),
                    apiKey: apiKey,
                    syncEngine: syncEngine
                ) {
                    self.nutritionSummary = summary
                }
            } else {
                self.nutritionSummary = nil
            }

            self.lastUpdated = Date()
            saveSnapshotToDisk()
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

    private func fetchJSON<T: Decodable>(url: URL, apiKey: String, syncEngine: SyncEngine) async -> T? {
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
        self.extensions = snap.extensions
        self.dexaSummary = snap.dexa
        self.bloodTestsSummary = snap.bloodTests
        self.nutritionSummary = snap.nutrition
        self.lastUpdated = snap.savedAt
    }

    private func saveSnapshotToDisk() {
        let snap = ExtensionSnapshotCache(
            savedAt: Date(),
            extensions: extensions,
            dexa: dexaSummary,
            bloodTests: bloodTestsSummary,
            nutrition: nutritionSummary
        )
        guard let data = try? JSONEncoder().encode(snap) else { return }
        let dir = cacheFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: cacheFileURL, options: [.atomic, .completeFileProtection])
    }
}
