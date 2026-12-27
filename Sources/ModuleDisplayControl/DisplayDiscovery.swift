import AppKit
import CoreGraphics
import Foundation
import IOKit

/// Enumerates online displays and resolves human readable names / stable identifiers.
public enum DisplayDiscovery {
    public static func stableIdentifier(
        vendor: UInt32,
        model: UInt32,
        serial: UInt32,
        displayID: CGDirectDisplayID
    ) -> String {
        let base = String(format: "%04X-%04X", vendor, model)
        if serial != 0 {
            return "\(base)-\(String(format: "%08X", serial))"
        }
        return "\(base)-id\(displayID)"
    }

    @MainActor
    public static func currentDisplays() -> [DisplayDescriptor] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        var actual: UInt32 = 0
        guard CGGetOnlineDisplayList(count, &ids, &actual) == .success else { return [] }
        let onlineIDs = Array(ids.prefix(Int(actual)))
        let screenNames = localizedScreenNames()

        let descriptors = onlineIDs.map { displayID -> DisplayDescriptor in
            let isBuiltin = CGDisplayIsBuiltin(displayID) != 0
            let isMain = CGDisplayIsMain(displayID) != 0
            let vendor = CGDisplayVendorNumber(displayID)
            let model = CGDisplayModelNumber(displayID)
            let serial = CGDisplaySerialNumber(displayID)
            let stableID = stableIdentifier(vendor: vendor, model: model, serial: serial, displayID: displayID)

            let resolvedName: String
            if let screenName = screenNames[displayID], !screenName.isEmpty {
                resolvedName = screenName
            } else if let ioKitName = iokitProductName(vendor: vendor, model: model, serial: serial), !ioKitName.isEmpty {
                resolvedName = ioKitName
            } else if isBuiltin {
                resolvedName = "内置显示器"
            } else {
                resolvedName = "外置显示器 \(String(format: "%04X:%04X", vendor, model))"
            }

            let bounds = CGDisplayBounds(displayID)
            return DisplayDescriptor(
                displayID: displayID,
                stableID: stableID,
                name: resolvedName,
                isBuiltin: isBuiltin,
                isMain: isMain,
                vendorNumber: vendor,
                modelNumber: model,
                serialNumber: serial,
                pixelWidth: Int(bounds.width),
                pixelHeight: Int(bounds.height)
            )
        }

        return descriptors.sorted { lhs, rhs in
            if lhs.isBuiltin != rhs.isBuiltin { return lhs.isBuiltin && !rhs.isBuiltin }
            if lhs.isMain != rhs.isMain { return lhs.isMain && !rhs.isMain }
            return lhs.displayID < rhs.displayID
        }
    }

    @MainActor
    private static func localizedScreenNames() -> [CGDirectDisplayID: String] {
        var names: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let displayID = CGDirectDisplayID(number.uint32Value)
            let name = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                names[displayID] = name
            }
        }
        return names
    }

    private static func iokitProductName(vendor: UInt32, model: UInt32, serial: UInt32) -> String? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IODisplayConnect"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }

            let candidateVendor = propertyUInt32(service, "DisplayVendorID")
            let candidateModel = propertyUInt32(service, "DisplayProductID")
            let candidateSerial = propertyUInt32(service, "DisplaySerialNumber")
            guard candidateVendor == vendor, candidateModel == model else { continue }
            if serial != 0, let candidateSerial, candidateSerial != serial { continue }

            if let dictionary = propertyValue(service, "DisplayProductName") as? [String: Any] {
                if let name = dictionary["en_US"] as? String ?? dictionary.values.compactMap({ $0 as? String }).first {
                    return name
                }
            }
        }
        return nil
    }

    private static func propertyUInt32(_ service: io_service_t, _ key: String) -> UInt32? {
        (propertyValue(service, key) as? NSNumber)?.uint32Value
    }

    private static func propertyValue(_ service: io_service_t, _ key: String) -> Any? {
        guard let unmanaged = IORegistryEntryCreateCFProperty(
            service,
            key as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively)
        ) else { return nil }
        return unmanaged.takeRetainedValue()
    }
}
