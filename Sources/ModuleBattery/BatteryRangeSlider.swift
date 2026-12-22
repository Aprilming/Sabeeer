import SwiftUI

/// Dual-thumb battery charge limit range slider matching macOS native charge-control visual design:
/// - Yellow: 0% ... lowerLimit% (recharge trigger zone)
/// - Green:  lowerLimit% ... upperLimit% (healthy target sailing band)
/// - Gray:   upperLimit% ... 100% (restricted upper zone)
public struct BatteryRangeSlider: View {
    @Binding public var lowerLimit: Int
    @Binding public var upperLimit: Int
    public var currentPercentage: Int?
    public var isInteractive: Bool

    @State private var activeThumb: ActiveThumb?

    private enum ActiveThumb {
        case lower
        case upper
    }

    private let minLower = 10
    private let minUpper = 40
    private let maxUpper = 100
    private let minGap = 5

    public init(
        lowerLimit: Binding<Int>,
        upperLimit: Binding<Int>,
        currentPercentage: Int? = nil,
        isInteractive: Bool = true
    ) {
        self._lowerLimit = lowerLimit
        self._upperLimit = upperLimit
        self.currentPercentage = currentPercentage
        self.isInteractive = isInteractive
    }

    public var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let width = max(geo.size.width, 40)
                let barHeight: CGFloat = 24
                let thumbWidth: CGFloat = 8
                let thumbHeight: CGFloat = 32
                let topLabelHeight: CGFloat = 17
                let barY = topLabelHeight + (thumbHeight - barHeight) / 2

                let lowerRatio = CGFloat(clampedLower) / 100.0
                let upperRatio = CGFloat(clampedUpper) / 100.0
                let lowerX = lowerRatio * width
                let upperX = upperRatio * width

                ZStack(alignment: .topLeading) {
                    // Upper limit label above upper thumb
                    Text("\(clampedUpper)%")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color(nsColor: .systemBlue))
                        .fixedSize()
                        .position(x: clampedLabelX(upperX, totalWidth: width), y: 8)

                    // Segmented capsule track
                    HStack(spacing: 0) {
                        Rectangle()
                            .fill(Color(red: 1.0, green: 0.87, blue: 0.28))
                            .frame(width: max(0, lowerX))
                        Rectangle()
                            .fill(Color(red: 0.22, green: 0.90, blue: 0.30))
                            .frame(width: max(0, upperX - lowerX))
                        Rectangle()
                            .fill(Color.secondary.opacity(0.28))
                            .frame(maxWidth: .infinity)
                    }
                    .frame(width: width, height: barHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.black.opacity(0.06), lineWidth: 0.5)
                    )
                    .offset(y: barY)

                    // Subtle current battery level notch on the bar
                    if let current = currentPercentage {
                        let currentX = CGFloat(min(max(current, 0), 100)) / 100.0 * width
                        Capsule()
                            .fill(Color.white.opacity(0.85))
                            .frame(width: 2, height: barHeight - 6)
                            .shadow(color: .black.opacity(0.25), radius: 1, x: 0, y: 0)
                            .position(x: currentX, y: barY + barHeight / 2)
                            .allowsHitTesting(false)
                    }

                    // Lower thumb
                    Capsule()
                        .fill(activeThumb == .lower ? Color(nsColor: .controlAccentColor) : Color(white: 0.53))
                        .frame(width: thumbWidth, height: thumbHeight)
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(0.45), lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(0.18), radius: 2, x: 0, y: 1)
                        .position(x: clampedThumbX(lowerX, thumbWidth: thumbWidth, totalWidth: width), y: topLabelHeight + thumbHeight / 2)

                    // Upper thumb
                    Capsule()
                        .fill(activeThumb == .upper ? Color(nsColor: .controlAccentColor) : Color(white: 0.53))
                        .frame(width: thumbWidth, height: thumbHeight)
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(0.45), lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(0.18), radius: 2, x: 0, y: 1)
                        .position(x: clampedThumbX(upperX, thumbWidth: thumbWidth, totalWidth: width), y: topLabelHeight + thumbHeight / 2)

                    // Lower limit label below lower thumb
                    Text("\(clampedLower)%")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color(nsColor: .systemBlue))
                        .fixedSize()
                        .position(x: clampedLabelX(lowerX, totalWidth: width), y: topLabelHeight + thumbHeight + 9)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard isInteractive else { return }
                            let x = value.location.x
                            if activeThumb == nil {
                                let distLower = abs(x - lowerX)
                                let distUpper = abs(x - upperX)
                                activeThumb = distLower <= distUpper ? .lower : .upper
                            }
                            let pct = Int(((x / width) * 100.0).rounded())
                            switch activeThumb {
                            case .lower:
                                let maxAllowed = max(minLower, clampedUpper - minGap)
                                let next = min(max(pct, minLower), maxAllowed)
                                if lowerLimit != next {
                                    lowerLimit = next
                                }
                            case .upper:
                                let minAllowed = max(minUpper, clampedLower + minGap)
                                let next = min(max(pct, minAllowed), maxUpper)
                                if upperLimit != next {
                                    upperLimit = next
                                }
                            case .none:
                                break
                            }
                        }
                        .onEnded { _ in
                            activeThumb = nil
                        }
                )
            }
            .frame(height: 68)
            .opacity(isInteractive ? 1.0 : 0.72)
        }
    }

    private var clampedUpper: Int {
        min(max(upperLimit, minUpper), maxUpper)
    }

    private var clampedLower: Int {
        min(max(lowerLimit, minLower), max(minLower, clampedUpper - minGap))
    }

    private func clampedThumbX(_ rawX: CGFloat, thumbWidth: CGFloat, totalWidth: CGFloat) -> CGFloat {
        let half = thumbWidth / 2
        return min(max(rawX, half), totalWidth - half)
    }

    private func clampedLabelX(_ rawX: CGFloat, totalWidth: CGFloat) -> CGFloat {
        min(max(rawX, 18), totalWidth - 18)
    }
}
