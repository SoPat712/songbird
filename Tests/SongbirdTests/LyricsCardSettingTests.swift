import Foundation
import Testing

struct LyricsCardSettingTests {
    @Test func theCardShowsWhereItWasAskedFor() {
        #expect(LyricsCardSetting.allCases.map { $0.shows(isInCar: false) } == [false, false, true])
        #expect(LyricsCardSetting.allCases.map { $0.shows(isInCar: true) } == [false, true, true])
    }

    @Test func aSwitchFromBeforeTheChoiceKeepsItsMeaning() throws {
        let name = "LyricsCardSettingTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(LyricsCardSetting.saved(in: defaults) == .off)
        defaults.set(true, forKey: LyricsCardSetting.isOnKey)
        #expect(LyricsCardSetting.saved(in: defaults) == .always)
        for setting in LyricsCardSetting.allCases {
            defaults.set(setting.isOn, forKey: LyricsCardSetting.isOnKey)
            defaults.set(setting.onlyInCar, forKey: LyricsCardSetting.onlyInCarKey)
            #expect(LyricsCardSetting.saved(in: defaults) == setting)
        }
    }
}
