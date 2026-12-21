import AiryKit
import EchonetLiteKit
import Foundation
import Testing

/// 覚えている快適エアリーの一覧（2台ある家）
struct AiryRosterTests {
    static func unit(_ last: UInt32, instance: UInt8 = 0x01, key: String) -> AiryIdentity {
        AiryIdentity(host: IPv4Host(numericValue: 0xC000_0200 | last), eoj: .homeAirConditioner(instance: instance), settingsKey: key)
    }

    static let first = unit(21, key: "first")
    static let second = unit(22, key: "second")

    @Test func nothingIsRememberedAtFirst() {
        let roster = AiryRoster()
        #expect(roster.units.isEmpty)
        #expect(roster.selected == nil)
        #expect(!roster.hasChoice)
    }

    @Test func choosingOneOfTwoFoundRemembersBoth() {
        var roster = AiryRoster()
        roster.choose(Self.second, among: [Self.first, Self.second])
        #expect(roster.units == [Self.first, Self.second])
        #expect(roster.selected == Self.second)
        #expect(roster.hasChoice)
        #expect(roster.number(of: "first") == 1)
        #expect(roster.number(of: "second") == 2)
    }

    /// 見つかった順（応答が届いた順）によらず、アドレスとインスタンス番号の順に並べる。番号が、探すたびに変わらないように
    @Test func theListIsOrderedByAddressHoweverTheUnitsWereFound() {
        let upper = Self.unit(21, instance: 0x02, key: "upper")
        var roster = AiryRoster()
        roster.choose(Self.second, among: [Self.second, upper, Self.first])
        #expect(roster.units == [Self.first, upper, Self.second])
        #expect(roster.number(of: "first") == 1)
        #expect(roster.number(of: "upper") == 2)
        #expect(roster.number(of: "second") == 3)
        #expect(roster.selected == Self.second)

        // 後からアドレスが変わっても、順は変えない
        let moved = Self.unit(99, key: "first")
        let changed = roster.relocate([moved])
        #expect(changed)
        #expect(roster.units.map(\.settingsKey) == ["first", "upper", "second"])
    }

    @Test func anAddressTypedByHandRemembersOnlyThatOne() {
        var roster = AiryRoster()
        roster.choose(Self.first, among: [Self.first, Self.second])
        // IP を手で入れて確かめたもの（探した結果の中には無い）
        let typed = Self.unit(40, key: "typed")
        roster.choose(typed, among: [])
        #expect(roster.units == [typed])
        #expect(roster.selected == typed)
        #expect(!roster.hasChoice)
    }

    @Test func switchingKeepsTheListAndRefusesStrangers() {
        var roster = AiryRoster()
        roster.choose(Self.first, among: [Self.first, Self.second])
        let switched = roster.select(key: "second")
        #expect(switched == Self.second)
        #expect(roster.selected == Self.second)
        #expect(roster.units == [Self.first, Self.second])
        let stranger = roster.select(key: "nobody")
        #expect(stranger == nil)
        #expect(roster.selected == Self.second)
    }

    @Test func twoInstancesAtOneAddressAreTwoUnits() {
        // 同じ IP に 0x013001 と 0x013002 がいる見え方。キーには EOJ が入るので、別々に覚える
        let one = Self.unit(21, instance: 0x01, key: "one")
        let two = Self.unit(21, instance: 0x02, key: "two")
        var roster = AiryRoster()
        roster.choose(one, among: [one, two])
        #expect(roster.units == [one, two])
        let switched = roster.select(key: "two")
        #expect(switched?.eoj == .homeAirConditioner(instance: 0x02))
    }

    @Test func aUnitSeenAtANewAddressIsMovedAndStrangersAreNotAdded() {
        var roster = AiryRoster()
        roster.choose(Self.first, among: [Self.first, Self.second])
        let moved = Self.unit(77, key: "second")
        let stranger = Self.unit(90, key: "stranger")
        let changed = roster.relocate([moved, stranger])
        #expect(changed)
        #expect(roster.units == [Self.first, moved])
        #expect(roster.selected == Self.first)
        // 同じものをもう一度見ても、変わらない
        let again = roster.relocate([moved, Self.first])
        #expect(!again)
    }

    @Test func aSavedListIsRestoredWithItsSelection() {
        let roster = AiryRoster(units: [Self.first, Self.second], selected: Self.second)
        #expect(roster.units == [Self.first, Self.second])
        #expect(roster.selected == Self.second)
    }

    @Test func whatAnOlderVersionSavedBecomesAListOfOne() {
        // 一覧を持たない版が保存したのは、選んでいる1台だけ
        let roster = AiryRoster(units: [], selected: Self.first)
        #expect(roster.units == [Self.first])
        #expect(roster.selected == Self.first)
        #expect(!roster.hasChoice)
    }

    @Test func theSelectedOnesAddressWinsOverTheLists() {
        // 選んでいる1台は、アドレスが変わるたびに保存し直している。一覧のほうが古ければ、選んでいるほうに合わせる
        let moved = Self.unit(77, key: "second")
        let roster = AiryRoster(units: [Self.first, Self.second], selected: moved)
        #expect(roster.units == [Self.first, moved])
        #expect(roster.selected == moved)
    }

    @Test func aListWithoutASelectionFallsBackToItsFirst() {
        let roster = AiryRoster(units: [Self.first, Self.second], selected: nil)
        #expect(roster.selected == Self.first)
    }

    @Test func duplicatesInASavedListAreFolded() {
        let roster = AiryRoster(units: [Self.first, Self.first, Self.second], selected: Self.first)
        #expect(roster.units == [Self.first, Self.second])
    }

    @Test func forgettingEmptiesEverything() {
        var roster = AiryRoster(units: [Self.first, Self.second], selected: Self.second)
        roster.forgetAll()
        #expect(roster == AiryRoster())
    }
}
