import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Foundation
import Testing
@testable import AiryRemote

/// 画面が共有するモデル。偽のエアリー（プロセス内）を相手にし、ネットワークには何も送らない
@MainActor
struct AppModelTests {
    static let airyAddress = FakeAiryTransport.defaultDeviceHost.description

    /// テストを動かしているアプリは、自分のモデルを動かさない（保存してあるエアリーにつないでしまう）
    @Test func theAppLeavesItsOwnModelAloneWhileHostingTheTests() {
        #expect(AiryRemoteApp.hostingUnitTests)
    }

    // MARK: - 確かめる

    @Test func aTypedAddressIsProbedAndTheAiryIsKept() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(try FakeAiry())
        bench.transport = transport
        let model = bench.model()
        #expect(!model.showingUnit)

        model.address = " \(Self.airyAddress) "
        await model.probe()
        guard case .found(let found) = model.probeOutcome else {
            Issue.record("見つからなかった: \(String(describing: model.probeOutcome))")
            return
        }
        #expect(model.address == Self.airyAddress)
        #expect(found.count == 1)
        #expect(found[0].host == FakeAiryTransport.defaultDeviceHost)
        #expect(found[0].eoj == .homeAirConditioner())

        await model.use(found[0])
        #expect(model.showingUnit)
        #expect(model.unit?.power == .on)
        #expect(model.unit?.channels.map(\.label) == ["A", "B", "C"])
        #expect(model.lastUpdated != nil)

        // 次に起動したときも、同じエアリーを相手にする
        let next = bench.model()
        #expect(next.identity == found[0])
        #expect(next.address == Self.airyAddress)
    }

    @Test func nothingAtTheAddressIsNoResponseAfterOneMoreTry() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(try FakeAiry())
        bench.transport = transport
        let model = bench.model()

        model.address = "192.0.2.99"
        await model.probe()
        #expect(model.probeOutcome == .noResponse)
        // 0xD6 の Get と、そのタイムアウト後の1回を、確かめ直してもう一度
        #expect(await transport.sent.count == 4)

        // 確かめ直すのは、このプロセスで最初の1回だけ
        await model.probe()
        #expect(model.probeOutcome == .noResponse)
        #expect(await transport.sent.count == 6)
    }

    /// ローカルネットワークの許可のダイアログを出している間は、最初の送信が届かないことがある
    @Test func aFirstProbeThatGetsNoAnswerIsTriedOnceMore() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = DroppingTransport(FakeAiryTransport(try FakeAiry()), drops: 2)
        bench.transport = transport
        let model = bench.model()

        model.address = Self.airyAddress
        await model.probe()
        guard case .found = model.probeOutcome else {
            Issue.record("確かめ直しても見つからなかった: \(String(describing: model.probeOutcome))")
            return
        }
        #expect(await transport.attempts > 2)
    }

    @Test func somethingElseAtTheAddressIsNotAnAiry() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        var snapshot = Snapshot.sanitized
        snapshot.deviceObject["8A"] = "000006"  // ほかのメーカー（推測で作った値）
        let transport = FakeAiryTransport(try FakeAiry(snapshot: snapshot))
        bench.transport = transport
        let model = bench.model()

        model.address = Self.airyAddress
        await model.probe()
        #expect(model.probeOutcome == .notAnAiry)
        #expect(!model.showingUnit)
    }

    @Test func aSendThatFailsIsSaidAsSuchAfterOneMoreTry() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FailingTransport()
        bench.transport = transport
        let model = bench.model()

        model.address = Self.airyAddress
        await model.probe()
        guard case .sendFailed = model.probeOutcome else {
            Issue.record("送れなかったことになっていない: \(String(describing: model.probeOutcome))")
            return
        }
        #expect(await transport.attempts == 2)
    }

    /// 日本語入力のままだと、数字やピリオドが全角や句点になる
    @Test(arguments: ["１９２．０．２．１", "192。0。2。1", "192．0．2．1", "１９２.０.２.１", " 192.0.2.1\u{3000}", "192.0.2.1\n"])
    func anAddressTypedWithTheJapaneseKeyboardIsReadAsIPv4(_ typed: String) async throws {
        #expect(AppModel.normalizedAddress(typed) == "192.0.2.1")

        let bench = Bench()
        defer { bench.throwAway() }
        bench.transport = FakeAiryTransport(try FakeAiry())
        let model = bench.model()
        model.address = typed
        await model.probe()
        #expect(model.address == Self.airyAddress)
        guard case .found = model.probeOutcome else {
            Issue.record("見つからなかった: \(String(describing: model.probeOutcome))")
            return
        }
    }

    /// 確かめている途中でバックグラウンドに入ると、ソケットを閉じる。閉じたソケットでの失敗を、許可の問題として出さない
    @Test func goingToTheBackgroundWhileProbingIsNotBlamedOnThePermission() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = DroppingTransport(FakeAiryTransport(try FakeAiry()), drops: .max)
        bench.transport = transport
        let model = bench.model()
        model.address = Self.airyAddress

        let probing = Task { await model.probe() }
        try await until("確かめ始めない") { model.probing }
        try await Task.sleep(for: .milliseconds(30))
        model.wentToBackground()
        await probing.value
        #expect(model.probeOutcome == .interrupted)
        #expect(!model.probing)
        // 閉じた後は、確かめ直さない（0xD6 の Get と、そのタイムアウト後の1回だけ）
        #expect(await transport.attempts == 2)
    }

    @Test(arguments: ["", "192.0.2", "192.0.2.300", "0.0.0.0", "224.0.23.0", "255.255.255.255", "airy.local"])
    func anAddressThatCannotBeProbedIsRefusedWithoutSending(_ typed: String) async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()  // 口を作ろうとしたら失敗になる

        model.address = typed
        await model.probe()
        #expect(model.probeOutcome == .invalidAddress)
    }

    // MARK: - デモ

    @Test func theDemoShowsTheFakeAiryWithoutTouchingTheLAN() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()  // 本物への口を作ろうとしたら失敗になる

        await model.enterDemo()
        #expect(model.demo)
        #expect(model.showingUnit)
        #expect(model.identity?.host == FakeAiryTransport.defaultDeviceHost)
        let unit = try #require(model.unit)
        #expect(unit.mode == .cooling)
        #expect(unit.outdoorTemperature == 29)
        #expect(unit.channels.map(\.operation) == [.off, .on, .off])
        #expect(unit.channels.map(\.roomTemperature) == [28, 28, 23])
        #expect(bench.defaults.bool(forKey: DefaultsKey.demo))

        await model.leaveDemo()
        #expect(!model.demo)
        #expect(!model.showingUnit)
        #expect(model.unit == nil)
        #expect(!bench.defaults.bool(forKey: DefaultsKey.demo))
    }

    @Test func aDemoLeftOnIsBackAtTheNextLaunch() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        await bench.model().enterDemo()

        let next = bench.model()
        #expect(next.demo)
        #expect(next.showingUnit)
        await next.start()
        #expect(next.unit?.power == .on)
    }

    // MARK: - 操作

    @Test func aChannelCommandShowsWhatWasReadBack() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        #expect(model.unit?.channels[0].operation == .off)

        let task = model.send(.operation(on: true), to: 0)
        #expect(model.inFlight.contains(.channel(0, .operation)))
        #expect(model.shown(.channel(0, .operation), false) == true)
        await task.value
        #expect(model.inFlight.isEmpty)
        #expect(model.failures.isEmpty)
        #expect(model.unit?.channels[0].operation == .on)

        // 0xF1 は対象の1バイトだけが変わる
        let written = try #require(await bench.demoTransport?.sent.last { $0.frame.esv == .setC }?.frame.properties.first?.edt)
        #expect(written == Hex.bytes("311B4130000030 311B4130000031 30174130000030 00000000000000"))
    }

    // MARK: - 系統のタイルの「運転」の切り替え

    /// キープは切り替えを OFF に出す。切り替えると ON（0x31）を書き、その次に切り替えると OFF（0x30）を書く。0x32 は書かない
    @Test func theRunSwitchTurnsAChannelInKeepOnAndThenOff() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        let transport = try #require(bench.demoTransport)
        // docs/airy-protocol.md §3 テストベクタ (2) の keep（系統 B）
        await transport.change(0xF1, to: Hex.bytes("301B4130000030321B41300000313017413000003000000000000000")!)
        try await until("INF が画面に届かなかった") { model.unit?.channels[1].operation == .keep }
        func channelB() throws -> AiryChannel { try #require(model.unit?.channels[1]) }
        #expect(!model.runSwitch(of: try channelB()))

        // タイルの切り替えと同じく、いま出している位置の逆を送る
        let on = model.send(.operation(on: !model.runSwitch(of: try channelB())), to: 1)
        #expect(model.runSwitch(of: try channelB()))  // 送っている間は、送った側に出す
        #expect(try channelB().operation == .keep)  // 札は、確かめるまで機器の値のまま
        await on.value
        #expect(model.failures.isEmpty)
        #expect(try channelB().operation == .on)
        #expect(model.runSwitch(of: try channelB()))
        let written = try #require(await transport.sent.last { $0.frame.esv == .setC }?.frame.properties.first?.edt)
        #expect(written == Hex.bytes("301B4130000030 311B4130000031 30174130000030 00000000000000"))

        await model.send(.operation(on: !model.runSwitch(of: try channelB())), to: 1).value
        #expect(try channelB().operation == .off)
        #expect(!model.runSwitch(of: try channelB()))
        let writtenOff = try #require(await transport.sent.last { $0.frame.esv == .setC }?.frame.properties.first?.edt)
        #expect(writtenOff == Hex.bytes("301B4130000030 301B4130000031 30174130000030 00000000000000"))
    }

    /// 知らない運転状態も切り替えは OFF に出し（札は生の値）、切り替えると ON（0x31）を書く
    @Test func theRunSwitchTurnsAChannelWithAnUnknownValueOn() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        let transport = try #require(bench.demoTransport)
        // 系統 C の運転状態だけを、名前の無い値にする（ほかはデモの値のまま）
        await transport.change(0xF1, to: Hex.bytes("301B4130000030311B41300000313317413000003000000000000000")!)
        try await until("INF が画面に届かなかった") { model.unit?.channels[2].operation == .unknown(0x33) }
        func channelC() throws -> AiryChannel { try #require(model.unit?.channels[2]) }
        #expect(!model.runSwitch(of: try channelC()))
        #expect(try channelC().operation.text == "不明（0x33）")

        await model.send(.operation(on: !model.runSwitch(of: try channelC())), to: 2).value
        #expect(model.failures.isEmpty)
        #expect(try channelC().operation == .on)
        let written = try #require(await transport.sent.last { $0.frame.esv == .setC }?.frame.properties.first?.edt)
        #expect(written == Hex.bytes("301B4130000030 311B4130000031 31174130000030 00000000000000"))
    }

    /// 送っている間に切り替えを戻しても、重ねて送らない（ON を書いている途中で OFF を書き始めない）。
    /// 切り替えは送った側（ON）のまま出し、送り終えてから切り替えれば OFF を書く
    @Test func flippingTheRunSwitchBackWhileSendingIsNotSentOnTop() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        let transport = try #require(bench.demoTransport)
        func channelA() throws -> AiryChannel { try #require(model.unit?.channels[0]) }
        #expect(try channelA().operation == .off)
        let before = await transport.sent.count

        let on = model.send(.operation(on: !model.runSwitch(of: try channelA())), to: 0)
        #expect(model.inFlight.contains(.channel(0, .operation)))  // 切り替えは押せない
        let off = model.send(.operation(on: !model.runSwitch(of: try channelA())), to: 0)
        #expect(model.runSwitch(of: try channelA()))
        await on.value
        await off.value
        #expect(model.failures.isEmpty)
        #expect(try channelA().operation == .on)
        let setCs = await transport.sent.dropFirst(before).filter { $0.frame.esv == .setC }
        #expect(setCs.count == 1)
        #expect(setCs.first?.frame.properties.first?.edt.first == 0x31)

        await model.send(.operation(on: !model.runSwitch(of: try channelA())), to: 0).value
        #expect(try channelA().operation == .off)
        let setCsAfter = await transport.sent.dropFirst(before).filter { $0.frame.esv == .setC }
        #expect(setCsAfter.count == 2)
        #expect(setCsAfter.last?.frame.properties.first?.edt.first == 0x30)
    }

    /// 画面は、運転モード（公式アプリの5つ以外なら nil）を Optional で渡す。送っていなければ、nil もそのまま返す
    @Test func whatIsShownIsTheDevicesValueUnlessSomethingIsBeingSent() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        let unit = try #require(model.unit)
        #expect(model.shown(.mode, unit.modeSetting) == .cooling)
        #expect(model.shown(.mode, AiryModeSetting?.none) == nil)

        let task = model.setMode(.heating)
        #expect(model.shown(.mode, unit.modeSetting) == .heating)
        #expect(model.shown(.mode, AiryModeSetting?.none) == .heating)
        await task.value
        #expect(model.shown(.mode, model.unit?.modeSetting) == .heating)
    }

    @Test func theSameControlIsNotSentTwiceAtOnce() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        let before = await bench.demoTransport?.sent.count ?? 0

        let first = model.setAway(true)
        let second = model.setAway(true)
        await first.value
        await second.value
        let setCs = await bench.demoTransport?.sent.dropFirst(before).filter { $0.frame.esv == .setC }
        #expect(setCs?.count == 1)
        #expect(model.unit?.away == .on)
    }

    @Test func modeAndPowerAreReadBack() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()

        await model.setMode(.dehumidify(.strong)).value
        #expect(model.unit?.modeSetting == .dehumidify(.strong))
        await model.setPower(false).value
        #expect(model.unit?.power == .off)
        #expect(model.failures.isEmpty)
    }

    /// 運転モード、おでかけ、主電源を変えると、エアリーが系統の運転状態も変える（docs/airy-protocol.md §5、§6）。
    /// 操作の後に全体を読み直しているので、次の定期の読み出しを待たずに画面に出る
    @Test func whatTheAiryDoesToTheChannelsAfterACommandIsShown() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        // デモは冷房。ベースの系統 C は止まっている
        #expect(model.unit?.channels.map(\.operation) == [.off, .on, .off])

        await model.setMode(.heating).value
        #expect(model.unit?.channels.map(\.operation) == [.off, .on, .on])
        await model.setAway(true).value
        #expect(model.unit?.channels.map(\.operation) == [.off, .keep, .keep])
        await model.setAway(false).value
        #expect(model.unit?.channels.map(\.operation) == [.off, .on, .on])
        await model.setMode(.cooling).value
        #expect(model.unit?.channels.map(\.operation) == [.off, .on, .off])
        await model.setPower(false).value
        #expect(model.unit?.channels.map(\.operation) == [.off, .off, .off])
        #expect(model.failures.isEmpty)
    }

    @Test func theBaseSystemIsReadOnceAfterConnecting() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        // 伏せた既定値は、実機と同じく系統 C がベース（0xF2 の先頭が `03310`）。デモは冷房なので、止められている
        #expect((0..<3).map { model.unit?.isBase($0) } == [false, false, true])
        #expect(model.unit?.isRestingBase(2) == true)
        #expect(model.unit?.properties[0xF2]?.count == 5)  // 製造番号のあるところは持たない

        await model.refresh()
        #expect(model.unit?.isBase(2) == true)
        let asked = await bench.demoTransport?.sent.filter { $0.frame.properties.map(\.epc).contains(0xF2) }.count
        #expect(asked == 1)
    }

    /// ピークカット（0xF9）は、全体のシートを開いている間だけ読む。ふだんの読み出しは公式アプリと同じ 12 個のまま
    @Test func peakCutIsReadOnlyWhileTheSheetIsOpen() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        let transport = try #require(bench.demoTransport)
        func askedForF9() async -> Int { await transport.sent.filter { $0.frame.properties.map(\.epc).contains(0xF9) }.count }

        await model.refresh()
        #expect(await askedForF9() == 0)
        #expect(model.unit?.peakCut == nil)

        model.watchPeakCut(true)  // シートを開いた
        try await until("開いてすぐに読まない") { model.unit?.peakCut == false }
        #expect(await askedForF9() == 1)

        // 壁のリモコンでピークカットを ON にした（実機は INF を送らない）。次の読み出しで出る
        var f9 = [UInt8](repeating: 0, count: 173)
        f9[AiryUnit.peakCutIndex] = 0x01
        await transport.change(0xF9, to: f9)
        await model.refresh()
        #expect(model.unit?.peakCut == true)

        model.watchPeakCut(false)  // シートを閉じた
        let before = await askedForF9()
        await model.refresh()
        #expect(await askedForF9() == before)
    }

    @Test func theMotionSensorSettingIsWrittenAndReadBack() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        #expect((0..<3).map { model.unit?.motionSensor(of: $0) } == [.on, .on, .off])

        await model.setMotionSensor(false, of: 1).value
        #expect(model.failures.isEmpty)
        #expect((0..<3).map { model.unit?.motionSensor(of: $0) } == [.on, .off, .off])
        let setC = try #require(await bench.demoTransport?.sent.last { $0.frame.esv == .setC }?.frame)
        #expect(setC.properties.map(\.epc) == [0xF3])
    }

    @Test func setpointStepsStayInsideTheRange() {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        #expect(model.setpointRange == 16...30)
        #expect(model.setpointTarget(from: 20, by: 1) == 21)
        #expect(model.setpointTarget(from: 20, by: -1) == 19)
        #expect(model.setpointTarget(from: 30, by: 1) == nil)
        #expect(model.setpointTarget(from: 16, by: -1) == nil)
        // 範囲の外にある値からは、範囲に近づく向きにだけ動かせる
        #expect(model.setpointTarget(from: 35, by: 1) == nil)
        #expect(model.setpointTarget(from: 35, by: -1) == 30)
        #expect(model.setpointTarget(from: 10, by: 1) == 16)
    }

    @Test func aSetpointOutsideTheRangeIsNotSent() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        model.setSetpointRange(lower: 18, upper: 28)
        #expect(model.setpointRange == 18...28)
        let before = await bench.demoTransport?.sent.count ?? 0

        await model.send(.setpoint(29), to: 0).value
        let failure = try #require(model.failures[.channel(0, .setpoint)])
        #expect(failure.contains("範囲"))
        let setCs = await bench.demoTransport?.sent.dropFirst(before).filter { $0.frame.esv == .setC }
        #expect(setCs?.isEmpty == true)

        // 範囲も次の起動に残る
        #expect(bench.model().setpointRange == 18...28)
    }

    /// 範囲を変えても AiryConnection を作り直さない。2つあると、0xF1 の読み直しと書き込みが入れ違い、片方の操作が消える
    @Test func changingTheRangeDoesNotLetTwoCommandsOverwriteEachOther() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()

        let first = model.send(.operation(on: true), to: 0)
        model.setSetpointRange(lower: 18, upper: 28)
        let second = model.send(.operation(on: true), to: 2)
        await first.value
        await second.value
        #expect(model.failures.isEmpty)
        let f1 = try #require(await bench.demoTransport?.device()?.objects[FakeAiry.deviceEOJ]?.values[0xF1])
        #expect(f1[0] == 0x31)
        #expect(f1[14] == 0x31)
    }

    /// 実機はネットワークから主電源を入れると全系統を ON に戻す（おすすめタイマー未設定のとき）。既定では、切る前に停止していた系統を戻す
    @Test func powerOnPutsChannelsBackByDefault() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        #expect(model.restoresChannelsAfterPowerOn)
        #expect(model.restoreDelaySeconds == 3)
        await model.enterDemo()
        model.setRestoreDelay(seconds: 1)
        model.setRestoreDelay(seconds: 0)  // 範囲の外は受け付けない
        #expect(model.restoreDelaySeconds == 1)

        await model.setPower(false).value
        #expect(model.unit?.power == .off)
        #expect(model.unit?.channels.map(\.operation) == [.off, .off, .off])
        // 主電源を入れると、エアリー（偽のエアリーも）は止めてあった系統 A も動かす。それを止め直す
        await model.setPower(true).value
        #expect(await bench.demoTransport?.sent.last { $0.frame.esv == .setC }?.frame.properties.map(\.epc) == [0xF1])
        #expect(model.failures.isEmpty)
        #expect(model.unit?.power == .on)
        #expect(model.unit?.channels.map(\.operation) == [.off, .on, .off])

        // 設定は次の起動にも残る
        let next = bench.model()
        #expect(next.restoresChannelsAfterPowerOn)
        #expect(next.restoreDelaySeconds == 1)
    }

    /// 設定で OFF にすれば、主電源を入れた後に系統を戻さない（エアリーが ON にしたまま）
    @Test func powerOnLeavesChannelsWhenTurnedOffInSettings() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        model.setRestoresChannelsAfterPowerOn(false)

        await model.setPower(false).value
        await model.setPower(true).value
        #expect(await bench.demoTransport?.sent.last { $0.frame.esv == .setC }?.frame.properties.map(\.epc) == [0x80])
        #expect(model.failures.isEmpty)
        #expect(model.unit?.power == .on)
        // おすすめタイマーが OFF の系統 A は、止めてあっても運転になったまま（B と C は時間帯しだいで on か keep）
        #expect(model.unit?.channels.first?.operation == .on)

        let next = bench.model()
        #expect(!next.restoresChannelsAfterPowerOn)
    }

    /// デモで送った操作が、デモを終えた後に終わっても、本物のエアリーの画面に失敗や途中経過を残さない
    @Test func aCommandLeftBehindByLeavingTheDemoDoesNotMarkTheRealAiry() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.transport = FakeAiryTransport(try FakeAiry())
        let model = bench.model()
        model.address = Self.airyAddress
        await model.probe()
        guard case .found(let found) = model.probeOutcome else {
            Issue.record("見つからなかった")
            return
        }
        await model.use(found[0])
        await model.enterDemo()
        bench.transport = FakeAiryTransport(try FakeAiry())  // 本物の口は、作り直すたびに新しくなる

        let task = model.send(.operation(on: true), to: 0)
        await model.leaveDemo()
        #expect(model.identity == found[0])
        let again = model.send(.operation(on: true), to: 0)  // 本物のエアリーに同じ操作を送る
        await task.value
        #expect(model.failures.isEmpty)
        await again.value
        #expect(model.failures.isEmpty)
        #expect(model.inFlight.isEmpty)
        #expect(model.unit?.channels[0].operation == .on)
    }

    /// タイルで風量とおすすめタイマーを続けて押すと、1回ずつ送る。どちらも 0xF1 を読み直してから1バイトだけ変えるので、互いに消し合わない
    @Test func fanAndTimerTapsAreSentOnceEachWithoutOverwritingEachOther() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        let transport = try #require(bench.demoTransport)
        let before = await transport.sent.count

        let fan = model.send(.fan(.high), to: 0)
        let timer = model.send(.timer(on: true), to: 0)
        await fan.value
        await timer.value
        #expect(model.failures.isEmpty)
        let setCs = await transport.sent.dropFirst(before).filter { $0.frame.esv == .setC }
        #expect(setCs.count == 2)
        #expect(model.unit?.channels[0].fan == .high)
        #expect(model.unit?.channels[0].timer == .on)
        let f1 = try #require(await transport.device()?.objects[FakeAiry.deviceEOJ]?.values[0xF1])
        #expect(f1 == Hex.bytes("301B3230000031 311B4130000031 30174130000030 00000000000000"))
    }

    // MARK: - 設定温度の −/+（押し終えてから送る）

    /// 続けて押すと、画面の値はすぐ変わるが、送るのは押し終えてからの1回だけ（最後の値）
    @Test func severalStepsSendOneSetpointWithTheLastValue() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        let transport = try #require(bench.demoTransport)
        let control = Control.channel(0, .setpoint)
        func channelA() throws -> AiryChannel { try #require(model.unit?.channels.first) }
        #expect(try channelA().setpoint == 27)
        let before = await transport.sent.count

        for delta in [1, 1, 1, 1, -1] {  // 27 → 28 → 29 → 30 → 30（上限）→ 29
            model.stepSetpoint(of: try channelA(), by: delta)
        }
        #expect(model.shown(control, try channelA().setpoint) == 29)
        #expect(model.settling == [control])
        #expect(model.isUnconfirmed(control))
        #expect(model.inFlight.isEmpty)
        #expect(await transport.sent.count == before)  // まだ何も送っていない

        bench.settle.open()
        try await until("送り終わらない") { model.settling.isEmpty && model.inFlight.isEmpty }
        let setCs = await transport.sent.dropFirst(before).filter { $0.frame.esv == .setC }
        #expect(setCs.count == 1)
        // 0xF1 は A の設定温度（29℃ = 0x1D）の1バイトだけが変わる
        #expect(setCs.first?.frame.properties.first?.edt == Hex.bytes("301D4130000030 311B4130000031 30174130000030 00000000000000"))
        #expect(try channelA().setpoint == 29)
        #expect(model.requested[control] == nil)
        #expect(!model.isUnconfirmed(control))
        #expect(model.failures.isEmpty)
    }

    /// 押し終えた値が機器から読んだ値と同じなら（+ の後に −）、何も送らない（0xF1 を読み直しも書きもしない）
    @Test func stepsThatEndOnTheValueReadFromTheUnitSendNothing() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        let transport = try #require(bench.demoTransport)
        let control = Control.channel(0, .setpoint)
        func channelA() throws -> AiryChannel { try #require(model.unit?.channels.first) }
        #expect(try channelA().setpoint == 27)
        let before = await transport.sent.count

        model.stepSetpoint(of: try channelA(), by: 1)
        model.stepSetpoint(of: try channelA(), by: -1)  // 27 → 28 → 27
        #expect(model.shown(control, try channelA().setpoint) == 27)
        #expect(model.isUnconfirmed(control))

        bench.settle.open()
        try await until("待ちが終わらない") { model.settling.isEmpty }
        #expect(model.inFlight.isEmpty)
        #expect(model.requested[control] == nil)
        #expect(!model.isUnconfirmed(control))
        #expect(model.failures.isEmpty)
        #expect(await transport.sent.count == before)  // Get も SetC も送っていない
        #expect(try channelA().setpoint == 27)
    }

    /// 押している間に定期の読み出しや INF が来ても、画面の値（送る前の値）は戻らず、続けて押すとその値から動く。
    /// 送った後は、機器から読んだ値を出す
    @Test func aPollWhileAdjustingDoesNotResetTheShownTarget() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        let transport = try #require(bench.demoTransport)
        let control = Control.channel(0, .setpoint)
        func channelA() throws -> AiryChannel { try #require(model.unit?.channels.first) }

        model.stepSetpoint(of: try channelA(), by: 1)
        model.stepSetpoint(of: try channelA(), by: 1)
        await model.refresh()  // 定期の読み出し
        #expect(try channelA().setpoint == 27)  // 機器はまだ 27℃
        #expect(model.shown(control, try channelA().setpoint) == 29)

        // 壁のリモコンで 25℃ にされた（INF）
        await transport.change(0xF1, to: Hex.bytes("30194130000030 311B4130000031 30174130000030 00000000000000")!)
        try await until("INF が届かない") { (try? channelA().setpoint) == 25 }
        #expect(model.shown(control, try channelA().setpoint) == 29)
        model.stepSetpoint(of: try channelA(), by: 1)
        #expect(model.shown(control, try channelA().setpoint) == 30)

        bench.settle.open()
        try await until("送り終わらない") { model.settling.isEmpty && model.inFlight.isEmpty }
        #expect(model.failures.isEmpty)
        #expect(try channelA().setpoint == 30)
        #expect(model.requested[control] == nil)

        // 送った後は、読んだ値がそのまま出る
        await transport.change(0xF1, to: Hex.bytes("301A4130000030 311B4130000031 30174130000030 00000000000000")!)
        try await until("INF が届かない") { (try? channelA().setpoint) == 26 }
        #expect(model.shown(control, try channelA().setpoint) == 26)
    }

    /// 送れなかったら、機器から読んだ値に戻して、失敗を出す。次に押すと失敗は消え、読んだ値から動かす
    @Test func aFailedSetpointGoesBackToTheValueReadFromTheUnit() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.demoOptions = FakeAiryOptions(acceptedF1Lengths: [21])  // 28 バイトの 0xF1 を断る（SetC_SNA）
        let model = bench.model()
        await model.enterDemo()
        let control = Control.channel(0, .setpoint)
        func channelA() throws -> AiryChannel { try #require(model.unit?.channels.first) }

        model.stepSetpoint(of: try channelA(), by: 1)
        model.stepSetpoint(of: try channelA(), by: 1)
        #expect(model.shown(control, try channelA().setpoint) == 29)
        bench.settle.open()
        try await until("送り終わらない") { model.settling.isEmpty && model.inFlight.isEmpty }

        let failure = try #require(model.failures[control])
        #expect(failure.contains("受け付けられませんでした"))
        #expect(model.requested[control] == nil)
        #expect(try channelA().setpoint == 27)
        #expect(model.shown(control, try channelA().setpoint) == 27)

        model.stepSetpoint(of: try channelA(), by: -1)
        #expect(model.failures[control] == nil)
        #expect(model.shown(control, try channelA().setpoint) == 26)
        try await until("送り終わらない") { model.settling.isEmpty && model.inFlight.isEmpty }
    }

    /// 送る前にバックグラウンドに入ったら送らない（戻ってきたときに、離れる前の操作を黙って送らない）。読んだ値に戻して、失敗として出す
    @Test func aSetpointNotYetSentIsDroppedWhenTheAppGoesToTheBackground() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        let transport = try #require(bench.demoTransport)
        let control = Control.channel(0, .setpoint)
        func channelA() throws -> AiryChannel { try #require(model.unit?.channels.first) }
        let before = await transport.sent.count

        model.stepSetpoint(of: try channelA(), by: 1)
        model.wentToBackground()
        #expect(model.settling.isEmpty)
        #expect(model.requested[control] == nil)
        #expect(model.failures[control] != nil)
        #expect(model.shown(control, try channelA().setpoint) == 27)

        bench.settle.open()
        try await Task.sleep(for: .milliseconds(50))
        let setCs = await transport.sent.dropFirst(before).filter { $0.frame.esv == .setC }
        #expect(setCs.isEmpty)
        #expect(model.failures[control] != nil)
    }

    @Test func anUnusableRangeIsIgnored() {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        model.setSetpointRange(lower: 30, upper: 30)
        model.setSetpointRange(lower: 20, upper: 51)
        #expect(model.setpointRange == 16...30)
    }

    // MARK: - 通知と定期の読み出し

    /// 0xF1 は変わると機器が INF で送ってくる（おすすめタイマーと人感センサーで on と keep が入れ替わる）
    @Test func anAnnouncementFromTheAiryIsShown() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()

        // docs/airy-protocol.md §3 テストベクタ (2) の keep
        await bench.demoTransport?.change(0xF1, to: Hex.bytes("301B4130000030321B41300000313017413000003000000000000000")!)
        try await until("INF が画面に届かなかった") { model.unit?.channels[1].operation == .keep }
        #expect(model.unit?.power == .on)  // ほかの値は残る
    }

    // MARK: - 通知を受けているか（設定画面の「更新」）

    /// 偽のエアリーを、本物のエアリーとして確かめて使う
    private func use(_ transport: FakeAiryTransport, on bench: Bench) async throws -> AppModel {
        bench.transport = transport
        let model = bench.model()
        model.address = Self.airyAddress
        await model.probe()
        guard case .found(let found) = model.probeOutcome else {
            Issue.record("見つからなかった")
            throw CancellationError()
        }
        await model.use(found[0])
        return model
    }

    /// docs/airy-protocol.md §3 テストベクタ (2) の keep。偽のエアリーは、これを 224.0.23.0 宛ての INF で知らせる
    private static let keep = Hex.bytes("301B4130000030321B41300000313017413000003000000000000000")!

    /// 通知を受ける設定でなければ、定期の読み出しだけで動いていると出す（届いた INF は、これまでどおり画面に取り込む）
    @Test func withoutTheSettingOnlyPollingIsReported() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(try FakeAiry())
        let model = try await use(transport, on: bench)
        #expect(model.updateMode() == .polling)

        await transport.change(0xF1, to: Self.keep)
        try await until("INF が画面に届かなかった") { model.unit?.channels[1].operation == .keep }
        #expect(model.updateMode() == .polling)
        #expect(model.lastAnnouncement == nil)
    }

    /// 通知を受ける設定なら、エアリーの INF がマルチキャストで届くまでは「待っている」、届いたら「届いている」と出す。
    /// しばらく届かなければ（約 1 分ごとの 0x97 が 2 回続けて来ない）、また「待っている」に戻す
    @Test func anAnnouncementByMulticastIsReportedUntilItGoesStale() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.defaults.set(true, forKey: DefaultsKey.listensForAnnouncements)
        let transport = FakeAiryTransport(try FakeAiry())
        let model = try await use(transport, on: bench)
        #expect(model.updateMode() == .waiting)

        await transport.change(0xF1, to: Self.keep)
        try await until("INF が届いたことになっていない") { model.lastAnnouncement != nil }
        let last = try #require(model.lastAnnouncement)
        #expect(model.unit?.channels[1].operation == .keep)
        #expect(model.updateMode(at: last.addingTimeInterval(149)) == .announced(last))
        #expect(model.updateMode(at: last.addingTimeInterval(151)) == .waiting)

        // 口を閉じたら（バックグラウンド）、前に届いたことは忘れる
        model.wentToBackground()
        #expect(model.updateMode() == .polling)
        model.becameActive()
        model.becameInactive()
        #expect(model.updateMode() == .waiting)
    }

    /// ユニキャストで届いた INF は、マルチキャストが届いている証拠にしない
    @Test func aUnicastAnnouncementDoesNotCount() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.defaults.set(true, forKey: DefaultsKey.listensForAnnouncements)
        let transport = FakeAiryTransport(try FakeAiry())
        let model = try await use(transport, on: bench)

        let announcement = Frame(tid: 1, seoj: .homeAirConditioner(), deoj: .nodeProfile, esv: .inf,
                                 properties: [Property(epc: 0xF1, edt: Self.keep)])
        transport.deliver(Datagram(
            bytes: announcement.encoded(),
            source: IPv4Endpoint(host: FakeAiryTransport.defaultDeviceHost, port: IPv4Endpoint.echonetPort),
            destination: FakeAiryTransport.defaultInterface.address
        ))
        try await until("INF が画面に届かなかった") { model.unit?.channels[1].operation == .keep }
        #expect(model.updateMode() == .waiting)
    }

    /// 224.0.23.0 に join できなければ、そう出す。読み書きは続ける
    @Test func failingToJoinIsReportedAndReadingGoesOn() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.defaults.set(true, forKey: DefaultsKey.listensForAnnouncements)
        bench.joinedInterfaces = 0
        let transport = FakeAiryTransport(try FakeAiry())
        let model = try await use(transport, on: bench)
        #expect(model.updateMode() == .couldNotJoin)
        #expect(model.unit?.power == .on)

        await transport.change(0xF1, to: Self.keep)
        try await until("INF が画面に届かなかった") { model.unit?.channels[1].operation == .keep }
        #expect(model.updateMode() == .couldNotJoin)
    }

    /// 通知が届いていても、定期の読み出しは続ける（室温のように通知されない値があり、通知はいつ届かなくなるか分からない）
    @Test func pollingGoesOnWhileAnnouncementsArrive() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.defaults.set(true, forKey: DefaultsKey.listensForAnnouncements)
        bench.pollInterval = .milliseconds(30)
        let transport = FakeAiryTransport(try FakeAiry())
        let model = try await use(transport, on: bench)
        func gets() async -> Int { await transport.sent.filter { $0.frame.esv == .get }.count }

        model.becameActive()
        await transport.change(0xF1, to: Self.keep)
        try await until("INF が届いたことになっていない") { model.lastAnnouncement != nil }
        let start = await gets()
        try await until("通知が届いた後に読み出さなくなった") { await gets() >= start + 3 }
        model.becameInactive()
    }

    @Test func pollingRunsOnlyWhileActive() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.pollInterval = .milliseconds(30)
        let model = bench.model()
        await model.enterDemo()
        let transport = try #require(bench.demoTransport)
        func gets() async -> Int { await transport.sent.filter { $0.frame.esv == .get }.count }
        let start = await gets()

        model.becameActive()
        try await until("前面にいるのに読み出さなかった") { await gets() >= start + 3 }
        model.becameInactive()
        try await Task.sleep(for: .milliseconds(50))
        let stopped = await gets()
        try await Task.sleep(for: .milliseconds(200))
        #expect(await gets() == stopped)
    }

    /// 読み出しの途中で前面でなくなり、すぐ戻ったときも、戻ったときの読み出しを落とさない
    @Test func comingBackWhileAPollIsStillRunningReadsAgain() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let transport = FakeAiryTransport(try FakeAiry(), latency: .milliseconds(50))
        bench.transport = transport
        let model = bench.model()  // 定期の読み出しは 3600 秒ごと
        model.address = Self.airyAddress
        await model.probe()
        guard case .found(let found) = model.probeOutcome else {
            Issue.record("見つからなかった")
            return
        }
        await model.use(found[0])
        func gets() async -> Int { await transport.sent.filter { $0.frame.esv == .get }.count }
        let start = await gets()

        model.becameActive()
        try await until("読み出しが始まらない") { model.refreshing }
        model.becameInactive()  // コントロールセンターを下ろした
        model.becameActive()  // すぐ戻った
        try await until("戻ったときに読み出さなかった") { await gets() >= start + 2 }
        try await until("読み出しが終わらない") { !model.refreshing }
        model.becameInactive()
    }

    /// ソケットを作れなかった（bind の失敗）ときも、「読み直す」で立ち直る
    @Test func aFailedBindIsTriedAgainByRefresh() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.transport = FakeAiryTransport(try FakeAiry())
        let first = bench.model()
        first.address = Self.airyAddress
        await first.probe()
        guard case .found(let found) = first.probeOutcome else {
            Issue.record("見つからなかった")
            return
        }
        await first.use(found[0])

        // 次の起動。最初の bind だけ失敗する
        bench.transport = FakeAiryTransport(try FakeAiry())
        bench.failingBinds = 1
        let model = bench.model()
        model.becameActive()
        model.becameInactive()
        guard case .other(let message) = model.readProblem else {
            Issue.record("bind の失敗が出ていない: \(String(describing: model.readProblem))")
            return
        }
        // 3610 がふさがっている（EADDRINUSE）ことは、ほかのアプリを終了してほしいという案内で出す
        #expect(message == AppModel.portInUseMessage)
        // 「設定」アプリでは直らないので、「設定を開く」は出さない
        #expect(model.readProblem?.settingsAppMayHelp == false)
        #expect(model.unit == nil)

        await model.refresh()  // 「読み直す」と同じ
        #expect(model.readProblem == nil)
        #expect(model.unit?.power == .on)
    }

    // MARK: - 名前

    @Test func namesAreKeptForEachAiry() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        let model = bench.model()
        await model.enterDemo()
        #expect(model.unitName == AppModel.defaultUnitName)
        #expect(model.channelName(1) == nil)

        model.setUnitName("名前その1")
        model.setChannelName("名前その2 ", for: 1)
        model.setChannelName("   ", for: 2)
        #expect(model.unitName == "名前その1")
        #expect(model.channelName(1) == "名前その2")
        #expect(model.channelName(2) == nil)

        let next = bench.model()
        await next.start()
        #expect(next.unitName == "名前その1")
        #expect(next.channelName(1) == "名前その2")
    }

    @Test func changingTheUnitForgetsItButKeepsTheAddress() async throws {
        let bench = Bench()
        defer { bench.throwAway() }
        bench.transport = FakeAiryTransport(try FakeAiry())
        let model = bench.model()
        model.address = Self.airyAddress
        await model.probe()
        guard case .found(let found) = model.probeOutcome else {
            Issue.record("見つからなかった")
            return
        }
        await model.use(found[0])

        model.changeUnit()
        #expect(!model.showingUnit)
        #expect(model.unit == nil)
        #expect(model.address == Self.airyAddress)
        #expect(bench.model().identity == nil)
    }
}
