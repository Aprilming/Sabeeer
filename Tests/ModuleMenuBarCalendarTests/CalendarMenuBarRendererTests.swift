import AppKit
import Testing
import MacSaberShared
import Foundation
@testable import ModuleMenuBarCalendar

struct CalendarMenuBarRendererTests {
    private let calendar = CalendarTestSupport.calendar()
    private let locale = Locale(identifier: "zh_CN")
    private let date = CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 0)

    @Test func testDisplayTextUsesConfiguredFormat() {
        var config = CalendarConfig()
        #expect(CalendarMenuBarRenderer.displayText(
                for: date,
                config: config,
                locale: locale,
                timeZone: CalendarTestSupport.timeZone
            ) == "12/23 周三")
        config.menuBarDateFormat = "yyyy-MM-dd"
        #expect(CalendarMenuBarRenderer.displayText(
                for: date,
                config: config,
                locale: locale,
                timeZone: CalendarTestSupport.timeZone
            ) == "2026-12-23")
    }

    @Test func testAppearanceShowsIconAndText() {
        let config = CalendarConfig()
        let appearance = CalendarMenuBarRenderer.appearance(
            for: date,
            config: config,
            locale: locale,
            timeZone: CalendarTestSupport.timeZone,
            calendar: calendar
        )
        #expect((appearance.image) != nil)
        #expect(appearance.title.string == "12/23 周三")
        #expect(appearance.accessibilityLabel.contains("12月23日 周三"))
        #expect(appearance.tooltip.contains("点击打开日历弹窗"))
    }

    @Test func testHideIconShowsTextOnly() {
        var config = CalendarConfig()
        config.hideMenuBarIcon = true
        let appearance = CalendarMenuBarRenderer.appearance(
            for: date,
            config: config,
            locale: locale,
            timeZone: CalendarTestSupport.timeZone,
            calendar: calendar
        )
        #expect(appearance.image == nil)
        #expect(appearance.title.string == "12/23 周三")
    }

    @Test func testEmptyFormatFallsBackToDefaultTextWhenIconHidden() {
        var config = CalendarConfig()
        config.hideMenuBarIcon = true
        config.menuBarDateFormat = ""
        let appearance = CalendarMenuBarRenderer.appearance(
            for: date,
            config: config,
            locale: locale,
            timeZone: CalendarTestSupport.timeZone,
            calendar: calendar
        )
        #expect(appearance.title.string == "12/23 周三")
        #expect(appearance.image == nil)
    }

    @Test func testAllIconStylesRenderTemplateImagesAtCanvasSize() {
        for style in CalendarMenuBarIconStyle.allCases {
            var config = CalendarConfig()
            config.menuBarIconStyle = style
            let image = CalendarMenuBarRenderer.renderIcon(date: date, config: config, calendar: calendar)
            #expect(image.size == CalendarMenuBarRenderer.iconCanvasSize, "style \(style)")
            #expect(image.isTemplate, "style \(style)")
            #expect((image.tiffRepresentation) != nil, "style \(style)")
        }
    }

    @Test func testIconTextOptionsRenderForDateStyles() {
        for showMonth in [false, true] {
            for showWeekday in [false, true] {
                for style in [CalendarMenuBarIconStyle.filledDate, .outlinedDate] {
                    var config = CalendarConfig()
                    config.menuBarIconStyle = style
                    config.showMonthInIcon = showMonth
                    config.showWeekdayInIcon = showWeekday
                    let image = CalendarMenuBarRenderer.renderIcon(date: date, config: config, calendar: calendar)
                    #expect(image.size == CalendarMenuBarRenderer.iconCanvasSize)
                }
            }
        }
    }
}
