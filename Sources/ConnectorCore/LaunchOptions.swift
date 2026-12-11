import Foundation

/// Launch overrides follow Lightscale's hook settings; frame cap was verified in v0.25.
/// Choices follow Lightscale's game UI, not every value accepted by the hook parser.
public enum LaunchSetting: CaseIterable, Hashable {
    case frameGeneration, frameCap, mode, dlssReplacement, displayScaling, hud
    case motionDetail, pacingBuffer, nssQuality, scalerSharpness, hudSize

    public struct Choice: Hashable {
        public let value: String
        public let label: String
    }

    public var title: String {
        switch self {
        case .frameGeneration: "Frame generation"
        case .frameCap: "Frame rate limit"
        case .mode: "Frame generation mode"
        case .dlssReplacement: "DLSS replacement"
        case .displayScaling: "Display scaling"
        case .hud: "Performance HUD"
        case .motionDetail: "Motion detail"
        case .pacingBuffer: "Pacing buffer"
        case .nssQuality: "NSS quality"
        case .scalerSharpness: "Scaling sharpness"
        case .hudSize: "HUD size"
        }
    }

    public var choices: [Choice] {
        switch self {
        case .frameGeneration: [Choice(value: "0", label: "Off"), Choice(value: "2", label: "2×"), Choice(value: "4", label: "4×")]
        case .frameCap: [Choice(value: "0", label: "Off"), Choice(value: "auto", label: "Auto")] +
            [30, 40, 45, 60, 90, 120].map { Choice(value: String($0), label: "\($0) FPS") }
        case .mode: [Choice(value: "1", label: "Performance"), Choice(value: "0", label: "Quality")]
        case .dlssReplacement: [Choice(value: "metalfx", label: "MetalFX"), Choice(value: "nss", label: "NSS")]
        case .displayScaling:
            [("off", "Off"), ("ls1", "LS1"), ("fsr", "FSR 1"), ("nis", "NIS"), ("bcas", "BCAS"),
             ("bicubic", "Bicubic"), ("nearest", "Nearest")].map { Choice(value: $0.0, label: $0.1) }
        case .hud: [Choice(value: "1", label: "On"), Choice(value: "0", label: "Off")]
        case .nssQuality: ["fast", "mid", "high"].map { Choice(value: $0, label: $0.capitalized) }
        case .motionDetail: Self.percentages(25...100, step: 5)
        case .pacingBuffer: (0...20).map { Choice(value: String($0), label: "\($0) ms") }
        case .scalerSharpness: Self.percentages(0...100, step: 25)
        case .hudSize: Self.percentages(75...200, step: 25)
        }
    }

    private static func percentages(_ range: ClosedRange<Int>, step: Int) -> [Choice] {
        stride(from: range.lowerBound, through: range.upperBound, by: step).map {
            Choice(value: String(Double($0) / 100), label: "\($0)%")
        }
    }

    fileprivate func assignments(for value: String) -> String {
        switch self {
        case .frameGeneration: value == "0" ? "LSFG_FG=0" : "LSFG_FG=1 LSFG_MULTIPLIER=\(value)"
        case .frameCap: "LSFG_FPS_CAP=\(value)"
        case .mode: "LSFG_PERFORMANCE=\(value)"
        case .dlssReplacement: "LSFG_UPSCALER=\(value)"
        case .displayScaling: "LSFG_SCALER=\(value)"
        case .hud: "LSFG_HUD=\(value)"
        case .motionDetail: "LSFG_FLOW_SCALE=\(value)"
        case .pacingBuffer: "LSFG_BUFFER_MS=\(value)"
        case .nssQuality: "LSFG_NSS_QUALITY=\(value)"
        case .scalerSharpness: "LSFG_SCALER_SHARPNESS=\(value)"
        case .hudSize: "LSFG_HUD_SCALE=\(value)"
        }
    }
}

public struct LaunchOptions: Equatable {
    private var overrides: [LaunchSetting: String] = [:]
    public init() {}

    public var isEmpty: Bool { overrides.isEmpty }

    public subscript(setting: LaunchSetting) -> String? { overrides[setting] }

    /// nil inherits the hook's existing profile/environment. Only listed UI values may reach a shell.
    public mutating func set(_ setting: LaunchSetting, to value: String?) throws {
        if let value, !setting.choices.contains(where: { $0.value == value }) {
            throw Problem("Choose a listed value for \(setting.title.lowercased()), or use the Lightscale setting.")
        }
        overrides[setting] = value
    }

    var assignments: [String] {
        LaunchSetting.allCases.compactMap { setting in
            overrides[setting].map { setting.assignments(for: $0) }
        }
    }
}
