import EchonetLiteKit
import FakeAiryCore
import Testing

struct FakeAiryTests {
    static let phone = IPv4Endpoint(host: IPv4Host("192.0.2.10")!, port: 3610)
    static let airy = EOJ.homeAirConditioner()

    static func request(_ esv: ESV, to deoj: EOJ = airy, _ properties: [Property], tid: UInt16 = 0x0100) -> Frame {
        Frame(tid: tid, seoj: .controller, deoj: deoj, esv: esv, properties: properties)
    }

    /// 公式アプリが 2023 年に送った「系統 B を ON」の EDT（docs/airy-protocol.md §3）
    static let officialOnEDT = Hex.bytes(
        "301C4130000030 311C4130000030 301B4130000030 00000000000000"
    )!

    @Test func answersAGetFromTheSameTIDToPort3610() throws {
        var fake = try FakeAiry()
        let out = fake.handle(Self.request(.get, [Property(epc: 0x8A)], tid: 0xBEEF), from: Self.phone, arrival: .unicast)
        #expect(out == [Outgoing(
            frame: Frame(tid: 0xBEEF, seoj: Self.airy, deoj: .controller, esv: .getRes,
                         properties: [Property(epc: 0x8A, edt: [0x00, 0x00, 0x88])]),
            destination: .unicast(Self.phone)
        )])
    }

    @Test func servesTheSetMapAsABitmap() throws {
        var fake = try FakeAiry()
        let out = fake.handle(Self.request(.get, [Property(epc: 0x9E)]), from: Self.phone, arrival: .unicast)
        #expect(out.first?.frame.properties.first?.edt == Hex.bytes("118D818088888000030082000000000001"))
    }

    @Test func nodeProfileListsTheAirConditioner() throws {
        var fake = try FakeAiry()
        let out = fake.handle(Self.request(.get, to: .nodeProfile, [Property(epc: 0xD6)]), from: Self.phone, arrival: .multicast)
        #expect(out.first?.frame.seoj == .nodeProfile)
        #expect(out.first?.frame.properties == [Property(epc: 0xD6, edt: [0x01, 0x01, 0x30, 0x01])])
        #expect(out.first?.destination == .unicast(Self.phone))
    }

    @Test func instanceZeroIsAnsweredAsInstanceOne() throws {
        var fake = try FakeAiry()
        let out = fake.handle(Self.request(.get, to: EOJ(0x01, 0x30, 0x00), [Property(epc: 0x80)]), from: Self.phone, arrival: .multicast)
        #expect(out.first?.frame.seoj == Self.airy)
        #expect(out.first?.frame.esv == .getRes)
    }

    @Test func staysSilentForAnObjectItDoesNotHave() throws {
        var fake = try FakeAiry()
        #expect(fake.handle(Self.request(.get, to: EOJ(0x02, 0x7B, 0x01), [Property(epc: 0x80)]), from: Self.phone, arrival: .unicast).isEmpty)
    }

    @Test func returnsGetSNAForPropertiesItCannotRead() throws {
        var fake = try FakeAiry()
        // 0xFD は Get マップにあるが、実機から値が返ってきたことが無い。0x83 は Get マップに無い
        let out = fake.handle(Self.request(.get, [Property(epc: 0x80), Property(epc: 0xFD), Property(epc: 0x83)]), from: Self.phone, arrival: .unicast)
        #expect(out.first?.frame.esv == .getSNA)
        #expect(out.first?.frame.properties == [Property(epc: 0x80, edt: [0x30]), Property(epc: 0xFD), Property(epc: 0x83)])
    }

    @Test func acceptsTheOfficialSetCWithoutAnnouncingIt() throws {
        // 実機は、ネットワークから書かれた EPC を INF で知らせない（docs/airy-protocol.md §7）
        var fake = try FakeAiry()
        let out = fake.handle(Self.request(.setC, [Property(epc: 0xF1, edt: Self.officialOnEDT)]), from: Self.phone, arrival: .unicast)
        #expect(out.map(\.frame.esv) == [.setRes])
        #expect(out[0].frame.properties == [Property(epc: 0xF1)])
        #expect(fake.objects[Self.airy]?.values[0xF1] == Self.officialOnEDT)
    }

    @Test func canAnnounceWhatWasWritten() throws {
        var fake = try FakeAiry(options: FakeAiryOptions(announcesWrites: true))
        let out = fake.handle(Self.request(.setC, [Property(epc: 0xF1, edt: Self.officialOnEDT)]), from: Self.phone, arrival: .unicast)
        #expect(out.map(\.frame.esv) == [.setRes, .inf])
        #expect(out.last?.destination == .multicast)
        #expect(out.last?.frame.deoj == .nodeProfile)
        #expect(out.last?.frame.properties == [Property(epc: 0xF1, edt: Self.officialOnEDT)])
    }

    @Test func doesNotAnnounceAnUnchangedValue() throws {
        var fake = try FakeAiry()
        let current = try #require(fake.objects[Self.airy]?.values[0xF1])
        let out = fake.handle(Self.request(.setC, [Property(epc: 0xF1, edt: current)]), from: Self.phone, arrival: .unicast)
        #expect(out.map(\.frame.esv) == [.setRes])
    }

    @Test func rejectsAShortF1UnlessAllowed() throws {
        var strict = try FakeAiry()
        let current = try #require(strict.objects[Self.airy]?.values[0xF1])
        var shortened = Array(current.prefix(21))
        shortened[7] = 0x30
        let request = Self.request(.setC, [Property(epc: 0xF1, edt: shortened)])

        let rejected = strict.handle(request, from: Self.phone, arrival: .unicast)
        #expect(rejected.map(\.frame.esv) == [.setCSNA])
        #expect(rejected[0].frame.properties == [Property(epc: 0xF1, edt: shortened)])
        #expect(strict.objects[Self.airy]?.values[0xF1] == current)

        var lenient = try FakeAiry(options: FakeAiryOptions(acceptedF1Lengths: [21, 28]))
        let accepted = lenient.handle(request, from: Self.phone, arrival: .unicast)
        #expect(accepted.first?.frame.esv == .setRes)
        #expect(lenient.objects[Self.airy]?.values[0xF1] == shortened + current.suffix(7))
    }

    @Test func rejectsWritesToReadOnlyProperties() throws {
        var fake = try FakeAiry()
        let edt: [UInt8] = [0x00, 0x00, 0x00, 0xFF, 0x00, 0x00, 0x00]
        let out = fake.handle(Self.request(.setC, [Property(epc: 0xFA, edt: edt)]), from: Self.phone, arrival: .unicast)
        #expect(out.map(\.frame.esv) == [.setCSNA])
        #expect(out[0].frame.properties == [Property(epc: 0xFA, edt: edt)])
    }

    @Test func setIRepliesOnlyOnFailure() throws {
        var fake = try FakeAiry()
        let ok = fake.handle(Self.request(.setI, [Property(epc: 0xF1, edt: Self.officialOnEDT)]), from: Self.phone, arrival: .unicast)
        #expect(ok.isEmpty)
        let failed = fake.handle(Self.request(.setI, [Property(epc: 0xFA, edt: [0])]), from: Self.phone, arrival: .unicast)
        #expect(failed.map(\.frame.esv) == [.setISNA])
    }

    @Test func answersINFREQByMulticast() throws {
        var fake = try FakeAiry()
        let out = fake.handle(Self.request(.infReq, [Property(epc: 0x80)]), from: Self.phone, arrival: .unicast)
        #expect(out.first?.frame.esv == .inf)
        #expect(out.first?.destination == .multicast)
    }

    @Test func ignoresResponsesAndNotifications() throws {
        var fake = try FakeAiry()
        let notification = Frame(tid: 1, seoj: .homeAirConditioner(instance: 2), deoj: .nodeProfile, esv: .inf,
                                 properties: [Property(epc: 0x80, edt: [0x30])])
        #expect(fake.handle(notification, from: Self.phone, arrival: .multicast).isEmpty)
    }

    @Test func canIgnoreMulticastLikeTheHouseIn2025() throws {
        var fake = try FakeAiry(options: FakeAiryOptions(ignoreMulticastRequests: true))
        let search = Self.request(.get, to: .nodeProfile, [Property(epc: 0xD6)])
        #expect(fake.handle(search, from: Self.phone, arrival: .multicast).isEmpty)
        #expect(!fake.handle(search, from: Self.phone, arrival: .unicast).isEmpty)
    }

    @Test func canReplyToTheSourcePort() throws {
        var fake = try FakeAiry(options: FakeAiryOptions(replyToSourcePort: true))
        let source = IPv4Endpoint(host: Self.phone.host, port: 50000)
        let out = fake.handle(Self.request(.get, [Property(epc: 0x80)]), from: source, arrival: .unicast)
        #expect(out.first?.destination == .unicast(source))
    }

    @Test func announcesTheClockAndTheInstanceList() throws {
        var fake = try FakeAiry()
        let clock = fake.clockAnnouncement(hour: 10, minute: 5)
        #expect(clock.destination == .multicast)
        #expect(clock.frame.seoj == Self.airy)
        #expect(clock.frame.deoj == .nodeProfile)
        #expect(clock.frame.esv == .inf)
        #expect(clock.frame.properties == [Property(epc: 0x97, edt: [0x0A, 0x05])])
        #expect(fake.objects[Self.airy]?.values[0x97] == [0x0A, 0x05])

        let list = fake.instanceListAnnouncement()
        #expect(list.frame.seoj == .nodeProfile)
        #expect(list.frame.properties == [Property(epc: 0xD5, edt: [0x01, 0x01, 0x30, 0x01])])
        #expect(list.frame.tid != clock.frame.tid)
    }

    @Test func sanitizedSnapshotHidesIdentifyingValues() throws {
        let values = try Snapshot.sanitized.deviceProperties()
        #expect(values[0x8D] == Array("000000000000".utf8))
        #expect(values[0xF2]?.dropFirst(5).allSatisfy { $0 == 0 } == true)
        #expect(values[0xF2]?.count == 53)
        #expect(values[0x9A]?.allSatisfy { $0 == 0 } == true)
    }

    @Test func answersINFREQForTheInstanceListByMulticast() throws {
        // 古いコントローラは INF_REQ 0xD5 で機器を探す。0xD5 は Anno のみで Get はできない
        var fake = try FakeAiry()
        let search = Frame(tid: 0x0010, seoj: .nodeProfile, deoj: .nodeProfile, esv: .infReq, properties: [Property(epc: 0xD5)])
        let out = fake.handle(search, from: Self.phone, arrival: .multicast)
        #expect(out == [Outgoing(
            frame: Frame(tid: 0x0010, seoj: .nodeProfile, deoj: .nodeProfile, esv: .inf,
                         properties: [Property(epc: 0xD5, edt: [0x01, 0x01, 0x30, 0x01])]),
            destination: .multicast
        )])
        let get = fake.handle(Self.request(.get, to: .nodeProfile, [Property(epc: 0xD5)]), from: Self.phone, arrival: .unicast)
        #expect(get.first?.frame.esv == .getSNA)
    }

    @Test func canIgnoreBroadcastSeparately() throws {
        var fake = try FakeAiry(options: FakeAiryOptions(ignoreBroadcastRequests: true))
        let search = Self.request(.get, to: .nodeProfile, [Property(epc: 0xD6)])
        #expect(fake.handle(search, from: Self.phone, arrival: .broadcast).isEmpty)
        #expect(!fake.handle(search, from: Self.phone, arrival: .multicast).isEmpty)
    }

    @Test func returnsTheSetResponseBeforeItsAnnouncement() throws {
        // 主電源を入れると全系統が動き出し、その 0xF1 を知らせる
        var fake = try FakeAiry()
        _ = fake.handle(Self.request(.setC, [Property(epc: 0x80, edt: [0x31])]), from: Self.phone, arrival: .unicast)
        let out = fake.handle(Self.request(.setC, [Property(epc: 0x80, edt: [0x30])]), from: Self.phone, arrival: .multicast)
        #expect(out.map(\.frame.esv) == [.setRes, .inf])
        #expect(out.map(\.destination) == [.unicast(Self.phone), .multicast])
        #expect(out.last?.frame.properties.map(\.epc) == [0xF1])
    }

    @Test func readsASixteenEntryListAsAList() throws {
        // 16 件の列挙形式は 17 バイトで、ビットマップ形式と長さが同じになる
        let listed: [UInt8] = [0x80, 0x81, 0x82, 0x83, 0x88, 0x8A, 0x8C, 0x8D, 0x9D, 0x9E, 0x9F, 0xA0, 0xB0, 0xB3, 0xF0, 0xF1]
        var values = try Snapshot.sanitized.deviceProperties()
        values[0x9F] = [UInt8(listed.count)] + listed
        let state = try ObjectState(values: values)
        #expect(state.getMap == Set(listed))
        #expect(state.values[0x9F] == PropertyMap.encode(listed))
        // 本物の 16 件のビットマップは、そのままビットマップとして読む
        let bitmap = PropertyMap.encode(listed)
        values[0x9F] = bitmap
        #expect(try ObjectState(values: values).getMap == Set(listed))
    }

    @Test func theNodeProfileCarriesItsOwnIdentificationNumber() throws {
        let get83 = Self.request(.get, to: .nodeProfile, [Property(epc: 0x83)])
        var standard = try FakeAiry()
        #expect(standard.handle(get83, from: Self.phone, arrival: .unicast).first?.frame.properties
            == [Property(epc: 0x83, edt: [0xFE, 0x00, 0x00, 0x88] + [UInt8](repeating: 0, count: 12) + [0x01])])

        var second = try FakeAiry(identificationNumber: FakeAiry.identificationNumber(0x02))
        let reply = try #require(second.handle(get83, from: Self.phone, arrival: .unicast).first?.frame)
        #expect(reply.esv == .getRes)
        #expect(reply.properties.first?.edt.count == 17)
        #expect(reply.properties.first?.edt.last == 0x02)

        // 値を持たなければ Get_SNA（Get マップには残る）
        var without = try FakeAiry(identificationNumber: nil)
        let refused = try #require(without.handle(get83, from: Self.phone, arrival: .unicast).first?.frame)
        #expect(refused.esv == .getSNA)
        #expect(refused.properties == [Property(epc: 0x83)])
    }

    @Test func anotherMakersAirConditionerIsNotAnAiry() throws {
        var other = try FakeAiry(snapshot: .otherAirConditioner)
        let device = other.handle(Self.request(.get, [Property(epc: 0x8A)]), from: Self.phone, arrival: .unicast)
        #expect(device.first?.frame.properties == [Property(epc: 0x8A, edt: [0xFF, 0xFF, 0xFE])])
        // ノードプロファイルの 0x8A も、機器と同じメーカー
        let node = other.handle(Self.request(.get, to: .nodeProfile, [Property(epc: 0x8A)]), from: Self.phone, arrival: .unicast)
        #expect(node.first?.frame.properties == [Property(epc: 0x8A, edt: [0xFF, 0xFF, 0xFE])])
        let getMap = try #require(other.objects[Self.airy]?.getMap)
        #expect(!getMap.contains(0xF1) && !getMap.contains(0xFA))
    }

    @Test func numberedAiriesDifferInTheirSerialAndIdentificationNumbers() throws {
        let first = try FakeAiry.numbered(1)
        let twelfth = try FakeAiry.numbered(12)
        #expect(first.objects[Self.airy]?.values[0x8D] == Array("000000000001".utf8))
        #expect(twelfth.objects[Self.airy]?.values[0x8D] == Array("000000000012".utf8))
        #expect(first.objects[.nodeProfile]?.values[0x83] == FakeAiry.identificationNumber(1))
        #expect(twelfth.objects[.nodeProfile]?.values[0x83] == FakeAiry.identificationNumber(12))
        // ほかの値は既定のまま
        #expect(first.objects[Self.airy]?.values[0xF1] == twelfth.objects[Self.airy]?.values[0xF1])
    }

    @Test func aSnapshotValueCanBeReplacedOrRemoved() throws {
        let replaced = Snapshot.sanitized.replacing(0x8D, with: Array("ABCDEFGHIJKL".utf8))
        #expect(try replaced.deviceProperties()[0x8D] == Array("ABCDEFGHIJKL".utf8))
        let removed = Snapshot.sanitized.replacing(0x8D, with: nil)
        #expect(try removed.deviceProperties()[0x8D] == nil)
        var fake = try FakeAiry(snapshot: removed)
        #expect(fake.handle(Self.request(.get, [Property(epc: 0x8D)]), from: Self.phone, arrival: .unicast).first?.frame.esv == .getSNA)
    }

    @Test func rejectsASnapshotWithoutPropertyMaps() {
        #expect(throws: SnapshotError.missingPropertyMap(epc: 0x9D)) {
            try FakeAiry(snapshot: Snapshot(deviceObject: ["80": "30"]))
        }
    }
}
