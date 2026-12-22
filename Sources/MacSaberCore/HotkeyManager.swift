import AppKit
import Carbon
import MacSaberShared
import SwiftUI

@MainActor
public final class HotkeyManager {
    public static let shared = HotkeyManager()

    private struct Registration {
        let id: UInt32
        let ref: EventHotKeyRef
        let handler: () -> Void
    }

    private var registrations: [String: Registration] = [:]
    private var idToName: [UInt32: String] = [:]
    private var nextID: UInt32 = 1
    private var eventHandlerRef: EventHandlerRef?

    private init() {
        installEventHandler()
    }

    private func installEventHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return noErr }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr else { return status }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                DispatchQueue.main.async {
                    manager.handleHotKey(id: id)
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )
    }

    private func handleHotKey(id: UInt32) {
        guard let name = idToName[id], let reg = registrations[name] else { return }
        reg.handler()
    }

    public func register(name: String, hotkey: HotkeyConfig, handler: @escaping () -> Void) {
        unregister(name: name)

        let id = nextID
        nextID += 1
        let hotKeyID = EventHotKeyID(signature: 0x4D534252, id: id) // 'MSBR'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            hotkey.keyCode,
            hotkey.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            registrations[name] = Registration(id: id, ref: ref, handler: handler)
            idToName[id] = name
        }
    }

    public func unregister(name: String) {
        guard let reg = registrations.removeValue(forKey: name) else { return }
        UnregisterEventHotKey(reg.ref)
        idToName.removeValue(forKey: reg.id)
    }
}

public struct HotkeyRecorderView: View {
    @Binding public var hotkey: HotkeyConfig
    @State private var isRecording = false
    @State private var monitor: Any?

    public init(hotkey: Binding<HotkeyConfig>) {
        self._hotkey = hotkey
    }

    public var body: some View {
        HStack(spacing: 8) {
            Button {
                toggleRecording()
            } label: {
                Text(isRecording ? "请按下快捷键..." : hotkey.displayString)
                    .font(.system(.body, design: .monospaced))
                    .frame(minWidth: 110)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(isRecording ? Color.accentColor.opacity(0.2) : Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(isRecording ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)

            if isRecording {
                Button("取消") {
                    stopRecording()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func toggleRecording() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Escape cancels recording
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var carbonMods: UInt32 = 0
            if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }
            if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
            if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }
            if flags.contains(.control) { carbonMods |= UInt32(controlKey) }

            // Require at least one modifier key so we don't hijack normal typing
            guard carbonMods != 0 else { return nil }
            hotkey = HotkeyConfig(keyCode: UInt32(event.keyCode), modifiers: carbonMods)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
