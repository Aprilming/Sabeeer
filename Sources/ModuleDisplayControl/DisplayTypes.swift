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
        lastError: String? = nil
    ) {
        self.descriptor = descriptor
        self.brightness = Self.clampBrightness(brightness)
        self.contrast = Self.clampContrast(contrast)
        self.brightnessTransport = brightnessTransport
        self.contrastTransport = contrastTransport
        self.supportsDDC = supportsDDC
        self.isProbing = isProbing
        self.lastError = lastError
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

/// Pure plan describing how a reset should treat each display without overwriting
/// hardware brightness/contrast that the user already tuned on the monitor itself.
public struct DisplayResetPlan: Equatable {
    public let brightness: Double
    public let contrast: Double
    public let restoreSoftwareGamma: Bool
    public let needsNativeBrightnessReadBack: Bool
    public let needsDDCBrightnessReadBack: Bool
    public let needsDDCContrastReadBack: Bool

    public init(
        brightness: Double,
        contrast: Double,
        restoreSoftwareGamma: Bool,
        needsNativeBrightnessReadBack: Bool,
        needsDDCBrightnessReadBack: Bool,
        needsDDCContrastReadBack: Bool
    ) {
        self.brightness = brightness
        self.contrast = contrast
        self.restoreSoftwareGamma = restoreSoftwareGamma
        self.needsNativeBrightnessReadBack = needsNativeBrightnessReadBack
        self.needsDDCBrightnessReadBack = needsDDCBrightnessReadBack
        self.needsDDCContrastReadBack = needsDDCContrastReadBack
    }
}

public enum DisplayResetPolicy {
    /// Software-controlled dimensions reset to neutral 100% and restore their Gamma table;
    /// native/DDC dimensions keep the current hardware values and request a read-back.
    public static func plan(for state: DisplayControlState) -> DisplayResetPlan {
        let brightnessUsesSoftware = state.brightnessTransport == .software
        let contrastUsesSoftware = state.contrastTransport == .software

        let brightness: Double
        if brightnessUsesSoftware || state.brightnessTransport == .unavailable {
            brightness = 100
        } else {
            brightness = state.brightness
        }

        let contrast: Double
        if contrastUsesSoftware || state.contrastTransport == .unavailable {
            contrast = 100
        } else {
            contrast = state.contrast
        }

        return DisplayResetPlan(
            brightness: brightness,
            contrast: contrast,
            restoreSoftwareGamma: brightnessUsesSoftware || contrastUsesSoftware,
            needsNativeBrightnessReadBack: state.brightnessTransport == .native,
            needsDDCBrightnessReadBack: state.brightnessTransport == .ddc,
            needsDDCContrastReadBack: state.contrastTransport == .ddc
        )
    }
}
