import Testing
import MacSaberShared
import Foundation
@testable import ModuleMenuBarCalendar

struct CalendarConfigPersistenceTests {
    @Test func testDefaultConfigValues() {
        let config = CalendarConfig()
        #expect(config.enabled)
        #expect(config.hotkey == .defaultMenuBarCalendar)
        #expect(config.hotkey?.displayString == "⌥⌘C")
        #expect(!config.hourlyChimeEnabled)
        #expect(config.showEventList)
        #expect(config.eventListDays == 1)
        #expect(config.showEventLocation)
        #expect(!config.showDaysWithoutEvents)
        #expect(!config.showCompletedReminders)
        #expect(config.showOverdueRemindersAtTop)
        #expect(config.disabledCalendarIDs.isEmpty)
        #expect(config.theme == .system)
        #expect(config.fontSize == .medium)
        #expect(config.menuBarIconStyle == .filledDate)
        #expect(config.menuBarDateFormat == "M/d E")
        #expect(config.effectiveDateFormat == "M/d E")
        #expect(!config.hideMenuBarIcon)
        #expect(!config.showMonthInIcon)
        #expect(!config.showWeekdayInIcon)
        #expect(config.weekStart == .sunday)
        #expect(config.highlightedWeekdays == [.sunday])
        #expect(config.showMonthOutline)
        #expect(config.showEventDots)
        #expect(config.coloredEventDots)
        #expect(!config.showWeekNumbers)
    }

    @Test func testRoundTripKeepsAllCustomValues() throws {
        var config = CalendarConfig()
        config.enabled = false
        config.hotkey = HotkeyConfig(keyCode: 12, modifiers: 4096 | 256)
        config.hourlyChimeEnabled = true
        config.showEventList = false
        config.eventListDays = 14
        config.showEventLocation = false
        config.showDaysWithoutEvents = true
        config.showCompletedReminders = true
        config.showOverdueRemindersAtTop = false
        config.disabledCalendarIDs = ["event:work", "reminder:list"]
        config.theme = .dark
        config.fontSize = .large
        config.menuBarIconStyle = .grid
        config.menuBarDateFormat = "M月d日 EEEE"
        config.hideMenuBarIcon = true
        config.showMonthInIcon = true
        config.showWeekdayInIcon = true
        config.weekStart = .monday
        config.highlightedWeekdays = [.sunday, .saturday]
        config.showMonthOutline = false
        config.showEventDots = false
        config.coloredEventDots = false
        config.showWeekNumbers = true

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(CalendarConfig.self, from: data)
        #expect(decoded == config)
        #expect(decoded.highlightedWeekdays == CalendarConfig.normalizedHighlightedWeekdays([.sunday, .saturday]))
    }

    @Test func testClearedHotkeyPersistsAsNil() throws {
        var config = CalendarConfig()
        config.hotkey = nil
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(CalendarConfig.self, from: data)
        #expect(decoded.hotkey == nil)
    }

    @Test func testDecodingEmptyJSONUsesDefaults() throws {
        let decoded = try JSONDecoder().decode(CalendarConfig.self, from: Data("{}".utf8))
        #expect(decoded == CalendarConfig())
    }

    @Test func testDecodingClampsAndNormalizesInvalidValues() throws {
        let json = """
        {
          "eventListDays": 9,
          "weekStart": 4,
          "highlightedWeekdays": [6, 0, 0, 3],
          "disabledCalendarIDs": ["event:b", "event:a", "event:b", ""],
          "menuBarDateFormat": "   ",
          "theme": "unknown-theme",
          "fontSize": "huge"
        }
        """
        let decoded = try JSONDecoder().decode(CalendarConfig.self, from: Data(json.utf8))
        #expect(decoded.eventListDays == 7)
        #expect(decoded.weekStart == .sunday)
        #expect(decoded.highlightedWeekdays == [.sunday, .wednesday, .saturday])
        #expect(decoded.disabledCalendarIDs == ["event:a", "event:b"])
        #expect(decoded.effectiveDateFormat == CalendarConfig.defaultDateFormat)
        #expect(decoded.theme == .system)
        #expect(decoded.fontSize == .medium)
    }

    @Test func testEventListDaysNormalization() {
        #expect(CalendarConfig.normalizedEventListDays(-5) == 0)
        #expect(CalendarConfig.normalizedEventListDays(0) == 0)
        #expect(CalendarConfig.normalizedEventListDays(1) == 1)
        #expect(CalendarConfig.normalizedEventListDays(2) == 2)
        #expect(CalendarConfig.normalizedEventListDays(3) == 3)
        #expect(CalendarConfig.normalizedEventListDays(4) == 3)
        #expect(CalendarConfig.normalizedEventListDays(5) == 5)
        #expect(CalendarConfig.normalizedEventListDays(6) == 5)
        #expect(CalendarConfig.normalizedEventListDays(7) == 7)
        #expect(CalendarConfig.normalizedEventListDays(10) == 7)
        #expect(CalendarConfig.normalizedEventListDays(14) == 14)
        #expect(CalendarConfig.normalizedEventListDays(30) == 14)
        #expect(CalendarConfig.normalizedEventListDays(31) == 31)
        #expect(CalendarConfig.normalizedEventListDays(100) == 31)
    }

    @Test func testCalendarVisibilityAndWeekdayHighlightMutation() {
        var config = CalendarConfig()
        #expect(config.isCalendarVisible(entryID: "event:work"))

        config.setCalendarVisible(false, entryID: "event:work")
        #expect(!config.isCalendarVisible(entryID: "event:work"))
        #expect(config.disabledCalendarIDs == ["event:work"])

        config.setCalendarVisible(false, entryID: "event:work")
        #expect(config.disabledCalendarIDs == ["event:work"])

        config.setCalendarVisible(true, entryID: "event:work")
        #expect(config.isCalendarVisible(entryID: "event:work"))

        config.highlightedWeekdays = [.sunday]
        config.toggleWeekdayHighlight(.sunday)
        #expect(config.highlightedWeekdays == [])
        config.toggleWeekdayHighlight(.friday)
        config.toggleWeekdayHighlight(.monday)
        #expect(config.highlightedWeekdays == [.monday, .friday])
        config.toggleWeekdayHighlight(.monday)
        #expect(config.highlightedWeekdays == [.friday])
    }

    @Test func testAppConfigRoundTripAndLegacyDecoding() throws {
        var appConfig = AppConfig()
        appConfig.menuBarCalendar.eventListDays = 7
        appConfig.menuBarCalendar.weekStart = .monday
        appConfig.menuBarCalendar.hideMenuBarIcon = true

        let data = try JSONEncoder().encode(appConfig)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: data)
        #expect(decoded.menuBarCalendar == appConfig.menuBarCalendar)

        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "menuBarCalendar")
        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let legacy = try JSONDecoder().decode(AppConfig.self, from: legacyData)
        #expect(legacy.menuBarCalendar == CalendarConfig())
    }
}
