import AiryKit
import EchonetLiteKit
import Foundation
import Testing
@testable import AiryRemote

/// 端末に保存するものの読み書き（`SavedSettings`）。捨ててよい UserDefaults を相手にする
struct SavedSettingsTests {
    let suite = "SavedSettingsTests-\(UUID().uuidString)"

    func settings() -> SavedSettings { SavedSettings(defaults: UserDefaults(suiteName: suite)!) }
    func throwAway() { UserDefaults(suiteName: suite)!.removePersistentDomain(forName: suite) }

    static func unit(_ last: UInt32, key: String) -> AiryIdentity {
        AiryIdentity(host: IPv4Host(numericValue: 0xC000_0200 | last), eoj: .homeAirConditioner(), settingsKey: key)
    }

    @Test func nothingSavedReadsAsTheDefaults() {
        let settings = settings()
        defer { throwAway() }
        #expect(settings.address == "")
        #expect(!settings.demo)
        #expect(settings.setpointBounds == nil)
        #expect(settings.restoresChannelsAfterPowerOn)  // 何も保存していなければ戻す
        #expect(settings.restoreDelaySeconds == nil)
        #expect(settings.roster == AiryRoster())
        #expect(settings.names(for: Self.unit(23, key: "a")) == UnitNames())
    }

    @Test func whatIsWrittenIsReadBack() {
        let settings = settings()
        defer { throwAway() }
        settings.address = "192.0.2.23"
        settings.demo = true
        settings.setpointBounds = (18, 28)
        settings.restoresChannelsAfterPowerOn = false  // 既定（戻す）と違う値を保存する
        settings.restoreDelaySeconds = 5

        let again = self.settings()
        #expect(again.address == "192.0.2.23")
        #expect(again.demo)
        #expect(again.setpointBounds?.lower == 18 && again.setpointBounds?.upper == 28)
        #expect(!again.restoresChannelsAfterPowerOn)
        #expect(again.restoreDelaySeconds == 5)
    }

    @Test func theListAndTheSelectionAreReadBack() {
        let settings = settings()
        defer { throwAway() }
        let first = Self.unit(23, key: "a"), second = Self.unit(57, key: "b")
        var roster = AiryRoster()
        roster.choose(second, among: [first, second])
        settings.roster = roster

        #expect(self.settings().roster == roster)
        #expect(self.settings().roster.selected == second)
    }

    /// 一覧を持たない版は、選んだ1台だけを `identity` に保存していた。選んでいる1台は、いまも同じキーに同じ形で置く
    @Test func theSelectionKeepsTheKeyAndTheShapeOfTheOlderVersion() throws {
        let settings = settings()
        defer { throwAway() }
        let old = Self.unit(23, key: "a")
        settings.defaults.set(try JSONEncoder().encode(old), forKey: DefaultsKey.identity)
        #expect(settings.roster.units == [old])
        #expect(settings.roster.selected == old)

        let first = Self.unit(23, key: "a"), second = Self.unit(57, key: "b")
        var roster = AiryRoster()
        roster.choose(second, among: [first, second])
        settings.roster = roster
        let data = try #require(settings.defaults.data(forKey: DefaultsKey.identity))
        #expect(try JSONDecoder().decode(AiryIdentity.self, from: data) == second)
    }

    @Test func forgettingEveryUnitRemovesBothKeys() {
        let settings = settings()
        defer { throwAway() }
        var roster = AiryRoster()
        roster.choose(Self.unit(23, key: "a"), among: [])
        settings.roster = roster
        roster.forgetAll()
        settings.roster = roster

        #expect(settings.defaults.object(forKey: DefaultsKey.identity) == nil)
        #expect(settings.defaults.object(forKey: DefaultsKey.units) == nil)
        #expect(settings.roster == AiryRoster())
    }

    /// 一覧だけが残っていても（選んでいる1台が無ければ）、使わない
    @Test func aListWithoutASelectionIsNotUsed() throws {
        let settings = settings()
        defer { throwAway() }
        settings.defaults.set(try JSONEncoder().encode([Self.unit(23, key: "a")]), forKey: DefaultsKey.units)
        #expect(settings.roster == AiryRoster())
    }

    @Test func namesAreKeptPerUnit() {
        let settings = settings()
        defer { throwAway() }
        let first = Self.unit(23, key: "a"), second = Self.unit(57, key: "b")
        var names = UnitNames()
        names.unit = "ゾーンその1"
        settings.setNames(names, for: first)
        #expect(settings.names(for: first).unit == "ゾーンその1")
        #expect(settings.names(for: second) == UnitNames())
        // 名前は設定のキーで引く。アドレスが変わっても同じ
        #expect(settings.names(for: Self.unit(99, key: "a")).unit == "ゾーンその1")
    }
}
