import Foundation

// MARK: - Discovery Catalog

struct ExtensionCatalogResponse: Codable, Equatable, Sendable {
    let protocolVersion: String
    let extensions: [ExtensionDescriptor]

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case extensions
    }
}

struct ExtensionDescriptor: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let schemaVersion: String
    let displayName: String
    let mode: String
    let capabilities: [String]
    let coverage: ExtensionCoverage?
    let uiCards: [ExtensionUICard]

    enum CodingKeys: String, CodingKey {
        case id
        case schemaVersion = "schema_version"
        case displayName = "display_name"
        case mode
        case capabilities
        case coverage
        case uiCards = "ui_cards"
    }
}

struct ExtensionCoverage: Codable, Equatable, Sendable {
    let firstDate: String?
    let lastDate: String?
    let recordCount: Int?
    let panelCount: Int?
    let markerCount: Int?
    let daysLogged: Int?
    let lastUpdatedAt: String?

    enum CodingKeys: String, CodingKey {
        case firstDate = "first_date"
        case lastDate = "last_date"
        case recordCount = "record_count"
        case panelCount = "panel_count"
        case markerCount = "marker_count"
        case daysLogged = "days_logged"
        case lastUpdatedAt = "last_updated_at"
    }
}

struct ExtensionUICard: Codable, Equatable, Sendable {
    let cardId: String
    let title: String?
    let subtitle: String?
    let renderer: String?
    let configurable: Bool?

    enum CodingKeys: String, CodingKey {
        case cardId = "card_id"
        case title
        case subtitle
        case renderer
        case configurable
    }
}

// MARK: - DEXA Extension Summary

struct DexaSummaryResponse: Codable, Equatable, Sendable {
    let extensionId: String
    let scanCount: Int
    let regionalNoiseFloorKg: Double
    let latest: DexaScanRecord?
    let deltas: DexaDeltas?
    let regions: [DexaRegionEntry]
    let weightAt15PctKg: Double?
    let biaCalibration: DexaBiaCalibration?

    enum CodingKeys: String, CodingKey {
        case extensionId = "extension_id"
        case scanCount = "scan_count"
        case regionalNoiseFloorKg = "regional_noise_floor_kg"
        case latest
        case deltas
        case regions
        case weightAt15PctKg = "weight_at_15pct_kg"
        case biaCalibration = "bia_calibration"
    }
}

struct DexaScanRecord: Codable, Equatable, Sendable {
    let id: String
    let scanDate: String
    let machineModel: String?
    let weightKg: Double?
    let fatPct: Double?
    let fatKg: Double?
    let leanSoftTissueKg: Double?
    let bmcKg: Double?
    let fatFreeMassKg: Double?
    let bmdGCm2: Double?
    let tScore: Double?
    let vatAreaCm2: Double?
    let agRatio: Double?
    let almiKgM2: Double?

    enum CodingKeys: String, CodingKey {
        case id
        case scanDate = "scan_date"
        case machineModel = "machine_model"
        case weightKg = "weight_kg"
        case fatPct = "fat_pct"
        case fatKg = "fat_kg"
        case leanSoftTissueKg = "lean_soft_tissue_kg"
        case bmcKg = "bmc_kg"
        case fatFreeMassKg = "fat_free_mass_kg"
        case bmdGCm2 = "bmd_g_cm2"
        case tScore = "t_score"
        case vatAreaCm2 = "vat_area_cm2"
        case agRatio = "ag_ratio"
        case almiKgM2 = "almi_kg_m2"
    }
}

struct DexaDeltas: Codable, Equatable, Sendable {
    let priorScanDate: String?
    let dWeightKg: Double?
    let dFatKg: Double?
    let dLeanKg: Double?
    let dFatPct: Double?
    let dBmdGCm2: Double?
    let bmdChangeSignificant: Bool?
    let pctLossFromFat: Double?

    enum CodingKeys: String, CodingKey {
        case priorScanDate = "prior_scan_date"
        case dWeightKg = "d_weight_kg"
        case dFatKg = "d_fat_kg"
        case dLeanKg = "d_lean_kg"
        case dFatPct = "d_fat_pct"
        case dBmdGCm2 = "d_bmd_g_cm2"
        case bmdChangeSignificant = "bmd_change_significant"
        case pctLossFromFat = "pct_loss_from_fat"
    }
}

struct DexaRegionEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String { region }
    let region: String
    let label: String
    let fatKg: Double?
    let fatFreeMassKg: Double?
    let regionFatPct: Double?
    let dFatKg: Double?
    let dFatFreeMassKg: Double?
    let fatDeltaSignificant: Bool
    let ffmDeltaSignificant: Bool

    enum CodingKeys: String, CodingKey {
        case region
        case label
        case fatKg = "fat_kg"
        case fatFreeMassKg = "fat_free_mass_kg"
        case regionFatPct = "region_fat_pct"
        case dFatKg = "d_fat_kg"
        case dFatFreeMassKg = "d_fat_free_mass_kg"
        case fatDeltaSignificant = "fat_delta_significant"
        case ffmDeltaSignificant = "ffm_delta_significant"
    }
}

struct DexaBiaCalibration: Codable, Equatable, Sendable {
    let latestScaleDay: String?
    let latestScaleSource: String?
    let latestBiaPct: Double?
    let calibratedFatPct: Double?
    let latestOffsetPp: Double?
    let isExtrapolated: Bool

    enum CodingKeys: String, CodingKey {
        case latestScaleDay = "latest_scale_day"
        case latestScaleSource = "latest_scale_source"
        case latestBiaPct = "latest_bia_pct"
        case calibratedFatPct = "calibrated_fat_pct"
        case latestOffsetPp = "latest_offset_pp"
        case isExtrapolated = "is_extrapolated"
    }
}

// MARK: - Blood Tests Extension Summary

struct BloodTestsSummaryResponse: Codable, Equatable, Sendable {
    let extensionId: String
    let panelCount: Int
    let markerCount: Int
    let resultCount: Int
    let latestPanelDate: String?
    let trackedMarkers: [TrackedBiomarker]
    let availableMarkers: [AvailableBiomarker]

    enum CodingKeys: String, CodingKey {
        case extensionId = "extension_id"
        case panelCount = "panel_count"
        case markerCount = "marker_count"
        case resultCount = "result_count"
        case latestPanelDate = "latest_panel_date"
        case trackedMarkers = "tracked_markers"
        case availableMarkers = "available_markers"
    }
}

struct TrackedBiomarker: Codable, Equatable, Identifiable, Sendable {
    var id: String { code }
    let code: String
    let name: String
    let category: String
    let unit: String?
    let directionality: String
    let latestValue: Double?
    let qualifier: String
    let displayValue: String
    let panelDate: String
    let source: String
    let unitVerified: Bool
    let labRefLow: Double?
    let labRefHigh: Double?
    let optimalLow: Double?
    let optimalHigh: Double?
    let computedBand: String
    let deltaVsPrior: Double?
    let history: [BiomarkerHistoryPoint]

    enum CodingKeys: String, CodingKey {
        case code, name, category, unit, directionality, qualifier, source, history
        case latestValue = "latest_value"
        case displayValue = "display_value"
        case panelDate = "panel_date"
        case unitVerified = "unit_verified"
        case labRefLow = "lab_ref_low"
        case labRefHigh = "lab_ref_high"
        case optimalLow = "optimal_low"
        case optimalHigh = "optimal_high"
        case computedBand = "computed_band"
        case deltaVsPrior = "delta_vs_prior"
    }
}

struct BiomarkerHistoryPoint: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(panelDate)-\(source)-\(qualifier)\(value.map { String($0) } ?? "nil")" }
    let panelDate: String
    let value: Double?
    let qualifier: String
    let source: String
    let computedBand: String

    enum CodingKeys: String, CodingKey {
        case panelDate = "panel_date"
        case value, qualifier, source
        case computedBand = "computed_band"
    }
}

struct AvailableBiomarker: Codable, Equatable, Identifiable, Sendable {
    var id: String { code }
    let code: String
    let name: String
    let category: String
    let unit: String?
    let latestDate: String

    enum CodingKeys: String, CodingKey {
        case code, name, category, unit
        case latestDate = "latest_date"
    }
}

// MARK: - Nutrition Extension Summary

struct NutritionSummaryResponse: Codable, Equatable, Sendable {
    let extensionId: String
    let day: String
    let today: NutritionDayTotals?
    let target: NutritionDailyTarget?
    let remaining: NutritionDayTotals?
    let meals: [NutritionMealEntry]
    let rolling7d: NutritionRolling7d?

    enum CodingKeys: String, CodingKey {
        case extensionId = "extension_id"
        case day, today, target, remaining, meals
        case rolling7d = "rolling_7d"
    }
}

struct NutritionDayTotals: Codable, Equatable, Sendable {
    let kcal: Double?
    let proteinG: Double?
    let carbsG: Double?
    let fatG: Double?
    let mealCount: Int?

    enum CodingKeys: String, CodingKey {
        case kcal
        case proteinG = "protein_g"
        case carbsG = "carbs_g"
        case fatG = "fat_g"
        case mealCount = "meal_count"
    }
}

struct NutritionDailyTarget: Codable, Equatable, Sendable {
    let day: String
    let targetKcal: Double?
    let proteinG: Double?
    let carbsG: Double?
    let fatG: Double?
    let tdee: Double?
    let addbackKcal: Double?
    let recoLabel: String?

    enum CodingKeys: String, CodingKey {
        case day, tdee
        case targetKcal = "target_kcal"
        case proteinG = "protein_g"
        case carbsG = "carbs_g"
        case fatG = "fat_g"
        case addbackKcal = "addback_kcal"
        case recoLabel = "reco_label"
    }
}

struct NutritionMealEntry: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let day: String
    let loggedAt: String
    let meal: String
    let description: String
    let kcal: Double?
    let proteinG: Double?
    let carbsG: Double?
    let fatG: Double?
    let source: String
    let confidence: String

    enum CodingKeys: String, CodingKey {
        case id, day, meal, description, kcal, source, confidence
        case loggedAt = "logged_at"
        case proteinG = "protein_g"
        case carbsG = "carbs_g"
        case fatG = "fat_g"
    }
}

struct NutritionRolling7d: Codable, Equatable, Sendable {
    let daysLogged: Int
    let pairedTargetDays: Int
    let proteinHitDays: Int
    let kcalUnderDays: Int
    let avgKcal: Double?
    let avgProteinG: Double?

    enum CodingKeys: String, CodingKey {
        case daysLogged = "days_logged"
        case pairedTargetDays = "paired_target_days"
        case proteinHitDays = "protein_hit_days"
        case kcalUnderDays = "kcal_under_days"
        case avgKcal = "avg_kcal"
        case avgProteinG = "avg_protein_g"
    }
}

struct NutritionQuickLogRequest: Codable, Sendable {
    let clientEntryUuid: String
    let day: String
    let meal: String
    let description: String
    let kcal: Double
    let proteinG: Double
    let carbsG: Double
    let fatG: Double
    let source: String
    let confidence: String

    enum CodingKeys: String, CodingKey {
        case day, meal, description, kcal, source, confidence
        case clientEntryUuid = "client_entry_uuid"
        case proteinG = "protein_g"
        case carbsG = "carbs_g"
        case fatG = "fat_g"
    }
}

// MARK: - Offline Encrypted Snapshot Envelope

struct ExtensionSnapshotCache: Codable, Equatable, Sendable {
    let savedAt: Date
    let serverURL: String?
    let extensions: [ExtensionDescriptor]
    let dexa: DexaSummaryResponse?
    let bloodTests: BloodTestsSummaryResponse?
    let nutrition: NutritionSummaryResponse?

    init(
        savedAt: Date,
        serverURL: String? = nil,
        extensions: [ExtensionDescriptor],
        dexa: DexaSummaryResponse?,
        bloodTests: BloodTestsSummaryResponse?,
        nutrition: NutritionSummaryResponse?
    ) {
        self.savedAt = savedAt
        self.serverURL = serverURL
        self.extensions = extensions
        self.dexa = dexa
        self.bloodTests = bloodTests
        self.nutrition = nutrition
    }
}
