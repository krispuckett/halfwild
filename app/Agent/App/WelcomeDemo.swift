import UIKit

#if DEBUG
/// The welcome's launch arguments (FixtureConnectClient): for the simulator, stills and recordings.
@MainActor
enum WelcomeDemo {
    /// The practice connection asked for, one for the whole launch so a second try goes on from the
    /// first; nil without the arguments.
    static let client: FixtureConnectClient? = {
        let defaults = UserDefaults.standard
        let script = defaults.string(forKey: "demoWelcome").flatMap(FixtureConnectClient.Script.init)
        guard script != nil || stage != nil else { return nil }
        return FixtureConnectClient(script: script ?? .happy, hold: stage.flatMap(held))
    }()

    private static let stage = UserDefaults.standard.string(forKey: "demoStage")

    nonisolated private static func held(_ name: String) -> Connecting.Stage? {
        Connecting.Stage.allCases.first { "\($0)" == name }
    }

    static var isOn: Bool { client != nil }

    /// Goes to the stage asked for, or with -demoWelcomeAuto YES through it all without a tap.
    static func run(_ welcome: Welcome) async {
        guard let client else { return }
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        switch stage {
        case "code": welcome.askForCode()
        case "scan": welcome.scan()
        case let stage? where held(stage) != nil: welcome.begin(link(for: client))
        default:
            guard UserDefaults.standard.bool(forKey: "demoWelcomeAuto") else { return }
            await wait(6)
            guard welcome.step == .perch else { return }
            welcome.askForCode()
            await wait(3.2)
            guard welcome.step == .code, welcome.handoff == nil, !welcome.threadReady else { return }
            welcome.begin(link(for: client))
            // What went wrong is read, then tried again.
            while !welcome.sung, welcome.handoff == nil, !Task.isCancelled {
                await wait(0.2)
                guard welcome.pace.troubled else { continue }
                await wait(5)
                welcome.tryAgain()
                if welcome.step == .scan {
                    await wait(2.5)
                    welcome.begin(link(for: client))
                }
            }
        }
    }

    static func link(for client: FixtureConnectClient) -> PairingLink {
        client.script == .older
            ? PairingLink(host: FixtureConnectClient.host, proof: .token(String(repeating: "p", count: 32)))
            : PairingLink(host: client.script == .unreachable ? "192.168.1.20:8443" : FixtureConnectClient.host, proof: FixtureConnectClient.link.proof)
    }
}
#endif

/// The phone's model as Apple numbers it ("iPhone18,2").
enum DeviceModel {
    static var identifier: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
