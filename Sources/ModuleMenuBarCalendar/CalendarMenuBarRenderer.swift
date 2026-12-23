import AppKit
import Foundation
import MacSaberShared

public struct CalendarMenuBarAppearance {
    public let image: NSImage?
    public let title: NSAttributedString
    public let accessibilityLabel: String
    public let tooltip: String
}

public enum CalendarMenuBarRenderer {
    public static let iconCanvasSize = NSSize(width: 22, height: 22)

    public static func displayText(
        for date: Date,
        config: CalendarConfig,
        locale: Locale = Locale(identifier: "zh_CN"),
        timeZone: TimeZone = .current
    ) -> String {
        CalendarDateFormatter.menuBarText(
            for: date,
            format: config.effectiveDateFormat,
            locale: locale,
            timeZone: timeZone
        )
    }

    public static func appearance(
        for date: Date,
        config: CalendarConfig,
        locale: Locale = Locale(identifier: "zh_CN"),
        timeZone: TimeZone = .current,
        calendar: Calendar = .current
    ) -> CalendarMenuBarAppearance {
        let text = displayText(for: date, config: config, locale: locale, timeZone: timeZone)
        let shouldShowText = !text.isEmpty
        let shouldShowIcon = !config.hideMenuBarIcon || !shouldShowText
        let image = shouldShowIcon ? renderIcon(date: date, config: config, calendar: calendar) : nil

        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: config.fontSize.menuBarFontSize, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ]
        let title = shouldShowText
            ? NSAttributedString(string: text, attributes: titleAttributes)
            : NSAttributedString(string: "")

        let monthDay = CalendarDateFormatter.monthDayText(for: date, calendar: calendar)
        let weekday = CalendarDateFormatter.weekdayLabel(for: date, calendar: calendar)
        let fullDescription = "\(monthDay) \(weekday) \(CalendarDateFormatter.timeString(for: date, calendar: calendar))"
        return CalendarMenuBarAppearance(
            image: image,
            title: title,
            accessibilityLabel: "菜单栏日历 \(fullDescription)",
            tooltip: "\(fullDescription)（点击打开日历弹窗）"
        )
    }

    public static func renderIcon(
        date: Date,
        config: CalendarConfig,
        calendar: Calendar = .current
    ) -> NSImage {
        let dayNumber = calendar.component(.day, from: date)
        let month = calendar.component(.month, from: date)
        let weekdayIndex = calendar.component(.weekday, from: date) - 1
        let weekday = CalendarWeekday(rawValue: weekdayIndex) ?? .sunday
        let style = config.menuBarIconStyle

        let image = NSImage(size: iconCanvasSize, flipped: false) { rect in
            switch style {
            case .filledDate:
                drawFilledDateIcon(
                    in: rect,
                    dayNumber: dayNumber,
                    month: month,
                    weekday: weekday,
                    config: config
                )
            case .outlinedDate:
                drawOutlinedDateIcon(
                    in: rect,
                    dayNumber: dayNumber,
                    month: month,
                    weekday: weekday,
                    config: config
                )
            case .grid:
                drawGridIcon(in: rect)
            case .minimal:
                drawMinimalIcon(in: rect)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: - Icon styles

    private static func drawFilledDateIcon(
        in rect: NSRect,
        dayNumber: Int,
        month: Int,
        weekday: CalendarWeekday,
        config: CalendarConfig
    ) {
        let box = NSRect(x: 1.5, y: 1.5, width: rect.width - 3, height: rect.height - 3)
        NSColor.labelColor.setFill()
        NSBezierPath(roundedRect: box, xRadius: 4.2, yRadius: 4.2).fill()

        let header = iconHeaderText(month: month, weekday: weekday, config: config)
        let dayString = "\(dayNumber)" as NSString
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.compositingOperation = .destinationOut
        if let header {
            let headerAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 4.5, weight: .semibold),
                .foregroundColor: NSColor.black,
            ]
            let headerSize = header.size(withAttributes: headerAttrs)
            header.draw(
                at: NSPoint(x: box.midX - headerSize.width / 2, y: box.maxY - headerSize.height - 1.3),
                withAttributes: headerAttrs
            )
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .bold),
                .foregroundColor: NSColor.black,
            ]
            let size = dayString.size(withAttributes: attrs)
            dayString.draw(
                at: NSPoint(x: box.midX - size.width / 2, y: box.minY + 1.6),
                withAttributes: attrs
            )
        } else {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: dayNumber >= 10 ? 11 : 12, weight: .bold),
                .foregroundColor: NSColor.black,
            ]
            let size = dayString.size(withAttributes: attrs)
            dayString.draw(
                at: NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2 + 0.2),
                withAttributes: attrs
            )
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawOutlinedDateIcon(
        in rect: NSRect,
        dayNumber: Int,
        month: Int,
        weekday: CalendarWeekday,
        config: CalendarConfig
    ) {
        let box = NSRect(x: 2, y: 2, width: rect.width - 4, height: rect.height - 4)
        let outline = NSBezierPath(roundedRect: box, xRadius: 4.2, yRadius: 4.2)
        outline.lineWidth = 1.35
        NSColor.labelColor.setStroke()
        outline.stroke()

        let header = iconHeaderText(month: month, weekday: weekday, config: config)
        let dayString = "\(dayNumber)" as NSString
        if let header {
            let headerAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 4.5, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]
            let headerSize = header.size(withAttributes: headerAttrs)
            header.draw(
                at: NSPoint(x: box.midX - headerSize.width / 2, y: box.maxY - headerSize.height - 1.3),
                withAttributes: headerAttrs
            )
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 7.8, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]
            let size = dayString.size(withAttributes: attrs)
            dayString.draw(
                at: NSPoint(x: box.midX - size.width / 2, y: box.minY + 1.6),
                withAttributes: attrs
            )
        } else {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: dayNumber >= 10 ? 10.5 : 11.5, weight: .medium),
                .foregroundColor: NSColor.labelColor,
            ]
            let size = dayString.size(withAttributes: attrs)
            dayString.draw(
                at: NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2 + 0.2),
                withAttributes: attrs
            )
        }
    }

    private static func drawGridIcon(in rect: NSRect) {
        let box = NSRect(x: 2, y: 2, width: rect.width - 4, height: rect.height - 4)
        let outline = NSBezierPath(roundedRect: box, xRadius: 3.6, yRadius: 3.6)
        outline.lineWidth = 1.35
        NSColor.labelColor.setStroke()
        outline.stroke()

        let topBar = NSBezierPath()
        topBar.move(to: NSPoint(x: box.minX, y: box.maxY - 5.4))
        topBar.line(to: NSPoint(x: box.maxX, y: box.maxY - 5.4))
        topBar.lineWidth = 1.15
        topBar.stroke()

        NSColor.labelColor.setFill()
        let columns = 4
        let rows = 2
        let cellW: CGFloat = 3.0
        let cellH: CGFloat = 3.0
        let gapX = (box.width - 3.0 - CGFloat(columns) * cellW) / CGFloat(columns - 1)
        let gapY = (box.height - 7.2 - CGFloat(rows) * cellH) / CGFloat(rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let x = box.minX + 1.5 + CGFloat(column) * (cellW + gapX)
                let y = box.minY + 1.6 + CGFloat(row) * (cellH + gapY)
                NSBezierPath(
                    roundedRect: NSRect(x: x, y: y, width: cellW, height: cellH),
                    xRadius: 0.8,
                    yRadius: 0.8
                ).fill()
            }
        }
    }

    private static func drawMinimalIcon(in rect: NSRect) {
        let box = NSRect(x: 2, y: 2, width: rect.width - 4, height: rect.height - 4)
        let outline = NSBezierPath(roundedRect: box, xRadius: 5.2, yRadius: 5.2)
        outline.lineWidth = 1.35
        NSColor.labelColor.setStroke()
        outline.stroke()

        NSColor.labelColor.setFill()
        let leftEye = NSBezierPath(ovalIn: NSRect(x: box.minX + 4.0, y: box.midY + 1.1, width: 2.4, height: 2.4))
        let rightEye = NSBezierPath(ovalIn: NSRect(x: box.maxX - 6.4, y: box.midY + 1.1, width: 2.4, height: 2.4))
        leftEye.fill()
        rightEye.fill()

        let smile = NSBezierPath()
        smile.move(to: NSPoint(x: box.minX + 4.8, y: box.midY - 0.5))
        smile.curve(
            to: NSPoint(x: box.maxX - 4.8, y: box.midY - 0.5),
            controlPoint1: NSPoint(x: box.minX + 6.8, y: box.midY - 4.4),
            controlPoint2: NSPoint(x: box.maxX - 6.8, y: box.midY - 4.4)
        )
        smile.lineWidth = 1.25
        smile.lineCapStyle = .round
        smile.stroke()
    }

    private static func iconHeaderText(
        month: Int,
        weekday: CalendarWeekday,
        config: CalendarConfig
    ) -> NSString? {
        if config.showMonthInIcon && config.showWeekdayInIcon {
            return "\(month)\(weekday.shortName)" as NSString
        }
        if config.showMonthInIcon {
            return "\(month)月" as NSString
        }
        if config.showWeekdayInIcon {
            return weekday.shortName as NSString
        }
        return nil
    }
}
