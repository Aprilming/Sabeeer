import AppKit
import MacSaberCore
import SwiftUI

/// Floating countdown prompt shown when an automatic update check discovers a new version
/// and `config.update.autoInstall` is enabled. If the user does not decline within 5 seconds,
/// the update automatically downloads and installs.
@MainActor
final class UpdateAutoInstallPromptController: NSObject, NSWindowDelegate {
    static let shared = UpdateAutoInstallPromptController()

    private var panel: NSPanel?
    private var state: UpdateAutoInstallPromptState?
    private var activeRelease: SabeeerReleaseInfo?

    private override init() {
        super.init()
    }

    func present(
        release: SabeeerReleaseInfo,
        currentVersion: String,
        countdownSeconds: Int = UpdateService.autoInstallCountdownSeconds,
        onConfirmInstall: @escaping () -> Void,
        onDecline: @escaping () -> Void
    ) {
        // Avoid replacing an already-visible prompt for the same version.
        if activeRelease?.version == release.version, panel?.isVisible == true {
            return
        }
        dismiss()

        activeRelease = release
        let promptState = UpdateAutoInstallPromptState(
            release: release,
            currentVersion: currentVersion,
            countdownSeconds: countdownSeconds,
            onConfirmInstall: { [weak self] in
                guard self != nil else { return }
                onConfirmInstall()
            },
            onDecline: { [weak self] in
                self?.dismiss()
                onDecline()
            },
            onCloseWindow: { [weak self] in
                self?.dismiss()
            }
        )
        self.state = promptState

        let rootView = UpdateAutoInstallPromptView(state: promptState)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.setFrameSize(NSSize(width: 360, height: 196))

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: hostingView.fittingSize),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = hostingView
        panel.setContentSize(NSSize(width: 360, height: max(172, hostingView.fittingSize.height)))

        positionPanelTopRight(panel)
        panel.orderFrontRegardless()
        self.panel = panel
        promptState.startCountdown()
    }

    func dismiss() {
        state?.cancelCountdown()
        state = nil
        activeRelease = nil
        if let panel {
            panel.delegate = nil
            panel.orderOut(nil)
            self.panel = nil
        }
    }

    /// Called when an external action (e.g. clicking "下载并更新" in Settings) starts installing,
    /// so we only dismiss if we are still in the pre-install countdown stage.
    func dismissIfStillCountingDown() {
        guard state?.isCountingDown == true else { return }
        dismiss()
    }

    func windowWillClose(_ notification: Notification) {
        if let state, state.isCountingDown {
            state.decline()
        } else {
            dismiss()
        }
    }

    private func positionPanelTopRight(_ panel: NSPanel) {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else {
            panel.center()
            return
        }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let x = visible.maxX - size.width - 16
        let y = visible.maxY - size.height - 16
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

@MainActor
final class UpdateAutoInstallPromptState: ObservableObject {
    let release: SabeeerReleaseInfo
    let currentVersion: String
    let totalSeconds: Int

    @Published private(set) var remainingSeconds: Int
    @Published private(set) var isCountingDown: Bool = true
    @Published private(set) var hasConfirmedInstall: Bool = false

    private let onConfirmInstall: () -> Void
    private let onDecline: () -> Void
    private let onCloseWindow: () -> Void
    private var timer: Timer?

    init(
        release: SabeeerReleaseInfo,
        currentVersion: String,
        countdownSeconds: Int,
        onConfirmInstall: @escaping () -> Void,
        onDecline: @escaping () -> Void,
        onCloseWindow: @escaping () -> Void
    ) {
        self.release = release
        self.currentVersion = currentVersion
        self.totalSeconds = max(1, countdownSeconds)
        self.remainingSeconds = max(1, countdownSeconds)
        self.onConfirmInstall = onConfirmInstall
        self.onDecline = onDecline
        self.onCloseWindow = onCloseWindow
    }

    func startCountdown() {
        cancelCountdown()
        isCountingDown = true
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
    }

    func tick() {
        guard isCountingDown else { return }
        if remainingSeconds > 1 {
            remainingSeconds -= 1
        } else {
            remainingSeconds = 0
            confirmInstallNow()
        }
    }

    func confirmInstallNow() {
        guard !hasConfirmedInstall else { return }
        cancelCountdown()
        hasConfirmedInstall = true
        onConfirmInstall()
    }

    func decline() {
        guard isCountingDown else {
            onCloseWindow()
            return
        }
        cancelCountdown()
        onDecline()
    }

    func close() {
        cancelCountdown()
        onCloseWindow()
    }

    func cancelCountdown() {
        timer?.invalidate()
        timer = nil
        isCountingDown = false
    }
}

private struct UpdateAutoInstallPromptView: View {
    @ObservedObject var state: UpdateAutoInstallPromptState
    @ObservedObject private var updater = UpdateService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("发现 Sabeeer 新版本 v\(state.release.version)")
                        .font(.system(size: 14, weight: .semibold))
                    Text("当前版本 v\(state.currentVersion) → 新版本 v\(state.release.version)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if !state.release.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !state.hasConfirmedInstall {
                ScrollView {
                    Text(state.release.notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 56)
            }

            if !state.hasConfirmedInstall {
                VStack(alignment: .leading, spacing: 6) {
                    Text("是否立即更新？\(state.remainingSeconds) 秒内未拒绝将自动下载并安装")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ProgressView(
                        value: Double(state.totalSeconds - state.remainingSeconds),
                        total: Double(state.totalSeconds)
                    )
                    .progressViewStyle(.linear)
                }

                HStack(spacing: 10) {
                    Spacer()
                    Button("暂不安装") {
                        state.decline()
                    }
                    .keyboardShortcut(.cancelAction)

                    Button("立即安装（\(state.remainingSeconds)s）") {
                        state.confirmInstallNow()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            } else {
                progressFooter
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .frame(width: 360)
    }

    @ViewBuilder
    private var progressFooter: some View {
        switch updater.phase {
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                Text(progress > 0
                    ? "正在下载更新… \(Int((progress * 100).rounded()))%"
                    : "正在连接下载服务器…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .installing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在安装更新，完成后会自动重启 Sabeeer…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(3)
                HStack {
                    Spacer()
                    Button("关闭") {
                        state.close()
                    }
                }
            }

        default:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在准备下载更新…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
