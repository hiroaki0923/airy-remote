import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Foundation
import Testing
@testable import AiryRemote

/// 「エアリーを探す」と、IP アドレスが変わったエアリーを探し直すところ。
/// 相手は 192.0.2.0/24（この端末は 192.0.2.10）に偽の機器を置いた `FakeAiryTransport` で、ネットワークには何も送らない
@MainActor
struct DiscoveryTests {
    static func host(_ last: UInt32) -> IPv4Host { IPv4Host(numericValue: 0xC000_0200 | last) }  // 192.0.2.x

    /// ほかのメーカーの普通のエアコン（エアリーではない `0x013001`）
    static func otherMaker() throws -> FakeAiry {
        try FakeAiry(snapshot: .otherAirConditioner, identificationNumber: FakeAiry.identificationNumber(0x41, manufacturer: [0xFF, 0xFF, 0xFE]))
    }

    /// `host` に送った 0xD6 の Get の数（聞いて回った回数の目安）
    static func instanceListGets(to host: IPv4Host, in transport: FakeAiryTransport) async -> Int {
        await transport.sent.filter { $0.destination.host == host && $0.frame.properties.map(\.epc) == [0xD6] }.count
    }

    // MARK: - 探す

    /// ほかのメーカーのエアコンと、誰もいないアドレスの中から、エアリーだけを見つける。1台なら、それを使う
    @Test func scanningFindsTheOneAiryAndUsesIt() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1), Self.host(41): try Self.otherMaker()])
        bench.transport = transport
        let model = bench.model()

        await model.startScan().value
        #expect(model.scanning == nil)
        #expect(model.scanOutcome == .found(1))
        let airy = try #require(model.found.first)
        #expect(model.found.count == 1)
        #expect(airy.host == Self.host(23))
        #expect(airy.eoj == .homeAirConditioner())
        #expect(airy.keySource == .serialNumber)

        let sent = await transport.sent
        // 聞いたのは、この端末（.10）とネットワークアドレス（.0）、ブロードキャストアドレス（.255）を除く 253 件
        let asked = Set(sent.map(\.destination.host))
        #expect(asked.count == 253)
        #expect(!asked.contains(Self.host(10)) && !asked.contains(Self.host(0)) && !asked.contains(Self.host(255)))
        // 送ったのは Get だけ。見つかったので探し直さない（誰もいないアドレスには 0xD6 を1回）
        #expect(sent.allSatisfy { $0.frame.esv == .get })
        #expect(await Self.instanceListGets(to: Self.host(99), in: transport) == 1)

        await model.use(airy)
        #expect(model.showingUnit)
        #expect(model.unit?.power == .on)
        #expect(model.scanOutcome == nil)
        #expect(model.found.isEmpty)
        let next = bench.model()
        #expect(next.identity == airy)
        #expect(next.address == "192.0.2.23")
    }

    /// 途中経過は、どの範囲を、いくつ聞き終えたかを出す
    @Test func theProgressSaysWhichRangeAndHowFar() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.scanTimeout = .milliseconds(300)
        bench.transport = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        let model = bench.model()

        let scan = model.startScan()
        try await until("探し始めない") { model.scanning != nil }
        #expect(model.scanning?.subnetText == "192.0.2.0/24")
        #expect(model.scanning?.total == 253)
        #expect(model.scanning?.retrying == false)
        try await until("途中経過が進まない") { (model.scanning?.done ?? 0) > 0 }
        #expect((model.scanning?.done ?? 253) < 253)
        #expect(model.startScan() == scan)  // 探している間に押しても、もう1回は探さない
        await scan.value
        #expect(model.scanOutcome == .found(1))
    }

    /// 何台もいれば、並べて選んでもらう。見分けるのは IP アドレスとインスタンス番号で、キーは別々
    @Test func severalAiriesAreListedToChooseFrom() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.transport = FakeAiryTransport(devices: [
            Self.host(57): try FakeAiry.numbered(1), Self.host(23): try FakeAiry.numbered(2), Self.host(41): try Self.otherMaker(),
        ])
        let model = bench.model()

        await model.startScan().value
        #expect(model.scanOutcome == .found(2))
        #expect(Set(model.found.map(\.host)) == [Self.host(23), Self.host(57)])
        #expect(Set(model.found.map(\.settingsKey)).count == 2)

        let chosen = try #require(model.found.first { $0.host == Self.host(57) })
        await model.use(chosen)
        #expect(model.identity == chosen)
        #expect(model.unit?.power == .on)
    }

    /// 見つからなければ、そう出す。このプロセスで最初に探したときは、少し待ってもう一度探してから
    @Test func findingNothingIsSaidAfterOneMoreSweep() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(devices: [Self.host(41): try Self.otherMaker()])
        bench.transport = transport
        let model = bench.model()

        await model.startScan().value
        #expect(model.scanOutcome == .nothing(answered: 1))
        #expect(model.found.isEmpty)
        #expect(await Self.instanceListGets(to: Self.host(99), in: transport) == 2)

        // 探し直すのは、このプロセスで最初の1回だけ
        await model.startScan().value
        #expect(model.scanOutcome == .nothing(answered: 1))
        #expect(await Self.instanceListGets(to: Self.host(99), in: transport) == 3)

        // IP の確認も、もう確かめ直さない（許可のダイアログが出るのは、最初に LAN に問い合わせたときだけ）
        model.address = "192.0.2.99"
        await model.probe()
        #expect(model.probeOutcome == .noResponse)
        #expect(await Self.instanceListGets(to: Self.host(99), in: transport) == 5)  // 0xD6 の Get と、そのタイムアウト後の1回
    }

    /// ローカルネットワークの許可のダイアログを出している間は、最初の送信が届かないことがある
    @Test func aFirstScanThatMissesTheAiryIsTriedOnceMore() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = DroppingTransport(FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)]), drops: 253)
        bench.transport = transport
        let model = bench.model()

        let scan = model.startScan()
        try await until("探し直さない") { model.scanning?.retrying == true }
        await scan.value
        #expect(model.scanOutcome == .found(1))
        #expect(model.found.map(\.host) == [Self.host(23)])
        #expect(await transport.attempts > 253)
    }

    /// Wi-Fi が無ければ（携帯と VPN だけ）、ソケットも作らずにそう出す
    @Test func withoutWiFiNothingIsSent() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.interfaces = [
            IPv4Interface(name: "pdp_ip0", address: IPv4Host("198.51.100.7")!, netmask: IPv4Host("255.255.255.255")!,
                          broadcast: nil, isPointToPoint: true),
            IPv4Interface(name: "utun4", address: IPv4Host("100.64.0.2")!, netmask: IPv4Host("255.192.0.0")!,
                          broadcast: nil, isPointToPoint: true),
        ]
        let model = bench.model()  // 口を作ろうとしたら失敗になる

        await model.startScan().value
        #expect(model.scanOutcome == .noWiFi)
        #expect(model.scanning == nil)
    }

    /// どこにも送れなければ（許可が無いときなど）、見つからなかったとは言わずに、送れなかったと出す
    @Test func aScanThatCannotSendIsSaidAsSuch() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FailingTransport()
        bench.transport = transport
        let model = bench.model()

        await model.startScan().value
        #expect(model.scanOutcome == .sendFailed)
        #expect(await transport.attempts == 2 * 253)  // 最初なので、もう一度だけ探した
    }

    /// ほかのアプリ（公式アプリなど）が 3610 を使っていて bind できなければ、見つからなかったとは言わずに、そのアプリを終了するよう案内する。
    /// 終了してもう一度探せば、ソケットを作り直して見つかる
    @Test func aPortTakenByAnotherAppIsSaidAsSuch() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        bench.transport = transport
        bench.failingBinds = 1
        let model = bench.model()

        await model.startScan().value
        #expect(model.scanOutcome == .failed(AppModel.portInUseMessage))
        #expect(model.found.isEmpty)
        #expect(await transport.sent.isEmpty)

        await model.startScan().value
        #expect(model.scanOutcome == .found(1))
    }

    /// 探している途中でバックグラウンドに入ったら、やめる。新しいアドレスには聞かず、探し直しもしない
    @Test func goingToTheBackgroundWhileScanningStopsIt() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.scanTimeout = .milliseconds(300)
        let transport = DroppingTransport(FakeAiryTransport(devices: [:]), drops: .max)
        bench.transport = transport
        let model = bench.model()

        let scan = model.startScan()
        try await until("聞き始めない") { await transport.attempts >= Bench.scanConcurrency }
        model.wentToBackground()
        #expect(model.scanning == nil)
        #expect(model.scanOutcome == .interrupted)
        await scan.value
        #expect(model.scanOutcome == .interrupted)
        #expect(await transport.attempts == Bench.scanConcurrency)
    }

    /// 探している途中で見つかったものを選ぶと、探すのをやめる（残りのアドレスには聞かない）
    @Test func choosingAnAiryWhileTheScanGoesOnStopsIt() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.scanTimeout = .milliseconds(300)
        let transport = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        bench.transport = transport
        let model = bench.model()

        let scan = model.startScan()
        try await until("見つからない") { !model.found.isEmpty }
        #expect(model.scanning != nil)
        await model.use(model.found[0])
        #expect(model.scanning == nil)
        await scan.value
        #expect(model.scanOutcome == nil)
        #expect(model.identity?.host == Self.host(23))
        // 最初に聞いた分と、エアリーを調べ終えて空いた1枠の分だけ（選んだ後は、新しいアドレスに聞かない）
        let asked = Set(await transport.sent.map(\.destination.host))
        #expect(asked.count == Bench.scanConcurrency + 1)
    }

    // MARK: - 探し直す（IP アドレスが変わった）

    /// 設定のキーを何から作るエアリーか
    enum Numbering: CaseIterable, Sendable {
        /// 製造番号（0x8D）がある
        case serialNumber
        /// 0x8D が無く、ノードの識別番号（0x83）がある
        case identificationNumberOnly

        func airy() throws -> FakeAiry {
            switch self {
            case .serialNumber:
                try FakeAiry.numbered(1)
            case .identificationNumberOnly:
                try FakeAiry(snapshot: Snapshot.sanitized.replacing(0x8D, with: nil), identificationNumber: FakeAiry.identificationNumber(7))
            }
        }
    }

    /// 探して見つけたエアリーを使っているモデル
    static func usingTheAiry(in bench: Bench, at host: IPv4Host, transport: any EchonetTransport) async throws -> AppModel {
        bench.transport = transport
        let model = bench.model()
        await model.startScan().value
        let airy = try #require(model.found.first { $0.host == host })
        await model.use(airy)
        #expect(model.unit != nil)
        #expect(model.canFindAgain)
        return model
    }

    /// DHCP でアドレスが変わったら、同じキーのエアリーを探して、動いた先につなぎ直す。新しいアドレスを保存して知らせ、名前はそのまま
    @Test(arguments: Numbering.allCases)
    func anAiryWhoseAddressChangedIsFoundAgainAndSaved(_ numbering: Numbering) async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(devices: [Self.host(23): try numbering.airy(), Self.host(41): try Self.otherMaker()])
        let model = try await Self.usingTheAiry(in: bench, at: Self.host(23), transport: transport)
        let before = try #require(model.identity)
        #expect(before.keySource == (numbering == .serialNumber ? .serialNumber : .identificationNumber))
        model.setUnitName("名前その1")

        await transport.move(from: Self.host(23), to: Self.host(77))
        await model.refresh()
        #expect(model.identity?.host == Self.host(77))
        #expect(model.identity?.settingsKey == before.settingsKey)
        #expect(model.unit?.identity.host == Self.host(77))
        #expect(model.readProblem == nil)
        #expect(model.refinding == nil)
        #expect(model.refindOutcome == nil)
        #expect(model.notice?.contains("192.0.2.77") == true)
        #expect(model.unitName == "名前その1")
        #expect(model.address == "192.0.2.77")
        #expect(await transport.sent.allSatisfy { $0.frame.esv == .get })

        // 次の起動は、新しいアドレスから
        let next = bench.model()
        #expect(next.identity?.host == Self.host(77))
        #expect(next.unitName == "名前その1")

        model.dismissNotice()
        #expect(model.notice == nil)
    }

    /// 見つからなければ、応答が無いことをそのまま出し、「探し直す」を出す。
    /// 前面にいる間は1回だけ探す（読み直すたびに探さない）。「探し直す」を押すか、バックグラウンドから戻れば、また探す
    @Test func anAiryNotFoundAgainKeepsTheBannerAndIsLookedForOncePerForegroundSession() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        let model = try await Self.usingTheAiry(in: bench, at: Self.host(23), transport: transport)
        let airy = try #require(model.identity)
        // 探し直しは、誰もいないアドレスにも 0xD6 を2回（送り直し）送るので、その半分が探し直した回数
        let before = await Self.instanceListGets(to: Self.host(99), in: transport)
        func sweeps() async -> Int { (await Self.instanceListGets(to: Self.host(99), in: transport) - before) / 2 }

        await transport.remove(at: Self.host(23))  // 電源が切れた
        await model.refresh()
        #expect(model.readProblem == .noResponse)
        #expect(model.refindOutcome == .notFound)
        #expect(model.refinding == nil)
        #expect(model.identity == airy)
        #expect(model.notice == nil)
        #expect(await sweeps() == 1)

        await model.refresh()
        #expect(model.readProblem == .noResponse)
        #expect(await sweeps() == 1)

        await model.findAgain()
        #expect(model.readProblem == .noResponse)
        #expect(model.refindOutcome == .notFound)
        #expect(await sweeps() == 2)
        await model.refresh()
        #expect(await sweeps() == 2)

        // バックグラウンドから戻った（ソケットは作り直すので、口も新しくする）
        model.wentToBackground()
        let reopened = FakeAiryTransport(devices: [:])
        bench.transport = reopened
        model.becameActive()
        try await until("前面に戻っても探さない") { await Self.instanceListGets(to: Self.host(99), in: reopened) == 2 }
        try await until("読み出しが終わらない") { !model.refreshing }
        #expect(model.readProblem == .noResponse)
        await model.refresh()
        #expect(await Self.instanceListGets(to: Self.host(99), in: reopened) == 2)
        model.becameInactive()
    }

    /// 探し直しは1回しかしないので、動いた先への最初の 0xD6 が落ちても、送り直して見つける
    @Test func aLostFirstAnswerDoesNotHideTheMovedAiry() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let fake = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        let transport = FirstInstanceListDropped(fake, host: Self.host(77))
        let model = try await Self.usingTheAiry(in: bench, at: Self.host(23), transport: transport)

        await fake.move(from: Self.host(23), to: Self.host(77))
        await transport.arm()
        await model.refresh()
        #expect(await transport.dropped == 1)
        #expect(model.identity?.host == Self.host(77))
        #expect(model.readProblem == nil)
    }

    /// 前面にいる間でも、ネットワークが変わったら（この端末のアドレスが変わった、など）、もう1回探す
    @Test func aChangeOfNetworkAllowsOneMoreLook() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        let model = try await Self.usingTheAiry(in: bench, at: Self.host(23), transport: transport)
        await transport.remove(at: Self.host(23))
        await model.refresh()
        // 最初に探したときの1回と、探し直しの2回（探し直しは送り直す）
        #expect(await Self.instanceListGets(to: Self.host(99), in: transport) == 3)

        bench.interfaces = [IPv4Interface(
            name: "en0", address: Self.host(11), netmask: IPv4Host("255.255.255.0")!, broadcast: Self.host(255)
        )]
        await transport.place(try FakeAiry.numbered(1), at: Self.host(10))  // 前にこの端末がいたアドレス
        await model.refresh()
        #expect(model.identity?.host == Self.host(10))
        #expect(model.readProblem == nil)
    }

    /// 保存したアドレスのネットワークにいなければ（外出先の Wi-Fi など）、そこは探さない
    @Test func anotherNetworkIsNotSearched() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        let model = try await Self.usingTheAiry(in: bench, at: Self.host(23), transport: transport)
        await transport.remove(at: Self.host(23))
        bench.interfaces = [IPv4Interface(
            name: "en0", address: IPv4Host("198.51.100.10")!, netmask: IPv4Host("255.255.255.0")!, broadcast: IPv4Host("198.51.100.255")!
        )]
        let sentBefore = await transport.sent.count

        await model.refresh()
        #expect(model.readProblem == .noResponse)
        #expect(model.refindOutcome == .notOnTheSameNetwork)
        #expect(await transport.sent.dropFirst(sentBefore).allSatisfy { $0.destination.host == Self.host(23) })
    }

    /// 製造番号も識別番号も読めないエアリーは、キーが IP から作ったものなので、動いた先では探せない。探さずに、応答が無いことを出す
    @Test func anAiryKeyedByItsAddressIsNotLookedForElsewhere() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(devices: [
            Self.host(23): try FakeAiry(snapshot: Snapshot.sanitized.replacing(0x8D, with: nil), identificationNumber: nil),
        ])
        bench.transport = transport
        let model = bench.model()
        await model.startScan().value
        let airy = try #require(model.found.first)
        #expect(airy.keySource == .address)
        await model.use(airy)
        #expect(!model.canFindAgain)
        let sentBefore = await transport.sent.count

        await transport.move(from: Self.host(23), to: Self.host(77))
        await model.findAgain()
        #expect(model.readProblem == .noResponse)
        #expect(model.refindOutcome == nil)
        #expect(model.identity?.host == Self.host(23))
        #expect(await transport.sent.dropFirst(sentBefore).allSatisfy { $0.destination.host == Self.host(23) })
    }

    /// デモでは探さない（デモの偽のエアリーは、家の LAN にはいない）
    @Test func theDemoIsNeverLookedForOnTheLAN() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()  // 本物への口を作ろうとしたら失敗になる
        await model.enterDemo()
        #expect(!model.canFindAgain)
        await bench.demoTransport?.remove(at: FakeAiryTransport.defaultDeviceHost)
        await model.findAgain()
        #expect(model.readProblem == .noResponse)
        #expect(model.refindOutcome == nil)
        #expect(await bench.demoTransport?.sent.allSatisfy { $0.destination.host == FakeAiryTransport.defaultDeviceHost } == true)
        #expect(await bench.permission.looks.isEmpty, "the demo never looks at the LAN's permission either")
    }

    // MARK: - ローカルネットワークの許可

    /// 許可を尋ねるダイアログに答えるまでは、聞いて回らない（ダイアログの裏で送った Get は、断られたのか届かなかったのか分からずに失われる）。
    /// 許可されたら、そのまま探す
    @Test func theScanWaitsForTheLocalNetworkPermission() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        await bench.permission.set(.blocked)
        let fake = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        let transport = PermissionTransport(fake, permission: bench.permission)
        bench.transport = transport
        let model = bench.model()

        let scan = model.startScan()
        try await until("許可を待たない") { model.waitingForPermission }
        try await until("許可を見直さない") { await bench.permission.looks.count >= 3 }
        #expect(model.scanning != nil)
        #expect(model.scanOutcome == nil)
        #expect(await transport.stopped == 0, "nothing is sent behind the dialog")
        // 許可を確かめる接続は、聞いて回る相手ではなく、サブネットの最初のアドレスに向ける
        #expect(await bench.permission.looks.allSatisfy { $0 == Self.host(1) })

        await bench.permission.set(.allowed)
        await scan.value
        #expect(!model.waitingForPermission)
        #expect(model.scanOutcome == .found(1))
        #expect(await transport.stopped == 0)
        #expect(await Self.instanceListGets(to: Self.host(99), in: fake) == 1, "found in one sweep")
    }

    /// 許可を待っている間にバックグラウンドに入ったら、待つのをやめる（バックグラウンドでは許可を見ない）
    @Test func goingToTheBackgroundWhileWaitingForThePermissionStopsTheScan() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        await bench.permission.set(.blocked)
        let fake = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        bench.transport = PermissionTransport(fake, permission: bench.permission)
        let model = bench.model()

        let scan = model.startScan()
        try await until("許可を待たない") { model.waitingForPermission }
        model.wentToBackground()
        #expect(!model.waitingForPermission)
        #expect(model.scanOutcome == .interrupted)
        await scan.value
        let looks = await bench.permission.looks.count
        try await Task.sleep(for: .milliseconds(50))
        #expect(await bench.permission.looks.count == looks)
        #expect(!model.waitingForPermission)
        #expect(await fake.sent.isEmpty)
    }

    /// 「詳しい設定」の「つながるか確かめる」も、許可されてから送る
    @Test func theAddressCheckWaitsForThePermissionToo() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        await bench.permission.set(.blocked)
        let fake = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        let transport = PermissionTransport(fake, permission: bench.permission)
        bench.transport = transport
        let model = bench.model()
        model.address = "192.0.2.23"

        let probe = Task { await model.probe() }
        try await until("許可を待たない") { model.waitingForPermission }
        #expect(model.probing)
        await bench.permission.set(.allowed)
        await probe.value
        #expect(!model.waitingForPermission)
        guard case .found(let identities)? = model.probeOutcome else {
            Issue.record("見つからない: \(String(describing: model.probeOutcome))")
            return
        }
        #expect(identities.map(\.host) == [Self.host(23)])
        #expect(await transport.stopped == 0)
    }

    /// 保存したエアリーを読めず、許可に止められていると分かったら、探し直さずに許可を待ち、許可されたらすぐ読み直す
    /// （バックアップから戻した端末では、保存したエアリーは残るが、許可は尋ね直しになる。ダイアログの裏で探し直すと、
    /// 見つからずに前面にいる間の1回を使ってしまう）。送信が断られても、黙って届かなくても同じ
    @Test(arguments: [true, false])
    func aReadStoppedByThePermissionWaitsForItInsteadOfSearching(refuses: Bool) async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let fake = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        let transport = PermissionTransport(fake, permission: bench.permission, refuses: refuses)
        let model = try await Self.usingTheAiry(in: bench, at: Self.host(23), transport: transport)
        let sweeps = await Self.instanceListGets(to: Self.host(99), in: fake)

        await fake.move(from: Self.host(23), to: Self.host(77))
        await bench.permission.set(.blocked)
        await model.refresh()
        #expect(model.readProblem == .localNetworkBlocked)
        #expect(model.refinding == nil)
        #expect(model.refindOutcome == nil)
        #expect(await Self.instanceListGets(to: Self.host(99), in: fake) == sweeps, "no sweep behind the dialog")

        await bench.permission.set(.allowed)
        try await until("許可されても読み直さない", timeout: .seconds(5)) { model.identity?.host == Self.host(77) }
        try await until("読み出しが終わらない") { !model.refreshing }
        #expect(model.readProblem == nil)
        #expect(model.notice?.contains("192.0.2.77") == true)
    }

    /// 許可を待っている間にバックグラウンドに入ったら、待つのをやめる。前面に戻って読めなければ、また待つ
    @Test func waitingForThePermissionStopsInTheBackground() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let fake = FakeAiryTransport(devices: [Self.host(23): try FakeAiry.numbered(1)])
        let model = try await Self.usingTheAiry(
            in: bench, at: Self.host(23), transport: PermissionTransport(fake, permission: bench.permission)
        )
        await bench.permission.set(.blocked)
        await model.refresh()
        #expect(model.readProblem == .localNetworkBlocked)
        try await until("許可を見直さない") { await bench.permission.looks.count >= 3 }

        model.wentToBackground()
        try await Task.sleep(for: .milliseconds(30))
        let looks = await bench.permission.looks.count
        try await Task.sleep(for: .milliseconds(50))
        #expect(await bench.permission.looks.count == looks, "no looking at the LAN from the background")
    }
}

/// `host` への最初の 0xD6 の Get を1つだけ落とす（`arm` してから）。ほかは偽の機器に届ける
final class FirstInstanceListDropped: EchonetTransport {
    let inner: FakeAiryTransport
    let host: IPv4Host
    private let state = State()

    init(_ inner: FakeAiryTransport, host: IPv4Host) {
        self.inner = inner
        self.host = host
    }

    var datagrams: AsyncStream<Datagram> { inner.datagrams }

    func arm() async { await state.arm() }

    var dropped: Int {
        get async { await state.dropped }
    }

    func send(_ bytes: [UInt8], to endpoint: IPv4Endpoint) async throws {
        if endpoint.host == host, (try? Frame(decoding: bytes))?.properties.map(\.epc) == [0xD6], await state.dropsNext() {
            return
        }
        try await inner.send(bytes, to: endpoint)
    }

    private actor State {
        private var armed = false
        private(set) var dropped = 0

        func arm() { armed = true }

        func dropsNext() -> Bool {
            guard armed, dropped == 0 else { return false }
            dropped += 1
            return true
        }
    }
}
