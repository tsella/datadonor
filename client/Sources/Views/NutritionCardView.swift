import SwiftUI

/// Daily Nutrition & Macro Targets extension card showing live `meal_log` totals
/// vs `daily_targets`, 7-day rolling adherence, today's logged meals, and a quick-log sheet.
struct NutritionCardView: View {
    let summary: NutritionSummaryResponse
    let onQuickLog: (NutritionQuickLogRequest) async -> Bool

    @AppStorage("cardCollapsed_ext_nutrition") private var isCollapsed = false
    @State private var showQuickLog = false
    @State private var mealSlot = "lunch"
    @State private var descText = ""
    @State private var kcalText = ""
    @State private var proteinText = ""
    @State private var carbsText = ""
    @State private var fatText = ""
    @State private var isSubmitting = false
    @State private var submitError: String?

    var body: some View {
        CollapsibleCard(
            isCollapsed: $isCollapsed,
            accessibilityTitle: "Nutrition & Macros",
            headerLeading: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: "fork.knife")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.Colors.ochre)
                        Text("Nutrition & Macros")
                            .font(.headline.weight(.semibold))
                    }
                    HStack(spacing: 6) {
                        Text(summary.day)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if let reco = summary.target?.recoLabel {
                            Text("· \(reco)")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(AppTheme.Colors.teal)
                        }
                    }
                }
            },
            headerTrailing: {
                Button {
                    showQuickLog = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                        Text("Log")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(AppTheme.Colors.teal)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(AppTheme.Colors.teal.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Quick log meal")
            }
        ) {
            let intakeKcal = summary.today?.kcal ?? 0
            let targetKcal = summary.target?.targetKcal ?? 0
            let remKcal = summary.remaining?.kcal

            HStack(spacing: 10) {
                MetricIndicatorTile(
                    title: "Intake",
                    icon: "flame.fill",
                    tint: AppTheme.Colors.ochre,
                    value: "\(Int(intakeKcal.rounded()))",
                    unit: targetKcal > 0 ? "/ \(Int(targetKcal.rounded()))" : "kcal",
                    caption: remKcal.map { $0 >= 0 ? "\(Int($0)) left" : "\(Int(abs($0))) over" } ?? ""
                )
                MetricIndicatorTile(
                    title: "Protein",
                    icon: "bolt.fill",
                    tint: AppTheme.Colors.emerald,
                    value: "\(Int((summary.today?.proteinG ?? 0).rounded()))",
                    unit: summary.target?.proteinG.map { "/ \(Int($0.rounded()))g" } ?? "g",
                    caption: ""
                )
            }

            // Macro fulfillment bars
            VStack(spacing: 8) {
                macroBar(label: "Protein", actual: summary.today?.proteinG ?? 0, target: summary.target?.proteinG ?? 180, color: AppTheme.Colors.emerald)
                macroBar(label: "Carbs", actual: summary.today?.carbsG ?? 0, target: summary.target?.carbsG ?? 200, color: AppTheme.Colors.sleepCore)
                macroBar(label: "Fat", actual: summary.today?.fatG ?? 0, target: summary.target?.fatG ?? 70, color: AppTheme.Colors.ochre)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Layout.insetCornerRadius, style: .continuous)
                    .fill(AppTheme.Colors.insetSurface)
            )

            // 7-day rolling adherence pill
            if let r7 = summary.rolling7d, r7.daysLogged > 0 {
                HStack {
                    Text("7d Avg: \(Int((r7.avgKcal ?? 0).rounded())) kcal · \(Int((r7.avgProteinG ?? 0).rounded()))g P")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                    Spacer()
                    if r7.pairedTargetDays > 0 {
                        Text("P hit \(r7.proteinHitDays)/\(r7.pairedTargetDays)d")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(AppTheme.Colors.emerald)
                    }
                }
                .foregroundColor(.secondary)
            }

            if !summary.meals.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(summary.meals.prefix(4)) { meal in
                        HStack {
                            Text(meal.meal.capitalized)
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.secondary)
                                .frame(width: 58, alignment: .leading)
                            Text(meal.description)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int((meal.kcal ?? 0).rounded())) kcal")
                                .font(.caption.monospacedDigit().weight(.medium))
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .sheet(isPresented: $showQuickLog) {
            NavigationStack {
                Form {
                    Picker("Meal", selection: $mealSlot) {
                        Text("Breakfast").tag("breakfast")
                        Text("Lunch").tag("lunch")
                        Text("Dinner").tag("dinner")
                        Text("Snack").tag("snack")
                    }
                    TextField("Description (e.g. Chicken bowl)", text: $descText)
                    TextField("Calories (kcal)", text: $kcalText).keyboardType(.decimalPad)
                    TextField("Protein (g)", text: $proteinText).keyboardType(.decimalPad)
                    TextField("Carbs (g)", text: $carbsText).keyboardType(.decimalPad)
                    TextField("Fat (g)", text: $fatText).keyboardType(.decimalPad)
                    if let submitError {
                        Text(submitError)
                            .font(.caption)
                            .foregroundColor(AppTheme.Colors.coral)
                    }
                }
                .navigationTitle("Quick Log Meal")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            submitError = nil
                            showQuickLog = false
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isSubmitting ? "Saving..." : "Save") {
                            submitQuickLog()
                        }
                        .disabled(isSubmitting || descText.trimmingCharacters(in: .whitespaces).isEmpty || parseNonNegativeDecimal(kcalText) == nil)
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }

    private func macroBar(label: String, actual: Double, target: Double, color: Color) -> some View {
        let ratio = target > 0 ? min(max(actual / target, 0), 1.0) : 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.caption.weight(.semibold))
                Spacer()
                Text("\(Int(actual.rounded())) / \(Int(target.rounded())) g")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(AppTheme.Colors.trackFill)
                    Capsule().fill(color).frame(width: geo.size.width * ratio)
                }
            }
            .frame(height: 6)
        }
    }

    private static let localIsoDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private func parseNonNegativeDecimal(_ raw: String) -> Double? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard !normalized.isEmpty, let value = Double(normalized), value.isFinite, value >= 0 else {
            return nil
        }
        return value
    }

    private func submitQuickLog() {
        guard let kcal = parseNonNegativeDecimal(kcalText) else {
            submitError = "Enter a valid non-negative calorie value."
            return
        }
        let protein = proteinText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : parseNonNegativeDecimal(proteinText)
        let carbs = carbsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : parseNonNegativeDecimal(carbsText)
        let fat = fatText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : parseNonNegativeDecimal(fatText)
        guard let protein, let carbs, let fat else {
            submitError = "Macros must be valid non-negative numbers."
            return
        }

        isSubmitting = true
        submitError = nil
        let todayIso = Self.localIsoDayFormatter.string(from: Date())
        let req = NutritionQuickLogRequest(
            clientEntryUuid: UUID().uuidString,
            day: todayIso,
            meal: mealSlot,
            description: descText.trimmingCharacters(in: .whitespacesAndNewlines),
            kcal: kcal,
            proteinG: protein,
            carbsG: carbs,
            fatG: fat,
            source: "manual",
            confidence: "high"
        )
        Task {
            let ok = await onQuickLog(req)
            await MainActor.run {
                isSubmitting = false
                if ok {
                    descText = ""; kcalText = ""; proteinText = ""; carbsText = ""; fatText = ""
                    submitError = nil
                    showQuickLog = false
                } else {
                    submitError = "Could not save meal. Check your server connection and try again."
                }
            }
        }
    }
}
