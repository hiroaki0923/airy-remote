import AiryKit
import EchonetLiteKit
import FakeAiryCore
import Testing

/// 偽のエアリー（プロセス内）を相手にした、読み出しと操作
struct AiryConnectionTests {
    static func setCs(_ transport: FakeAiryTransport) async -> [Frame] {
        await transport.sent.map(\.frame).filter { $0.esv == .setC }
    }

    static func deviceValue(_ epc: UInt8, _ transport: FakeAiryTransport) async -> [UInt8]? {
        await transport.device()?.objects[FakeAiry.deviceEOJ]?.values[epc]
    }

    // MARK: - 読む

    @Test func pollReadsTheOfficialAppsTwelveInOneGet() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let unit = try await Fixture.connection(transport).poll()
        let sent = await transport.sent.map(\.frame)
        #expect(sent.count == 1)
        #expect(sent[0].esv == .get)
        #expect(sent[0].properties.map(\.epc) == [0x80, 0x88, 0x86, 0xB0, 0xB4, 0xBE, 0xF0, 0xF1, 0xF3, 0xFA, 0xF4, 0xF5])
        #expect(unit.power == .on)
        #expect(unit.mode == .cooling)
        #expect(unit.outdoorTemperature == 29)
        #expect(unit.channels.map(\.operation) == [.off, .on, .off])
        #expect(unit.channels.map(\.roomTemperature) == [28, 28, 23])
        #expect(unit.properties.count == 12)
    }

    @Test func pollLeavesOutWhatTheDeviceCouldNotRead() async throws {
        // 0x86 を値ごと取り除くと、偽のエアリーは Get_SNA で 0x86 だけを PDC 0 にして返す
        var snapshot = Snapshot.sanitized
        snapshot.deviceObject["86"] = nil
        let transport = FakeAiryTransport(try FakeAiry(snapshot: snapshot))
        let unit = try await Fixture.connection(transport).poll()
        #expect(unit.properties[0x86] == nil)
        #expect(unit.properties.count == 11)
        #expect(unit.power == .on)
    }

    @Test func aWholeGetRefusedFallsBackToOnePropertyAtATime() async throws {
        let inner = FakeAiryTransport(try Fixture.fake())
        // 2つ以上をまとめた Get には、何も読めなかったことにして Get_SNA を返す機器
        let transport = InterceptingTransport(inner) { frame, _ in
            guard frame.esv == .get, frame.properties.count > 1 else { return .pass }
            return .reply(.getSNA, frame.properties.map { Property(epc: $0.epc) })
        }
        let unit = try await Fixture.connection(transport).poll()
        #expect(unit.properties.count == 12)
        #expect(await transport.attempts.map(\.properties.count) == [12] + Array(repeating: 1, count: 12))
    }

    /// FA–FE は単発の Get に応答しなかった（docs/airy-protocol.md §7）。1つずつ読むときに無応答の EPC があっても、ほかは読む
    @Test func aSilentPropertyInTheOneByOneFallbackDoesNotLoseTheOthers() async throws {
        let inner = FakeAiryTransport(try Fixture.fake())
        let transport = InterceptingTransport(inner) { frame, _ in
            guard frame.esv == .get else { return .pass }
            if frame.properties.count > 1 {
                return .reply(.getSNA, frame.properties.map { Property(epc: $0.epc) })
            }
            return frame.properties.first?.epc == 0xFA ? .drop : .pass
        }
        let unit = try await Fixture.connection(transport).poll()
        #expect(unit.properties.count == 11)
        #expect(unit.properties[0xFA] == nil)
        #expect(unit.power == .on)
        // FA は送り直して1回、そのあと F4 と F5 も読む
        let asked = await transport.attempts.map { $0.properties.map(\.epc) }
        #expect(asked.suffix(4) == [[0xFA], [0xFA], [0xF4], [0xF5]])
    }

    @Test func aSilentPartOfASplitGetDoesNotLoseTheOthers() async throws {
        let inner = FakeAiryTransport(try Fixture.fake())
        // 5 個ずつに分けた2つ目の Get（0xBE から 0xFA まで）だけが、送り直しても無応答
        let transport = InterceptingTransport(inner) { frame, _ in
            frame.properties.first?.epc == 0xBE ? .drop : .pass
        }
        let unit = try await Fixture.connection(transport, options: .init(maxPropertiesPerGet: 5)).poll()
        #expect(await transport.attempts.map(\.properties.count) == [5, 5, 5, 2])
        #expect(unit.properties.count == 7)
        #expect(unit.properties[0xF1] == nil)
        #expect(unit.power == .on)
    }

    @Test func splitsGetsAtTheConfiguredLimit() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let unit = try await Fixture.connection(transport, options: .init(maxPropertiesPerGet: 5)).poll()
        #expect(await transport.sent.map(\.frame.properties.count) == [5, 5, 2])
        #expect(unit.properties.count == 12)
    }

    @Test func aGetIsSentAgainOnceAfterATimeout() async throws {
        let inner = FakeAiryTransport(try Fixture.fake())
        let transport = InterceptingTransport(inner) { _, index in index == 0 ? .drop : .pass }
        let unit = try await Fixture.connection(transport).poll()
        #expect(unit.power == .on)
        let attempts = await transport.attempts
        #expect(attempts.map(\.esv) == [.get, .get])
        #expect(attempts[0].tid != attempts[1].tid)
    }

    @Test func twoTimeoutsMeanNoResponse() async throws {
        let transport = InterceptingTransport(FakeAiryTransport(try Fixture.fake())) { _, _ in .drop }
        await #expect(throws: AiryError.noResponse) {
            try await Fixture.connection(transport).poll()
        }
        #expect(await transport.attempts.count == 2)
    }

    @Test func takesInAnnouncementsFromItsOwnDevice() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let client = Fixture.client(transport)
        let connection = AiryConnection(identity: Fixture.identity, client: client)
        _ = try await connection.poll()
        // 人感センサーで系統 B が keep になった（機器が自分で 0xF1 を変え、INF を送る）
        await transport.change(0xF1, to: Vectors.keep2025)
        var notifications = client.notifications.makeAsyncIterator()
        let incoming = try #require(await notifications.next())
        let unit = try #require(await connection.update(with: incoming))
        #expect(unit.channels[1].operation == .keep)

        var elsewhere = incoming
        elsewhere.source.host = IPv4Host("192.0.2.2")!
        #expect(await connection.update(with: elsewhere) == nil)
    }

    // MARK: - 系統

    @Test func turningChannelBOffSendsWhatTheOfficialAppSent() async throws {
        let transport = FakeAiryTransport(try Fixture.fake(["F1": Hex.string(Vectors.officialOn)]))
        let unit = try await Fixture.connection(transport).send(.operation(on: false), to: 1)

        // 読み直してから書き、書いてから読み直す
        #expect(await transport.sent.map(\.frame.esv) == [.get, .setC, .get])
        var sent = try #require(await Self.setCs(transport).first).encoded()
        #expect(sent.count == Vectors.officialOffFrame.count)
        sent.replaceSubrange(2..<4, with: Vectors.officialOffFrame[2..<4])  // TID だけは違ってよい
        #expect(sent == Vectors.officialOffFrame)
        #expect(unit.channels[1].operation == .off)
        #expect(await Self.deviceValue(0xF1, transport) == Vectors.officialOff)
    }

    @Test func patchesTheValueReadJustBeforeWriting() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let connection = Fixture.connection(transport)
        let before = try await connection.poll()
        #expect(before.channels[1].operation == .on)
        // 読んだ後で、機器が系統 B を keep にした
        await transport.change(0xF1, to: Vectors.keep2025)

        let unit = try await connection.send(.setpoint(26), to: 0)
        let written = try #require(await Self.setCs(transport).first?.properties.first?.edt)
        #expect(differences(Vectors.keep2025, written) == [1])
        #expect(written[7] == 0x32)  // keep はそのまま送る
        #expect(unit.channels[0].setpoint == 26)
        #expect(unit.channels[1].operation == .keep)
    }

    @Test func commandsDoNotOverwriteEachOther() async throws {
        let transport = FakeAiryTransport(try Fixture.fake(), latency: .milliseconds(5))
        let connection = Fixture.connection(transport)
        async let first = connection.send(.operation(on: true), to: 0)
        async let second = connection.send(.operation(on: true), to: 2)
        _ = try await (first, second)
        var expected = Vectors.received2025
        expected[0] = 0x31
        expected[14] = 0x31
        #expect(await Self.deviceValue(0xF1, transport) == expected)
    }

    // MARK: - おすすめタイマーの時間帯

    /// 読み直した値のうち、変えた宛先の 6 バイトだけが違うものを、1回で書く。公式アプリと同じく、0xF4 と 0xF5 を同じ SetC で送る
    @Test func writingASchedulePatchesTheValuesReadJustBefore() async throws {
        let table = AiryTimerTableTests.received2025
        let transport = FakeAiryTransport(try Fixture.fake(["F4": Hex.string(table), "F5": Hex.string(table)]))
        let connection = Fixture.connection(transport)
        _ = try await connection.poll()
        // 読んだ後で、別のところから系統 A の項目が変わった
        var changed = table
        changed[0] = 0x01
        await transport.change(0xF4, to: changed)

        let b = AiryTimerTarget(channel: 1, mode: .heating), c = AiryTimerTarget(channel: 2, mode: .cooling)
        let heating = AiryTimerSchedule(on: 12..<44), cooling = AiryTimerSchedule(on: 14..<42)
        let unit = try await connection.setTimerSchedules([b: heating, c: cooling])
        let setCs = await Self.setCs(transport)
        #expect(setCs.count == 1)
        #expect(setCs.first?.properties.map(\.epc) == [0xF4, 0xF5])
        let f4 = try #require(setCs.first?.properties.first?.edt), f5 = try #require(setCs.first?.properties.last?.edt)
        #expect(f4.count == 72 && f5.count == 72)
        #expect(Array(f4[36..<42]) == heating.bytes)
        #expect(differences(changed, f4).allSatisfy((36..<42).contains))
        #expect(Array(f5[18..<24]) == cooling.bytes)
        #expect(differences(table, f5).allSatisfy((18..<24).contains))
        #expect(unit.timerTable.schedule(for: b) == heating)
        #expect(unit.timerTable.schedule(for: c) == cooling)
        #expect(unit.timerTable.schedule(for: AiryTimerTarget(channel: 1, mode: .cooling))?.bytes == AiryTimerTableTests.cooling[0])
    }

    /// 系統 A と B だけを変えても、0xF5 は読んだまま一緒に送る
    @Test func theOtherPropertyIsSentBackUnchanged() async throws {
        let table = AiryTimerTableTests.received2025
        var f5 = table
        f5.replaceSubrange(36..<72, with: [UInt8](repeating: 0, count: 36))
        let transport = FakeAiryTransport(try Fixture.fake(["F4": Hex.string(table), "F5": Hex.string(f5)]))
        _ = try await Fixture.connection(transport).setTimerSchedules([AiryTimerTarget(channel: 0, mode: .heating): .allKeep])
        let sent = try #require(await Self.setCs(transport).first)
        #expect(sent.properties.map(\.epc) == [0xF4, 0xF5])
        #expect(sent.properties.last?.edt == f5)
        #expect(await Self.deviceValue(0xF5, transport) == f5)
    }

    @Test func aScheduleThatHasNoPlaceIsNotWritten() async throws {
        let short = Hex.string(Array(AiryTimerTableTests.received2025.prefix(36)))
        let transport = FakeAiryTransport(try Fixture.fake(["F4": short, "F5": short]))
        let connection = Fixture.connection(transport)
        // 0xF4 に系統 B の分が無い
        await #expect(throws: AiryError.malformed(epc: 0xF4)) {
            try await connection.setTimerSchedules([AiryTimerTarget(channel: 1, mode: .heating): .allKeep])
        }
        // 系統は D まで
        await #expect(throws: AiryError.malformed(epc: 0xF4)) {
            try await connection.setTimerSchedules([AiryTimerTarget(channel: 4, mode: .heating): .allKeep])
        }
        #expect(await Self.setCs(transport).isEmpty)
    }

    @Test func refusesASetpointOutOfRangeWithoutSendingAnything() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let connection = Fixture.connection(transport)
        await #expect(throws: AiryError.setpointOutOfRange(31, 16...30)) {
            try await connection.send(.setpoint(31), to: 0)
        }
        await #expect(throws: AiryError.setpointOutOfRange(15, 16...30)) {
            try await connection.send(.setpoint(15), to: 0)
        }
        await #expect(throws: AiryError.unwritableValue) {
            try await connection.send(.fan(.unknown(0x33)), to: 0)
        }
        #expect(await transport.sent.isEmpty)
        _ = try await connection.send(.setpoint(16), to: 0)
        #expect(await Self.deviceValue(0xF1, transport)?[1] == 16)

        // 範囲は設定で変えられる（1つのトランスポートにクライアントは1つなので、別に作る）
        let other = FakeAiryTransport(try Fixture.fake())
        let narrow = Fixture.connection(other, options: .init(setpointRange: 18...28))
        await #expect(throws: AiryError.setpointOutOfRange(17, 18...28)) {
            try await narrow.send(.setpoint(17), to: 0)
        }
        #expect(await other.sent.isEmpty)
    }

    @Test func aChannelThatIsNotShownIsRefusedAfterReading() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        await #expect(throws: AiryError.noSuchChannel(3)) {
            try await Fixture.connection(transport).send(.operation(on: true), to: 3)
        }
        #expect(await Self.setCs(transport).isEmpty)
    }

    @Test func aRejectedWriteNamesTheProperty() async throws {
        // 21 バイトしか受け付けない機器（仮定）。28 バイトの SetC は SetC_SNA で返る
        let transport = FakeAiryTransport(try Fixture.fake(options: FakeAiryOptions(acceptedF1Lengths: [21])))
        await #expect(throws: AiryError.rejected(epcs: [0xF1])) {
            try await Fixture.connection(transport).send(.operation(on: true), to: 0)
        }
        #expect(await transport.sent.map(\.frame.esv) == [.get, .setC])
    }

    @Test func f1CanBeWrittenShorterOnlyWhenConfigured() async throws {
        let transport = FakeAiryTransport(try Fixture.fake(options: FakeAiryOptions(acceptedF1Lengths: [21, 28])))
        let unit = try await Fixture.connection(transport, options: .init(f1WriteLength: 21)).send(.operation(on: true), to: 0)
        #expect(await Self.setCs(transport).first?.properties.first?.edt.count == 21)
        #expect(unit.channels[0].operation == .on)
        #expect(unit.f1?.bytes.count == 28)
    }

    @Test func aSetCIsNeverSentAgain() async throws {
        let inner = FakeAiryTransport(try Fixture.fake())
        let transport = InterceptingTransport(inner) { frame, _ in frame.esv == .setC ? .drop : .pass }
        await #expect(throws: AiryError.noResponse) {
            try await Fixture.connection(transport).send(.operation(on: true), to: 0)
        }
        #expect(await transport.attempts.map(\.esv) == [.get, .setC])
    }

    @Test func aWriteThatCannotBeReadBackIsUnconfirmed() async throws {
        let inner = FakeAiryTransport(try Fixture.fake())
        // 読み直しの Get（3件目と、送り直した4件目）を落とす
        let transport = InterceptingTransport(inner) { _, index in index >= 2 ? .drop : .pass }
        await #expect(throws: AiryError.unconfirmed(epcs: [0xF1])) {
            try await Fixture.connection(transport).send(.operation(on: true), to: 0)
        }
        #expect(await transport.attempts.map(\.esv) == [.get, .setC, .get, .get])
        #expect(await Self.deviceValue(0xF1, inner)?[0] == 0x31)
    }

    /// Set_Res は受け付けたという意味でしかない（docs/airy-protocol.md §7）。読み直しても書いた値でなければ、そう伝える
    @Test func aWriteThatIsAcceptedButNotCarriedOutIsReported() async throws {
        let inner = FakeAiryTransport(try Fixture.fake())
        // SetC には Set_Res を返すが、偽のエアリーには届けない（受け付けたのに実行しない機器）
        let transport = InterceptingTransport(inner) { frame, _ in
            frame.esv == .setC ? .reply(.setRes, frame.properties.map { Property(epc: $0.epc) }) : .pass
        }
        let connection = Fixture.connection(transport, options: .init(recheckDelay: .zero))
        await #expect(throws: AiryError.notApplied(epcs: [0xB0])) {
            try await connection.setMode(.heating)
        }
        #expect(await connection.unit.mode == .cooling)  // 読み直した値は状態に入る
        await #expect(throws: AiryError.notApplied(epcs: [0xF1])) {
            try await connection.send(.operation(on: true), to: 0)
        }
        await #expect(throws: AiryError.notApplied(epcs: [0xF0])) {
            try await connection.setAway(true)
        }
        await #expect(throws: AiryError.notApplied(epcs: [0x80])) {
            try await connection.setPower(false)
        }
        // 書いた後に1回読み、少し待ってもう1回だけ読む。SetC は送り直さない
        #expect(await transport.attempts.prefix(3).map(\.esv) == [.setC, .get, .get])
        #expect(await transport.attempts.filter { $0.esv == .setC }.count == 4)
    }

    @Test func aWriteThatShowsUpOnlyAfterAMomentIsNotReported() async throws {
        let inner = FakeAiryTransport(try Fixture.fake())
        let transport = InterceptingTransport(inner) { frame, _ in
            frame.esv == .setC ? .reply(.setRes, frame.properties.map { Property(epc: $0.epc) }) : .pass
        }
        let connection = Fixture.connection(transport, options: .init(recheckDelay: .milliseconds(300)))
        async let written = connection.setMode(.heating)
        // 1回目の読み直しに機器が答えた後で、機器が書き込みを反映した（SetC は偽のエアリーに届けていないので、届いた1件目が読み直し）
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await inner.sent.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        await inner.change(0xB0, to: [0x43])
        #expect(try await written.mode == .heating)
        #expect(await transport.attempts.map(\.esv) == [.setC, .get, .get])
    }

    /// 人感センサーとおすすめタイマーで、機器は ON の系統を自分で keep にする。ON と書いて keep と読めても、反映されたとみなす
    @Test func aChannelTurnedOnThatTheDeviceKeepsCountsAsOn() async throws {
        let inner = FakeAiryTransport(try Fixture.fake(["F1": Hex.string(Vectors.keep2025)]))
        let transport = InterceptingTransport(inner) { frame, _ in
            frame.esv == .setC ? .reply(.setRes, frame.properties.map { Property(epc: $0.epc) }) : .pass
        }
        let unit = try await Fixture.connection(transport, options: .init(recheckDelay: .zero)).send(.operation(on: true), to: 1)
        #expect(unit.channels[1].operation == .keep)
        #expect(await transport.attempts.map(\.esv) == [.get, .setC, .get])
    }

    // MARK: - 全系統

    @Test func dehumidifyWritesModeAndHumidityInOneSetC() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let unit = try await Fixture.connection(transport).setMode(.dehumidify(.strong))
        let setCs = await Self.setCs(transport)
        #expect(setCs.count == 1)
        #expect(setCs[0].properties == [Property(epc: 0xB0, edt: [0x44]), Property(epc: 0xB4, edt: [0x32])])
        #expect(unit.mode == .dehumidify)
        #expect(unit.dehumidifyStrength == .strong)
        #expect(unit.modeSetting == .dehumidify(.strong))
        #expect(await transport.sent.last?.frame.properties.map(\.epc) == [0xB0, 0xB4])
    }

    @Test(arguments: [(AiryModeSetting.heating, UInt8(0x43)), (.cooling, 0x42)])
    func heatingAndCoolingWriteOnlyTheMode(_ setting: AiryModeSetting, _ byte: UInt8) async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let unit = try await Fixture.connection(transport).setMode(setting)
        #expect(await Self.setCs(transport).map(\.properties) == [[Property(epc: 0xB0, edt: [byte])]])
        #expect(unit.modeSetting == setting)
    }

    @Test func anUnknownDehumidifyStrengthIsNotWritten() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        await #expect(throws: AiryError.unwritableValue) {
            try await Fixture.connection(transport).setMode(.dehumidify(.other(0x37)))
        }
        #expect(await transport.sent.isEmpty)
    }

    @Test func powerUsesTheReversePolarity() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let connection = Fixture.connection(transport)
        let off = try await connection.setPower(false)
        #expect(off.power == .off)
        let on = try await connection.setPower(true)
        #expect(on.power == .on)
        #expect(await Self.setCs(transport).map(\.properties) == [
            [Property(epc: 0x80, edt: [0x31])], [Property(epc: 0x80, edt: [0x30])],
        ])
        // 系統を戻すオプションが無ければ、0xF1 は読みも書きもしない
        #expect(await transport.sent.allSatisfy { $0.frame.properties.map(\.epc) == [0x80] })
    }

    @Test func powerOnCanPutChannelsThatWereOffBack() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let connection = Fixture.connection(transport, options: .init(restoresChannelsAfterPowerOn: true, restoreDelay: .zero))
        _ = try await connection.setPower(false)
        #expect(await Self.deviceValue(0xF1, transport).map { [$0[0], $0[7], $0[14]] } == [0x30, 0x30, 0x30])
        // 主電源を入れると、エアリー（偽のエアリーも）は止めてあった系統 A も動かす。
        // 冷房なので、ベースの系統 C は動かさない
        let unit = try await connection.setPower(true)
        #expect(unit.channels.map(\.operation) == [.off, .on, .off])
        #expect(await Self.deviceValue(0xF1, transport) == Vectors.received2025)
        #expect(await Self.setCs(transport).map(\.properties) == [
            [Property(epc: 0x80, edt: [0x31])],
            [Property(epc: 0x80, edt: [0x30])],
            [Property(epc: 0xF1, edt: Vectors.received2025)],
        ])
    }

    @Test func powerOnPutsBackOnlyWhatWasOffAndIsNowOn() async throws {
        // 10:00 は、系統 B のおすすめタイマー（冷房の一日中型）ではキープの時刻
        let transport = FakeAiryTransport(try Fixture.fake(["F1": Hex.string(Vectors.keep2025), "97": "0A00"]))
        let connection = Fixture.connection(transport, options: .init(restoresChannelsAfterPowerOn: true, restoreDelay: .zero))
        _ = try await connection.setPower(false)
        // 入れると、系統 A は on に、系統 B はおすすめタイマーで keep になる
        var afterPowerOn = Vectors.keep2025
        afterPowerOn[0] = 0x31

        _ = try await connection.setPower(true)
        let written = try #require(await Self.setCs(transport).last?.properties.first?.edt)
        #expect(written == Vectors.keep2025)  // keep（0x32）は変えず、書きもしない
        #expect(differences(afterPowerOn, written) == [0])
    }

    static var allOn: [UInt8] {
        var bytes = Vectors.received2025
        bytes[0] = 0x31
        bytes[14] = 0x31
        return bytes
    }

    /// 壁のリモコンで主電源を入れて切った後は、その間に利用者が系統を変えたかもしれない。アプリで切ったときの控えでは戻さない
    @Test func powerTurnedOnElsewhereForgetsWhatWasNoted() async throws {
        let transport = FakeAiryTransport(try Fixture.fake(["B0": "43"]))  // 暖房（ベースの系統 C も動く）
        let connection = Fixture.connection(transport, options: .init(restoresChannelsAfterPowerOn: true, restoreDelay: .zero))
        _ = try await connection.setPower(false)  // 控え: A off、B on、C off
        // 壁のリモコンで主電源を入れ（全系統 ON に戻る）、利用者は A と C を ON のまま使い、壁のリモコンで切った
        await transport.change(0x80, to: [0x30])
        await transport.change(0xF1, to: Self.allOn)
        _ = try await connection.poll()
        await transport.change(0x80, to: [0x31])
        _ = try await connection.poll()

        _ = try await connection.setPower(true)
        #expect(await Self.setCs(transport).map(\.properties) == [
            [Property(epc: 0x80, edt: [0x31])], [Property(epc: 0x80, edt: [0x30])],
        ])
        #expect(await Self.deviceValue(0xF1, transport) == Self.allOn)
    }

    @Test func anAnnouncementThatThePowerIsOnForgetsWhatWasNoted() async throws {
        let transport = FakeAiryTransport(try Fixture.fake(["B0": "43"]))  // 暖房（ベースの系統 C も動く）
        let connection = Fixture.connection(transport, options: .init(restoresChannelsAfterPowerOn: true, restoreDelay: .zero))
        _ = try await connection.setPower(false)
        // 壁のリモコンで入れて（0x80 は状変アナウンスの対象）、系統を変え、また切った
        func announcement(_ epc: UInt8, _ edt: [UInt8]) -> IncomingFrame {
            IncomingFrame(
                frame: Frame(tid: 1, seoj: Fixture.identity.eoj, deoj: .nodeProfile, esv: .inf, properties: [Property(epc: epc, edt: edt)]),
                source: IPv4Endpoint(host: Fixture.airyHost, port: IPv4Endpoint.echonetPort), destination: nil
            )
        }
        await transport.change(0x80, to: [0x30])
        #expect(await connection.update(with: announcement(0x80, [0x30]))?.power == .on)
        await transport.change(0xF1, to: Self.allOn)
        await transport.change(0x80, to: [0x31])
        #expect(await connection.update(with: announcement(0x80, [0x31]))?.power == .off)

        _ = try await connection.setPower(true)
        #expect(await Self.setCs(transport).count == 2)  // 系統を戻す SetC は無い
        #expect(await Self.deviceValue(0xF1, transport) == Self.allOn)
    }

    @Test func aRefusedPowerOffNotesNothing() async throws {
        let inner = FakeAiryTransport(try Fixture.fake())
        let transport = InterceptingTransport(inner) { frame, _ in
            frame.esv == .setC && frame.properties.first?.edt == [0x31] ? .reply(.setCSNA, frame.properties) : .pass
        }
        let connection = Fixture.connection(transport, options: .init(restoresChannelsAfterPowerOn: true, restoreDelay: .zero))
        await #expect(throws: AiryError.rejected(epcs: [0x80])) {
            try await connection.setPower(false)
        }
        // 主電源は入ったまま。利用者が A と C を入れてから、アプリで主電源を入れる（もう入っている）
        await inner.change(0xF1, to: Self.allOn)
        _ = try await connection.setPower(true)
        #expect(await transport.attempts.filter { $0.esv == .setC }.map(\.properties) == [
            [Property(epc: 0x80, edt: [0x31])], [Property(epc: 0x80, edt: [0x30])],
        ])
        #expect(await Self.deviceValue(0xF1, inner) == Self.allOn)
    }

    @Test func powerOnWhileAlreadyOnPutsNothingBack() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let connection = Fixture.connection(transport, options: .init(restoresChannelsAfterPowerOn: true, restoreDelay: .zero))
        _ = try await connection.setPower(false)
        _ = try await connection.setPower(true)  // 1回目は控えを使って、動き出した系統 A を止め直す
        #expect(await Self.setCs(transport).filter { $0.properties.first?.epc == 0xF1 }.map(\.properties.first?.edt) == [Vectors.received2025])
        await transport.change(0xF1, to: Self.allOn)
        _ = try await connection.setPower(true)  // 控えはもう無い
        #expect(await Self.setCs(transport).filter { $0.properties.first?.epc == 0xF1 }.count == 1)
        #expect(await Self.deviceValue(0xF1, transport) == Self.allOn)
    }

    @Test func optionsCanBeChangedWithoutMakingAnotherConnection() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let connection = Fixture.connection(transport)
        await connection.setOptions(.init(setpointRange: 18...28))
        await #expect(throws: AiryError.setpointOutOfRange(17, 18...28)) {
            try await connection.send(.setpoint(17), to: 0)
        }
        #expect(await transport.sent.isEmpty)
        #expect(await connection.options.setpointRange == 18...28)
    }

    @Test func awayChangesOnlyTheSecondByteOfF0() async throws {
        let transport = FakeAiryTransport(try Fixture.fake())
        let connection = Fixture.connection(transport)
        let on = try await connection.setAway(true)
        #expect(await Self.setCs(transport).first?.properties == [Property(epc: 0xF0, edt: [0x30, 0x31, 0x30, 0x30])])
        #expect(on.away == .on)
        #expect(await transport.sent.map(\.frame.esv) == [.get, .setC, .get])

        // ほかのフラグは読んだまま送る（実機で見た値ではない）
        await transport.change(0xF0, to: [0x31, 0x31, 0x30, 0x31])
        let off = try await connection.setAway(false)
        #expect(await Self.setCs(transport).last?.properties == [Property(epc: 0xF0, edt: [0x31, 0x30, 0x30, 0x31])])
        #expect(off.away == .off)
    }

    // MARK: - 人感連動

    @Test func theMotionSensorSettingChangesOnlyOneByteOfF3() async throws {
        let transport = FakeAiryTransport(try Fixture.fake(["F3": Hex.string(AiryF3Tests.bytes)]))
        let connection = Fixture.connection(transport)
        let off = try await connection.setMotionSensor(false, of: 1)
        #expect(off.motionSensor(of: 1) == .off)
        #expect(await transport.sent.map(\.frame.esv) == [.get, .setC, .get])
        // 0xF3 だけを、読んだ長さのまま送る。意味の分かっていないバイトは読んだまま
        let written = try #require(await Self.setCs(transport).first?.properties)
        #expect(written.map(\.epc) == [0xF3])
        #expect(differences(AiryF3Tests.bytes, written[0].edt) == [28])

        let on = try await connection.setMotionSensor(true, of: 1)
        #expect(on.motionSensor(of: 1) == .on)
        #expect(await Self.deviceValue(0xF3, transport) == AiryF3Tests.bytes)
    }

    @Test func theMotionSensorSettingIsNotWrittenWhereF3HasNoPlaceForIt() async throws {
        // 0xF3 が短い機器と、系統の番号が範囲の外のとき。何も書かない
        let transport = FakeAiryTransport(try Fixture.fake(["F3": Hex.string(Array(AiryF3Tests.bytes.prefix(28)))]))
        let connection = Fixture.connection(transport)
        await #expect(throws: AiryError.malformed(epc: 0xF3)) {
            try await connection.setMotionSensor(true, of: 1)
        }
        await #expect(throws: AiryError.malformed(epc: 0xF3)) {
            try await connection.setMotionSensor(true, of: 4)
        }
        #expect(await Self.setCs(transport).isEmpty)
    }
}
