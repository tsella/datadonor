import SwiftUI

/// Every top-level card available on the iOS client dashboard.
enum DashboardCardKind: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable, Codable {
    case serverConnection
    case syncHistory
    case heartRate
    case sleep
    case overnightVitals
    case readiness
    case energy
    case cardioFitness
    case gaitBiomechanics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .serverConnection: return "Server Connection"
        case .syncHistory: return "Sync History"
        case .heartRate: return "Heart Rate"
        case .sleep: return "Sleep"
        case .overnightVitals: return "Overnight Vitals"
        case .readiness: return "Readiness"
        case .energy: return "Energy"
        case .cardioFitness: return "Cardio Fitness"
        case .gaitBiomechanics: return "Gait & Biomechanics"
        }
    }

    var shortTitle: String {
        switch self {
        case .serverConnection: return "Server"
        case .syncHistory: return "Sync"
        case .heartRate: return "Heart Rate"
        case .sleep: return "Sleep"
        case .overnightVitals: return "Vitals"
        case .readiness: return "Readiness"
        case .energy: return "Energy"
        case .cardioFitness: return "Cardio"
        case .gaitBiomechanics: return "Gait"
        }
    }

    var subtitle: String {
        switch self {
        case .serverConnection: return "LAN discovery, status & TLS connection"
        case .syncHistory: return "Uploaded records by category & period"
        case .heartRate: return "BPM range, resting HR, HRV & workouts"
        case .sleep: return "Sleep stages, duration & efficiency"
        case .overnightVitals: return "Wrist temp, respiratory rate & SpO₂"
        case .readiness: return "Daily recovery score & contributing factors"
        case .energy: return "Basal + Active kilocalories (TDEE)"
        case .cardioFitness: return "VO₂ Max, 1-min HR recovery & walk HR"
        case .gaitBiomechanics: return "Steadiness, symmetry, speed & stride"
        }
    }

    var icon: String {
        switch self {
        case .serverConnection: return "externaldrive.connected.to.line.below.fill"
        case .syncHistory: return "chart.bar.fill"
        case .heartRate: return "heart.fill"
        case .sleep: return "bed.double.fill"
        case .overnightVitals: return "moon.stars.fill"
        case .readiness: return "bolt.shield.fill"
        case .energy: return "flame.fill"
        case .cardioFitness: return "lungs.fill"
        case .gaitBiomechanics: return "figure.walk"
        }
    }

    var tint: Color {
        switch self {
        case .serverConnection: return AppTheme.Colors.teal
        case .syncHistory: return AppTheme.Colors.teal
        case .heartRate: return AppTheme.Colors.coral
        case .sleep: return AppTheme.Colors.sleepCore
        case .overnightVitals: return AppTheme.Colors.sleepDeep
        case .readiness: return AppTheme.Colors.emerald
        case .energy: return AppTheme.Colors.ochre
        case .cardioFitness: return AppTheme.Colors.emerald
        case .gaitBiomechanics: return AppTheme.Colors.teal
        }
    }
}

/// Switches between showing all cards vs only the user's chosen subset (without overwriting
/// the user's saved subset when flipping to `.all` and back).
enum DashboardDeckMode: String, CaseIterable, Identifiable, Equatable, Sendable, Codable {
    case all
    case custom

    var id: String { rawValue }
}

/// Preset card bundles for quick 1-tap curation inside the card picker.
enum DashboardCardPreset: String, CaseIterable, Identifiable, Equatable, Sendable {
    case fitness
    case recovery
    case vitalsOnly
    case selectAll

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fitness: return "Fitness & Cardio"
        case .recovery: return "Sleep & Recovery"
        case .vitalsOnly: return "Health Only"
        case .selectAll: return "Select All"
        }
    }

    var icon: String {
        switch self {
        case .fitness: return "figure.run"
        case .recovery: return "bed.double.fill"
        case .vitalsOnly: return "waveform.path.ecg"
        case .selectAll: return "checkmark.circle.fill"
        }
    }

    var cards: [DashboardCardKind] {
        switch self {
        case .fitness:
            return [.cardioFitness, .heartRate, .energy, .gaitBiomechanics]
        case .recovery:
            return [.readiness, .sleep, .overnightVitals, .heartRate]
        case .vitalsOnly:
            return [.heartRate, .sleep, .overnightVitals, .readiness, .energy, .cardioFitness, .gaitBiomechanics]
        case .selectAll:
            return DashboardCardKind.allCases
        }
    }
}

/// Pure, deterministic model encoding/decoding the user's `All Cards` vs `Custom` mode,
/// selected card set, and custom card order to `@AppStorage`-friendly strings.
struct DashboardCardPreferences: Equatable, Sendable {
    static let modeStorageKey = "dashboardDeckMode"
    static let selectedStorageKey = "dashboardSelectedCards"
    static let orderStorageKey = "dashboardCardOrder"
    static let defaultSelectedRaw = DashboardCardKind.allCases.map(\.rawValue).joined(separator: ",")
    static let defaultOrderRaw = DashboardCardKind.allCases.map(\.rawValue).joined(separator: ",")
    private static let emptySentinel = "__none__"

    var mode: DashboardDeckMode
    var selectedCards: Set<DashboardCardKind>
    var orderedCards: [DashboardCardKind]

    init(
        modeRaw: String = DashboardDeckMode.all.rawValue,
        selectedRaw: String = DashboardCardPreferences.defaultSelectedRaw,
        orderRaw: String = DashboardCardPreferences.defaultOrderRaw
    ) {
        self.mode = DashboardDeckMode(rawValue: modeRaw) ?? .all
        self.selectedCards = Self.decodeSelected(selectedRaw)
        self.orderedCards = Self.decodeOrder(orderRaw)
    }

    var modeRawValue: String { mode.rawValue }

    var selectedRawValue: String {
        if selectedCards.isEmpty {
            return Self.emptySentinel
        }
        return orderedCards
            .filter { selectedCards.contains($0) }
            .map(\.rawValue)
            .joined(separator: ",")
    }

    var orderRawValue: String {
        orderedCards.map(\.rawValue).joined(separator: ",")
    }

    /// Cards currently rendered on the dashboard in display order.
    var visibleCards: [DashboardCardKind] {
        switch mode {
        case .all:
            return orderedCards
        case .custom:
            return orderedCards.filter { selectedCards.contains($0) }
        }
    }

    var selectedCount: Int {
        selectedCards.count
    }

    var totalCount: Int {
        DashboardCardKind.allCases.count
    }

    func isSelected(_ kind: DashboardCardKind) -> Bool {
        selectedCards.contains(kind)
    }

    mutating func toggle(_ kind: DashboardCardKind) {
        if selectedCards.contains(kind) {
            selectedCards.remove(kind)
        } else {
            selectedCards.insert(kind)
        }
        mode = .custom
    }

    mutating func applyPreset(_ preset: DashboardCardPreset) {
        selectedCards = Set(preset.cards)
        if preset != .selectAll {
            mode = .custom
        }
    }

    mutating func selectNone() {
        selectedCards.removeAll()
        mode = .custom
    }

    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        orderedCards.move(fromOffsets: source, toOffset: destination)
    }

    mutating func resetOrder() {
        orderedCards = DashboardCardKind.allCases
    }

    static func decodeSelected(_ raw: String) -> Set<DashboardCardKind> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == emptySentinel {
            return []
        }
        if trimmed.isEmpty {
            return Set(DashboardCardKind.allCases)
        }
        let parsed = trimmed
            .split(separator: ",")
            .compactMap { DashboardCardKind(rawValue: String($0)) }
        // Distinguish legacy corrupt string from valid tokens by falling back to all cards if zero valid tokens matched.
        return parsed.isEmpty ? Set(DashboardCardKind.allCases) : Set(parsed)
    }

    static func decodeOrder(_ raw: String) -> [DashboardCardKind] {
        var seen: Set<DashboardCardKind> = []
        var result: [DashboardCardKind] = []
        for token in raw.split(separator: ",") {
            if let kind = DashboardCardKind(rawValue: String(token)), !seen.contains(kind) {
                seen.insert(kind)
                result.append(kind)
            }
        }
        // Append any newly introduced cards not yet in stored order so updates never hide new features.
        for kind in DashboardCardKind.allCases where !seen.contains(kind) {
            result.append(kind)
        }
        return result
    }
}

/// Compact inline deck switcher at the top of the dashboard:
/// - Segmented **`All Cards`** vs **`My Cards (N)`** toggle
/// - **`Choose`** button opening the full picker/reorder sheet
/// - When in `My Cards` mode, a smooth 1-tap horizontal chip strip to toggle individual cards directly
struct DashboardDeckControlBar: View {
    @Binding var preferences: DashboardCardPreferences
    let onOpenPicker: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                modeSegmentedPill

                Spacer(minLength: 4)

                Button(action: onOpenPicker) {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Cards")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundColor(preferences.mode == .custom ? AppTheme.Colors.teal : .secondary)
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(
                        Capsule()
                            .fill(
                                preferences.mode == .custom
                                    ? AppTheme.Colors.teal.opacity(0.14)
                                    : AppTheme.Colors.cardSurface
                            )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                preferences.mode == .custom
                                    ? AppTheme.Colors.teal.opacity(0.42)
                                    : AppTheme.Colors.subtleBorder,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Choose and reorder dashboard cards")
            }

            if preferences.mode == .custom {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(preferences.orderedCards) { kind in
                            cardToggleChip(kind)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
    }

    private var modeSegmentedPill: some View {
        let isAll = (preferences.mode == .all)
        let customLabel = "My Cards (\(preferences.selectedCount))"

        return HStack(spacing: 3) {
            Button {
                guard !isAll else { return }
                withAnimation(AppTheme.Animations.collapse) {
                    preferences.mode = .all
                }
            } label: {
                Text("All Cards")
                    .font(.system(size: 11.5, weight: isAll ? .bold : .semibold, design: .rounded))
                    .foregroundColor(isAll ? .white : .secondary)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(
                        Capsule()
                            .fill(isAll ? AppTheme.Colors.teal : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show all dashboard cards")

            Button {
                guard isAll else {
                    onOpenPicker()
                    return
                }
                withAnimation(AppTheme.Animations.collapse) {
                    preferences.mode = .custom
                }
            } label: {
                Text(customLabel)
                    .font(.system(size: 11.5, weight: !isAll ? .bold : .semibold, design: .rounded))
                    .foregroundColor(!isAll ? .white : .secondary)
                    .monospacedDigit()
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(
                        Capsule()
                            .fill(!isAll ? AppTheme.Colors.teal : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show selected dashboard cards")
        }
        .padding(3)
        .background(
            Capsule()
                .fill(AppTheme.Colors.cardSurface)
        )
        .overlay(
            Capsule()
                .strokeBorder(AppTheme.Colors.subtleBorder, lineWidth: 1)
        )
    }

    private func cardToggleChip(_ kind: DashboardCardKind) -> some View {
        let active = preferences.isSelected(kind)

        return Button {
            withAnimation(AppTheme.Animations.collapse) {
                preferences.toggle(kind)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: kind.icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(active ? kind.tint : .secondary.opacity(0.65))
                Text(kind.shortTitle)
                    .font(.system(size: 11, weight: active ? .semibold : .medium, design: .rounded))
                    .foregroundColor(active ? .primary : .secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                Capsule()
                    .fill(active ? kind.tint.opacity(0.14) : AppTheme.Colors.cardSurface.opacity(0.75))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        active ? kind.tint.opacity(0.45) : AppTheme.Colors.subtleBorder,
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(kind.title), \(active ? "shown" : "hidden")")
    }
}

/// Full interactive sheet for choosing which dashboard cards appear in `My Cards` view,
/// switching between `All Cards` and `My Cards`, applying quick presets, and reordering cards.
struct DashboardCardPickerSheet: View {
    @Binding var preferences: DashboardCardPreferences
    var extensionStore: ExtensionStore? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Dashboard View", selection: $preferences.mode) {
                        Text("All Cards (\(preferences.totalCount))").tag(DashboardDeckMode.all)
                        Text("My Cards (\(preferences.selectedCount))").tag(DashboardDeckMode.custom)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                } footer: {
                    Text("Switch freely between All Cards and My Cards at any time — your custom selection and card order are always saved.")
                }

                Section("Quick Presets") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(DashboardCardPreset.allCases) { preset in
                                Button {
                                    withAnimation(AppTheme.Animations.collapse) {
                                        preferences.applyPreset(preset)
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: preset.icon)
                                            .font(.system(size: 11, weight: .semibold))
                                        Text(preset.title)
                                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    }
                                    .foregroundColor(AppTheme.Colors.teal)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule()
                                            .fill(AppTheme.Colors.teal.opacity(0.12))
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            Button {
                                withAnimation(AppTheme.Animations.collapse) {
                                    preferences.selectNone()
                                }
                            } label: {
                                Text("Clear")
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule()
                                            .fill(AppTheme.Colors.insetSurface)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section {
                    ForEach(preferences.orderedCards) { kind in
                        let selected = preferences.isSelected(kind)
                        Button {
                            withAnimation(AppTheme.Animations.collapse) {
                                preferences.toggle(kind)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundColor(selected ? AppTheme.Colors.teal : .secondary.opacity(0.45))

                                ZStack {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(kind.tint.opacity(0.15))
                                        .frame(width: 32, height: 32)
                                    Image(systemName: kind.icon)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(kind.tint)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(kind.title)
                                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                        .foregroundColor(.primary)
                                    Text(kind.subtitle)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 4)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .onMove { indices, newOffset in
                        preferences.move(fromOffsets: indices, toOffset: newOffset)
                    }
                } header: {
                    HStack {
                        Text("Cards & Display Order")
                        Spacer()
                        if preferences.orderedCards != DashboardCardKind.allCases {
                            Button("Reset Order") {
                                withAnimation {
                                    preferences.resetOrder()
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .textCase(nil)
                        }
                    }
                } footer: {
                    Text("Tap a card to include or exclude it from My Cards. Drag the handles on the right to reorder cards in both views.")
                }

                if let store = extensionStore {
                    ExtensionPickerSection(store: store)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Dashboard Cards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

/// Observes `ExtensionStore` directly so toggling an extension updates its checkmark
/// immediately inside the card picker sheet.
private struct ExtensionPickerSection: View {
    @ObservedObject var store: ExtensionStore

    var body: some View {
        if !store.extensions.isEmpty {
            Section {
                ForEach(store.extensions) { ext in
                    let visible = store.isExtensionVisible(ext.id)
                    Button {
                        withAnimation(AppTheme.Animations.collapse) {
                            store.setExtensionVisible(ext.id, visible: !visible)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: visible ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundColor(visible ? AppTheme.Colors.teal : .secondary.opacity(0.45))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(ext.displayName)
                                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                    .foregroundColor(.primary)
                                Text(ext.uiCards.first?.subtitle ?? "Server datasource (\(ext.mode))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Server Extensions")
            } footer: {
                Text("Discovered automatically from your connected server's /api/v1/extensions catalog.")
            }
        }
    }
}
