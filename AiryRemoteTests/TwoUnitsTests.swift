import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Foundation
import Testing
@testable import AiryRemote

/// 快適エアリーが2台ある家: 探して見つけた2台を覚えて、表示する1台を切り替える。
/// 相手は 192.0.2.0/24 に偽のエアリーを2台置いた `FakeAiryTransport`。実機では確かめていない
/// （2台がネットワーク上でどう見えるかも分かっていない。同じ IP に2台いる見え方は、偽物が作れないので、一覧の型のテストだけ）
@MainActor
struct TwoUnitsTests {
    static func host(_ last: UInt32) -> IPv4Host { DiscoveryTests.host(last) }

    /// .23 と .57 にエアリーがいて、.57 のほうは暖房にしてある（どちらを読んだかを見分けるため）
    static func twoAiries() async throws -> FakeAiryTransport {
        let transport = FakeAiryTransport(devices: [
            host(23): try FakeAiry.numbered(1), host(57): try FakeAiry.numbered(2), host(41): try DiscoveryTests.otherMaker(),
        ])
        await transport.change(0xB0, to: [0x43], at: host(57))
        return transport
    }

    /// 探して2台見つけ、.23 を選んだモデル
    static func usingTheFirst(in bench: Bench, transport: FakeAiryTransport) async throws -> AppModel {
        bench.transport = transport
        let model = bench.model()
        await model.startScan().value
        #expect(model.scanOutcome == .found(2))
        let first = try #require(model.found.first { $0.host == host(23) })
        await model.use(first)
        return model
    }

    @Test func choosingOneOfTwoRemembersBothAndShowsTheChosenOne() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = try await Self.usingTheFirst(in: bench, transport: try await Self.twoAiries())

        #expect(model.identity?.host == Self.host(23))
        #expect(model.unit?.mode == .cooling)
        #expect(model.canSwitchUnit)
        #expect(Set(model.units.map(\.host)) == [Self.host(23), Self.host(57)])
        // 名前を付けていなければ、番号で呼び分ける
        #expect(Set(model.units.map { model.unitName(of: $0) }) == ["快適エアリー 1", "快適エアリー 2"])
        #expect(model.unitName == model.unitName(of: try #require(model.identity)))
    }

    @Test func switchingReadsTheOtherUnitAndKeepsEachOnesNames() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = try await Self.twoAiries()
        let model = try await Self.usingTheFirst(in: bench, transport: transport)
        let first = try #require(model.identity)
        let second = try #require(model.units.first { $0.host == Self.host(57) })
        model.setUnitName("ゾーンその1")
        model.setChannelName("ひとつめ", for: 0)

        await model.selectUnit(second)
        #expect(model.identity == second)
        #expect(model.unit?.identity == second)
        #expect(model.unit?.mode == .heating)
        #expect(model.readProblem == nil)
        #expect(model.address == "192.0.2.57")
        // 名前は1台ごと
        #expect(model.unitName == "快適エアリー 2")
        #expect(model.channelName(0) == nil)
        #expect(model.unitName(of: first) == "ゾーンその1")
        model.setUnitName("ゾーンその2")

        await model.selectUnit(first)
        #expect(model.unit?.mode == .cooling)
        #expect(model.unitName == "ゾーンその1")
        #expect(model.channelName(0) == "ひとつめ")
        #expect(model.unitName(of: second) == "ゾーンその2")
        // 切り替えで送るのは Get だけ
        #expect(await transport.sent.allSatisfy { $0.frame.esv == .get })
    }

    @Test func aCommandGoesOnlyToTheUnitOnScreen() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = try await Self.twoAiries()
        let model = try await Self.usingTheFirst(in: bench, transport: transport)
        let second = try #require(model.units.first { $0.host == Self.host(57) })
        await model.selectUnit(second)

        await model.setAway(true).value
        let writes = await transport.sent.filter { $0.frame.esv == .setC }
        #expect(!writes.isEmpty)
        #expect(writes.allSatisfy { $0.destination.host == Self.host(57) })
        #expect(model.unit?.away == .on)
    }

    @Test func theListAndTheSelectionSurviveARelaunch() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = try await Self.usingTheFirst(in: bench, transport: try await Self.twoAiries())
        let second = try #require(model.units.first { $0.host == Self.host(57) })
        await model.selectUnit(second)

        let next = bench.model()
        #expect(next.identity == second)
        #expect(next.units == model.units)
        #expect(next.canSwitchUnit)
    }

    @Test func whatAnOlderVersionSavedIsOneUnitWithNothingToSwitchTo() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        // 一覧を持たない版は、選んだ1台だけを `identity` に保存していた
        let old = AiryIdentity(host: Self.host(23), eoj: .homeAirConditioner(), settingsKey: "s0123456789abcdef")
        bench.defaults.set(try JSONEncoder().encode(old), forKey: DefaultsKey.identity)

        let model = bench.model()
        #expect(model.identity == old)
        #expect(model.units == [old])
        #expect(!model.canSwitchUnit)
        #expect(model.unitName == "快適エアリー")
    }

    @Test func oneUnitFoundLeavesNothingToSwitchTo() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.transport = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        let model = bench.model()
        await model.startScan().value
        await model.use(try #require(model.found.first))
        #expect(model.units.count == 1)
        #expect(!model.canSwitchUnit)
        #expect(model.unitName == "快適エアリー")
    }

    @Test func changingTheDestinationForgetsEveryUnit() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = try await Self.usingTheFirst(in: bench, transport: try await Self.twoAiries())
        model.changeUnit()
        #expect(model.identity == nil)
        #expect(model.units.isEmpty)
        #expect(!model.showingUnit)
        let next = bench.model()
        #expect(next.identity == nil)
        #expect(next.units.isEmpty)
    }

    @Test func theDemoHidesTheListAndLeavingItBringsTheSelectionBack() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = try await Self.usingTheFirst(in: bench, transport: try await Self.twoAiries())
        let second = try #require(model.units.first { $0.host == Self.host(57) })
        await model.selectUnit(second)

        await model.enterDemo()
        #expect(model.units.isEmpty)
        #expect(!model.canSwitchUnit)
        await model.selectUnit(second)  // デモの間は切り替えない
        #expect(model.identity?.host == FakeAiryTransport.defaultDeviceHost)

        await model.leaveDemo()
        #expect(model.identity == second)
        #expect(model.units.count == 2)
    }

    /// 選んでいる1台のアドレスが変わって探し直すとき、通りがかりに見えたもう1台のアドレスも直す
    @Test func lookingForAMovedUnitAlsoCorrectsTheOtherOnesAddress() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = try await Self.twoAiries()
        let model = try await Self.usingTheFirst(in: bench, transport: transport)
        let second = try #require(model.units.first { $0.host == Self.host(57) })
        await model.selectUnit(second)

        // 2台とも動いた。選んでいる .57 は .200 に、もう1台の .23 は .30 に（.30 は .200 より先に聞かれる）
        await transport.move(from: Self.host(57), to: Self.host(200))
        await transport.move(from: Self.host(23), to: Self.host(30))
        await model.refresh()
        #expect(model.identity?.host == Self.host(200))
        #expect(model.readProblem == nil)
        #expect(Set(model.units.map(\.host)) == [Self.host(30), Self.host(200)])

        let next = bench.model()
        #expect(Set(next.units.map(\.host)) == [Self.host(30), Self.host(200)])
        #expect(next.identity?.host == Self.host(200))
    }
}
