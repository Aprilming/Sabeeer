import CoreGraphics
import Foundation

/// How a display property (brightness / contrast) is currently being driven.
public enum DisplayControlTransport: String, Equatable, Hashable {
    case native
    case ddc
    case software
    case unavailable

    public var displayName: String {
        switch self {
        case .native: return "原生"
        case .ddc: return "DDC"
        case .software: return "软件"
        case .unavailable: return "不可用"
        }
    }
}

/// Immutable metadata describing one online display.
public struct DisplayDescriptor: Identifiable, Equatable, Hashable {
    public let displayID: CGDirectDisplayID
    public let stableID: String
    public let name: String
    public let isBuiltin: Bool
    public let isMain: Bool
    public let vendorNumber: UInt32
    public let modelNumber: UInt32
    public let serialNumber: UInt32
    public let pixelWidth: Int
    public let pixelHeight: Int

    public var id: CGDirectDisplayID { displayID }
    public var locationLabel: String { isBuiltin ? "内置" : "外置" }
    public var symbolName: String { isBuiltin ? "laptopcomputer" : "display" }

    public init(
        displayID: CGDirectDisplayID,
        stableID: String,
        name: String,
        isBuiltin: Bool,
        isMain: Bool,
        vendorNumber: UInt32 = 0,
        modelNumber: UInt32 = 0,
        serialNumber: UInt32 = 0,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0
    ) {
        self.displayID = displayID
        self.stableID = stableID
        self.name = name
        self.isBuiltin = isBuiltin
        self.isMain = isMain
        self.vendorNumber = vendorNumber
        self.modelNumber = modelNumber
        self.serialNumber = serialNumber
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

/// Pure UI capability decision derived from the three-state DDC diagnostics.
public struct DisplayCapabilities: Equatable {
    public let isProbingPlaceholder: Bool
    public let placeholderText: String
    public let showsBrightnessSlider: Bool
    public let showsContrastSlider: Bool
    public let usesGammaBrightnessFallback: Bool
    public let brightnessLabel: String
    public let contrastLabel: String?
    public let contrastUnavailableReason: String?
    public let powerState: DDCFeatureSupportState
    public let powerStateLabel: String
    public let showsPowerControls: Bool
    public let powerUnavailableReason: String?

    public init(
        isProbingPlaceholder: Bool,
        placeholderText: String,
        showsBrightnessSlider: Bool,
        showsContrastSlider: Bool,
        usesGammaBrightnessFallback: Bool,
        brightnessLabel: String,
        contrastLabel: String?,
        contrastUnavailableReason: String?,
        powerState: DDCFeatureSupportState,
        powerStateLabel: String,
        showsPowerControls: Bool,
        powerUnavailableReason: String?
    ) {
        self.isProbingPlaceholder = isProbingPlaceholder
        self.placeholderText = placeholderText
        self.showsBrightnessSlider = showsBrightnessSlider
        self.showsContrastSlider = showsContrastSlider
        self.usesGammaBrightnessFallback = usesGammaBrightnessFallback
        self.brightnessLabel = brightnessLabel
        self.contrastLabel = contrastLabel
        self.contrastUnavailableReason = contrastUnavailableReason
        self.powerState = powerState
        self.powerStateLabel = powerStateLabel
        self.showsPowerControls = showsPowerControls
        self.powerUnavailableReason = powerUnavailableReason
    }
}

/// Live per-display state exposed to the UI.
public struct DisplayControlState: Identifiable, Equatable {
    public let descriptor: DisplayDescriptor
    public var brightness: Double
    public var contrast: Double
    public var brightnessTransport: DisplayControlTransport
    public var contrastTransport: DisplayControlTransport
    public var supportsDDC: Bool
    public var isProbing: Bool
    public var lastError: String?
    /// Latest three-state DDC diagnostics for this display (nil for built-in displays).
    public var diagnostics: DisplayDDCDiagnostics?

    public var id: CGDirectDisplayID { descriptor.displayID }
    public var stableID: String { descriptor.stableID }
    public var isBuiltin: Bool { descriptor.isBuiltin }

    /// Safety floors preventing a 0% drag from blacking out a built-in panel or
    /// flattening an external monitor to unreadable gray.
    public static let minimumBrightnessPercent: Double = 10
    public static let minimumContrastPercent: Double = 10

    public init(
        descriptor: DisplayDescriptor,
        brightness: Double = 100,
        contrast: Double = 100,
        brightnessTransport: DisplayControlTransport = .software,
        contrastTransport: DisplayControlTransport = .software,
        supportsDDC: Bool = false,
        isProbing: Bool = false,
        lastError: String? = nil,
        diagnostics: DisplayDDCDiagnostics? = nil
    ) {
        self.descriptor = descriptor
        self.brightness = Self.clampBrightness(brightness)
        self.contrast = Self.clampContrast(contrast)
        self.brightnessTransport = brightnessTransport
        self.contrastTransport = contrastTransport
        self.supportsDDC = supportsDDC
        self.isProbing = isProbing
        self.lastError = lastError
        self.diagnostics = diagnostics
    }

    public func featureState(for vcpCode: UInt8) -> DDCFeatureSupportState? {
        guard !isBuiltin else { return nil }
        return diagnostics?.state(for: vcpCode)
    }

    /// While an external display probe is running we must not pretend any capability.
    public var isProbingPlaceholder: Bool {
        !isBuiltin && isProbing
    }

    public var usesGammaBrightnessFallback: Bool {
        brightnessTransport == .software
    }

    public var showsBrightnessSlider: Bool {
        if isProbingPlaceholder { return false }
        if isBuiltin { return brightnessTransport != .unavailable }
        return brightnessTransport == .ddc || brightnessTransport == .software
    }

    /// External contrast is shown only when VCP 0x12 was explicitly reported `supported`.
    public var showsContrastSlider: Bool {
        if isProbingPlaceholder { return false }
        if isBuiltin { return contrastTransport != .unavailable }
        if let diagnostics {
            return diagnostics.state(for: DDCVCP.contrast) == .supported
        }
        return contrastTransport == .ddc
    }

    public var contrastUnavailableReason: String? {
        guard !isBuiltin, !isProbingPlaceholder, !showsContrastSlider else { return nil }
        let state = diagnostics?.state(for: DDCVCP.contrast)
        return "对比度 DDC 不可用（0x12 \(state?.rawValue ?? "blocked")）"
    }

    public var powerControlState: DDCFeatureSupportState {
        if isBuiltin || isProbingPlaceholder { return .blocked }
        return diagnostics?.state(for: DDCVCP.powerMode) ?? .blocked
    }

    public var supportsPowerControl: Bool {
        !isBuiltin && !isProbingPlaceholder && powerControlState == .supported
    }

    public var powerUnavailableReason: String? {
        guard !isBuiltin, !isProbingPlaceholder, !supportsPowerControl else { return nil }
        return "电源控制不可用（0xD6 \(powerControlState.rawValue)）"
    }

    public var capabilities: DisplayCapabilities {
        let probing = isProbingPlaceholder
        let brightnessLabel: String
        if isBuiltin {
            brightnessLabel = brightnessTransport.displayName
        } else if probing {
            brightnessLabel = "探测中"
        } else if brightnessTransport == .ddc {
            brightnessLabel = "DDC"
        } else if brightnessTransport == .software {
            brightnessLabel = "Gamma 兜底"
        } else {
            brightnessLabel = "不可用"
        }

        let contrastLabel: String?
        if showsContrastSlider {
            contrastLabel = isBuiltin ? contrastTransport.displayName : "DDC"
        } else {
            contrastLabel = nil
        }

        let powerState = powerControlState
        return DisplayCapabilities(
            isProbingPlaceholder: probing,
            placeholderText: "正在探测 DDC 能力...",
            showsBrightnessSlider: showsBrightnessSlider,
            showsContrastSlider: showsContrastSlider,
            usesGammaBrightnessFallback: !probing && usesGammaBrightnessFallback,
            brightnessLabel: brightnessLabel,
            contrastLabel: contrastLabel,
            contrastUnavailableReason: contrastUnavailableReason,
            powerState: powerState,
            powerStateLabel: isBuiltin ? "内置原生" : (probing ? "探测中" : powerState.rawValue),
            showsPowerControls: supportsPowerControl,
            powerUnavailableReason: powerUnavailableReason
        )
    }

    public static func clampPercent(_ value: Double) -> Double {
        guard value.isFinite else { return 100 }
        return min(max(value, 0), 100)
    }

    public static func clampBrightness(_ value: Double) -> Double {
        guard value.isFinite else { return 100 }
        return min(max(value, minimumBrightnessPercent), 100)
    }

    public static func clampContrast(_ value: Double) -> Double {
        guard value.isFinite else { return 100 }
        return min(max(value, minimumContrastPercent), 100)
    }

    public mutating func setBrightness(_ value: Double) {
        brightness = Self.clampBrightness(value)
    }

    public mutating func setContrast(_ value: Double) {
        contrast = Self.clampContrast(value)
    }

    public mutating func resetToDefaults() {
        brightness = 100
        contrast = 100
    }

    public var brightnessPercentText: String {
        "\(Int(brightness.rounded()))%"
    }

    public var contrastPercentText: String {
        "\(Int(contrast.rounded()))%"
    }
}

/// Pure plan describing how a reset should treat each display: hardware dimensions
/// (native/DDC) reset to 50% and are written to the hardware, while software/unavailable
/// dimensions reset to 100% and restore their original Gamma table when needed.
public struct DisplayResetPlan: Equatable {
    public let brightness: Double
    public let contrast: Double
    public let restoreSoftwareGamma: Bool
    public let needsNativeBrightnessWrite: Bool
    public let needsDDCBrightnessWrite: Bool
    public let needsDDCContrastWrite: Bool

    public init(
        brightness: Double,
        contrast: Double,
        restoreSoftwareGamma: Bool,
        needsNativeBrightnessWrite: Bool,
        needsDDCBrightnessWrite: Bool,
        needsDDCContrastWrite: Bool
    ) {
        self.brightness = brightness
        self.contrast = contrast
        self.restoreSoftwareGamma = restoreSoftwareGamma
        self.needsNativeBrightnessWrite = needsNativeBrightnessWrite
        self.needsDDCBrightnessWrite = needsDDCBrightnessWrite
        self.needsDDCContrastWrite = needsDDCContrastWrite
    }
}

public enum DisplayResetPolicy {
    /// Fixed reset target for hardware-controlled dimensions (native brightness, DDC brightness/contrast).
    public static let hardwareResetPercent: Double = 50
    /// Fixed reset target for software-controlled and unavailable dimensions.
    public static let softwareResetPercent: Double = 100

    public static func plan(for state: DisplayControlState) -> DisplayResetPlan {
        let brightnessUsesNative = state.brightnessTransport == .native
        let brightnessUsesDDC = state.brightnessTransport == .ddc
        let contrastUsesDDC = state.contrastTransport == .ddc
        let brightnessUsesSoftware = state.brightnessTransport == .software
        let contrastUsesSoftware = state.contrastTransport == .software

        return DisplayResetPlan(
            brightness: brightnessUsesNative || brightnessUsesDDC
                ? hardwareResetPercent
                : softwareResetPercent,
            contrast: contrastUsesDDC
                ? hardwareResetPercent
                : softwareResetPercent,
            restoreSoftwareGamma: brightnessUsesSoftware || contrastUsesSoftware,
            needsNativeBrightnessWrite: brightnessUsesNative,
            needsDDCBrightnessWrite: brightnessUsesDDC,
            needsDDCContrastWrite: contrastUsesDDC
        )
    }
}
