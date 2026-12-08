import MeatcheckCore

/// Visual presets only; a slider previews every value between them without affecting tracking.
enum PetPreview: String, CaseIterable, Identifiable {
    case green, orange, red
    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var level: Double {
        switch self { case .green: return 1; case .orange: return 0.5; case .red: return 0 }
    }
    var mood: BuddyMood {
        switch self { case .green: return .driving; case .orange: return .cruise; case .red: return .passenger }
    }
}
