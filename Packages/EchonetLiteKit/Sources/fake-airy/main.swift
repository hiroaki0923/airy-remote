// UDP で応答する偽のエアリー。シミュレータのアプリなどを相手に、受け取ったフレームをすべてログに残す。
// 使い方は `fake-airy --help`。アプリと同じホストでは動かさない（CLAUDE.md「構成」）。

import Dispatch
import EchonetLiteKit
import FakeAiryCore
import Foundation
#if canImport(SwiftGlibc)
// glibc の stdout は、Swift 6 から見ると並行性の検査を通らない可変のグローバル変数。下の setvbuf で1回触るだけなので、検査を緩める。
// stdout を宣言しているのは Glibc が再エクスポートしている clang モジュール SwiftGlibc なので、`@preconcurrency import Glibc` では効かない
@preconcurrency import SwiftGlibc
#endif

let usage = """
    使い方: fake-airy [オプション]

      --interface <名前>       使うインターフェース（例 bridge100、Linux なら enp0s1 など）。マルチキャストに join し、INF もここから送る。
                               ほかのインターフェースから届いたものには応答しない。
                               省略すると、マルチキャストへの join も送信（0x97 の INF、状変の INF、INF_REQ への INF）もしない
      --snapshot <パス>        返す値の JSON（既定: 実機の値のうち状態を表すものだけを残した既定値）。
                               実機の値には製造番号が入っているので、--interface と一緒にしか使えない
      --port <番号>            bind するポート（既定 3610）
      --reply-to-source-port   応答を要求の送信元ポートに返す（既定は規格どおり 3610。同じホストで試すとき用）
      --ignore-multicast       マルチキャストで届いた要求を無視する（2025 年の家の再現）
      --ignore-broadcast       ブロードキャストで届いた要求を無視する
      --f1-lengths <n,n,...>   0xF1 の SetC で受け付ける長さ（既定: いまの値と同じ長さだけ）
      --no-clock               約 1 分ごとの 0x97（現在時刻）の INF を送らない
      --base <A|B|C|D|none>    ベースの系統（冷房にすると止まる）を変える。0xF2 の系統の種類を書き換える（既定は値のまま。伏せた既定値では C）
      --no-reactions           書かれた値を持つだけにする（既定は実機と同じように、主電源、運転モード、おでかけ、
                               おすすめタイマーの時間帯と日本時間の時刻に合わせて、系統の運転状態を自分で変える）
      --announce-writes        書き込まれて変わった EPC の INF も送る（実機は送らない）
      --only-from <IP,IP,...>  この送信元からの要求にだけ応答し、マルチキャスト（INF）は一切送らない。none なら誰にも応答しない（聞くだけ）。
                               本物のエアリーや HEMS のいる LAN で、決まった相手にだけ偽物を見せるとき用
      --log <パス>             ログをファイルにも追記する（local/ の下に置く）
      --list-interfaces        IPv4 のインターフェースの一覧を出して終わる
      --help                   これを出して終わる
    """

struct Arguments {
    var interface: String?
    var snapshotPath: String?
    /// --base で変えるベースの系統。付けなければ nil（値のまま）、none なら `.some(nil)`
    var base: Int??
    var port = IPv4Endpoint.echonetPort
    var options = FakeAiryOptions()
    var clock = true
    var logPath: String?
    var listInterfaces = false
    /// nil なら誰にでも応答する
    var onlyFrom: Set<IPv4Host>?
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("fake-airy: \(message)\n".utf8))
    exit(64)
}

func parseArguments(_ arguments: [String]) -> Arguments {
    var parsed = Arguments()
    var remaining = arguments[...]
    func value(for option: String) -> String {
        guard let value = remaining.popFirst() else { fail("\(option) に値が要る") }
        return value
    }
    while let argument = remaining.popFirst() {
        switch argument {
        case "--interface": parsed.interface = value(for: argument)
        case "--snapshot": parsed.snapshotPath = value(for: argument)
        case "--port":
            guard let port = UInt16(value(for: argument)) else { fail("--port は 0–65535") }
            parsed.port = port
        case "--reply-to-source-port": parsed.options.replyToSourcePort = true
        case "--ignore-multicast": parsed.options.ignoreMulticastRequests = true
        case "--ignore-broadcast": parsed.options.ignoreBroadcastRequests = true
        case "--f1-lengths":
            let lengths = value(for: argument).split(separator: ",").compactMap { Int($0) }
            guard !lengths.isEmpty else { fail("--f1-lengths は 21,28 のように書く") }
            parsed.options.acceptedF1Lengths = Set(lengths)
        case "--no-clock": parsed.clock = false
        case "--base":
            let name = value(for: argument)
            if name == "none" {
                parsed.base = .some(nil)
            } else if let index = ["A", "B", "C", "D"].firstIndex(of: name.uppercased()) {
                parsed.base = .some(index)
            } else {
                fail("--base は A、B、C、D、none のどれか")
            }
        case "--no-reactions": parsed.options.reacts = false
        case "--announce-writes": parsed.options.announcesWrites = true
        case "--only-from":
            let list = value(for: argument)
            if list == "none" {
                parsed.onlyFrom = []
            } else {
                let hosts = list.split(separator: ",").map { IPv4Host(String($0)) }
                guard !hosts.isEmpty, !hosts.contains(nil) else { fail("--only-from は 192.0.2.10,192.0.2.11 のように書く（誰にも応答しないなら none）") }
                parsed.onlyFrom = Set(hosts.compactMap { $0 })
            }
        case "--log": parsed.logPath = value(for: argument)
        case "--list-interfaces": parsed.listInterfaces = true
        case "--help", "-h":
            print(usage)
            exit(0)
        default: fail("知らないオプション: \(argument)\n\n\(usage)")
        }
    }
    if parsed.snapshotPath != nil && parsed.interface == nil {
        fail("--snapshot は --interface と一緒に使う（実機の製造番号を、すべてのインターフェースに出さないため）")
    }
    return parsed
}

/// 標準出力と、指定があればファイルに、時刻（時差つき）を付けて1行ずつ書く
final class Logger: @unchecked Sendable {
    private let file: FileHandle?
    private let lock = NSLock()

    init(path: String?) {
        guard let path else {
            file = nil
            return
        }
        if !FileManager.default.fileExists(atPath: path) {
            _ = FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { fail("ログを開けない: \(path)") }
        handle.seekToEndOfFile()
        file = handle
    }

    func log(_ message: String) {
        let timestamp = Date.now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current))
        let line = "\(timestamp) \(message)"
        lock.withLock {
            print(line)
            file?.write(Data((line + "\n").utf8))
        }
    }
}

/// ソケット、偽のエアリー、時計の INF を1本のキューの上で回す
final class Server: @unchecked Sendable {
    private let queue = DispatchQueue(label: "fake-airy")
    private let socket: UDPSocket
    private let logger: Logger
    private let interface: IPv4Interface?
    private var fake: FakeAiry
    private var clockTimer: DispatchSourceTimer?
    private let onlyFrom: Set<IPv4Host>?

    init(arguments: Arguments, fake: FakeAiry, logger: Logger) throws {
        self.fake = fake
        self.logger = logger
        onlyFrom = arguments.onlyFrom
        if let name = arguments.interface {
            guard let interface = NetworkInterface.ipv4Interface(named: name), interface.index != 0 else {
                fail("インターフェース \(name) に IPv4 アドレスが無い（--list-interfaces で確かめる）")
            }
            self.interface = interface
        } else {
            interface = nil
        }
        // SO_REUSEPORT を付けない。付けると、2つ目の fake-airy やほかのツールが同じポートを黙って分け合い、ユニキャストが片方にしか届かない
        do throws(SocketError) {
            socket = try UDPSocket(port: arguments.port, reusePort: false)
        } catch where error.code == EADDRINUSE {
#if canImport(Darwin)
            let finder = "lsof -nP -iUDP:\(arguments.port)"
#else
            let finder = "ss -uanp 'sport = :\(arguments.port)'"
#endif
            fail("\(error)\nUDP \(arguments.port) をほかのプロセスが使っている。別の fake-airy や ECHONET Lite のツール（echonetlite2mqtt など）を `\(finder)` で探す")
        }
        if let interface {
            try socket.joinMulticastGroup(interface: interface.address)
            try socket.setMulticastInterface(interface.address)
            try socket.setMulticastLoopback(false)
        }
    }

    func start(clock: Bool) {
        socket.startReceiving(on: queue) { [self] datagram in
            receive(datagram)
        }
        queue.async { [self] in
            transmit(fake.instanceListAnnouncement())
            if clock && interface != nil {
                startClock()
            }
        }
    }

    private func receive(_ datagram: Datagram) {
        if let interface, let index = datagram.interfaceIndex, index != interface.index {
            logger.log("← \(datagram.source) ほかのインターフェース（番号 \(index)）から届いたので無視する")
            return
        }
        let broadcasts = Set([interface?.broadcast].compactMap { $0 })
        let arrival = datagram.arrival(broadcastAddresses: broadcasts)
        let header = "← \(datagram.source) → \(datagram.destination.map { "\($0)" } ?? "?") (\(arrival))"
        let frame: Frame
        do {
            frame = try Frame(decoding: datagram.bytes)
        } catch {
            logger.log("\(header) 読めないフレーム \(error): \(Hex.string(datagram.bytes, separator: " "))")
            return
        }
        logger.log("\(header) \(frame) | \(Hex.string(datagram.bytes, separator: " "))")
        if let onlyFrom, !onlyFrom.contains(datagram.source.host) {
            logger.log("  （--only-from に無い送信元なので応答しない）")
            return
        }
        if frame.esv.isRequest && fake.options.ignores(arrival) {
            logger.log("  （--ignore-\(arrival) のため応答しない）")
            return
        }
        let outgoings = fake.handle(frame, from: datagram.source, arrival: arrival)
        guard !outgoings.isEmpty else { return }
        if arrival.isGroup {
            // 一斉同報の要求には、少し間をおいて応答する（ガイドライン §2.4.1）。
            // 間は要求1つにつき1回だけ選び、handle が返した順（Set_Res のあとに INF）を崩さない
            queue.asyncAfter(deadline: .now() + .milliseconds(Int.random(in: 20...200))) { [self] in
                outgoings.forEach(transmit)
            }
        } else {
            outgoings.forEach(transmit)
        }
    }

    private func transmit(_ outgoing: Outgoing) {
        let bytes = outgoing.frame.encoded()
        let endpoint: IPv4Endpoint
        switch outgoing.destination {
        case .unicast(let target):
            endpoint = target
        case .multicast:
            // --interface が無ければ、マルチキャストは送らない。どの LAN に出るか決まらないので、本物のエアリーの隣に偽物を出しかねない
            guard interface != nil else {
                logger.log("→ \(outgoing.destination) （--interface が無いので送らない） \(outgoing.frame)")
                return
            }
            // 決まった相手にだけ見せるときは、ほかの機器（HEMS など）に偽物を知らせない
            guard onlyFrom == nil else {
                logger.log("→ \(outgoing.destination) （--only-from のため送らない） \(outgoing.frame)")
                return
            }
            endpoint = IPv4Endpoint(host: .echonetMulticast, port: IPv4Endpoint.echonetPort)
        }
        do {
            try socket.send(bytes, to: endpoint)
            logger.log("→ \(endpoint) \(outgoing.frame) | \(Hex.string(bytes, separator: " "))")
        } catch {
            logger.log("→ \(endpoint) 送れない \(error)")
        }
    }

    private func startClock() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let secondsIntoMinute = Date.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
        timer.schedule(deadline: .now() + (60 - secondsIntoMinute), repeating: 60)
        // 実機は日本にあるので、日本時間を送る
        var japan = Calendar(identifier: .gregorian)
        japan.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        timer.setEventHandler { [self] in
            let components = japan.dateComponents([.hour, .minute], from: .now)
            for outgoing in fake.tick(hour: components.hour ?? 0, minute: components.minute ?? 0) { transmit(outgoing) }
        }
        timer.resume()
        clockTimer = timer
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = parseArguments(Array(CommandLine.arguments.dropFirst()))

if arguments.listInterfaces {
    for interface in NetworkInterface.ipv4Interfaces() {
        let broadcast = interface.broadcast.map { "\tbroadcast \($0)" } ?? ""
        print("\(interface.name)\t\(interface.address)\(broadcast)")
    }
    exit(0)
}

let snapshot: Snapshot
do {
    let read = try arguments.snapshotPath.map { try Snapshot(contentsOf: URL(fileURLWithPath: $0)) } ?? .sanitized
    snapshot = arguments.base.map { read.settingBase($0) } ?? read
} catch {
    fail("スナップショットを読めない: \(error)")
}

let logger = Logger(path: arguments.logPath)
do {
    var fake = try FakeAiry(snapshot: snapshot, options: arguments.options)
    // おすすめタイマーは日本時間で動かす（実機は日本にある）
    fake.timeOfDay = {
        var japan = Calendar(identifier: .gregorian)
        japan.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        let now = japan.dateComponents([.hour, .minute], from: .now)
        return (now.hour ?? 0, now.minute ?? 0)
    }
    let server = try Server(arguments: arguments, fake: fake, logger: logger)
    logger.log("fake-airy: UDP \(arguments.port) で待ち受け。インターフェース \(arguments.interface ?? "（指定なし。マルチキャストは使わない）")")
    logger.log("値: \(snapshot.source ?? arguments.snapshotPath ?? "?")。オプション: \(arguments.options)")
    server.start(clock: arguments.clock)
    withExtendedLifetime(server) {
        dispatchMain()
    }
} catch {
    fail("\(error)")
}
