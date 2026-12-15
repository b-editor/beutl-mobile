import Foundation

/// Made-up desktops and a signed-in account, for screenshots and SwiftUI previews where Beutl Web is
/// out of reach. Launch with `-BeutlFakeData <scenario>`: `approval`, `control-off`, `offline`,
/// `connected` or `signed-out`. Add `-BeutlFakeOpen <project>[/<thread>]` to start on a project's agent screen
/// (and on one of its threads), and `-BeutlFakeTab preview` or `-BeutlFakeTab fullscreen` to start on its preview,
/// or on the preview in full screen. `-BeutlFakeHistoryDelay <ms>` makes each page of thread history arrive that late,
/// as over the relay, and `-BeutlFakePageEvents <n>` holds each page to `n` events, as the desktop's size limit cuts
/// pages of large tool calls inside a turn.
enum FakeData {
    static var scenario: String? { UserDefaults.standard.string(forKey: "BeutlFakeData") }

    /// The project, and optionally the thread, to open at launch.
    /// The tab to open the project on at launch, and whether the preview starts in full screen.
    static var openTab: (mode: ProjectMode, fullScreen: Bool) {
        switch UserDefaults.standard.string(forKey: "BeutlFakeTab") {
        case "preview": (.preview, false)
        case "fullscreen": (.preview, true)
        default: (.agent, false)
        }
    }

    /// The progress to hold the agent ⇄ preview transition at, for screenshots of it (`BeutlFakeProgress`).
    static var frozenProgress: Double? {
        guard scenario != nil, UserDefaults.standard.object(forKey: "BeutlFakeProgress") != nil else { return nil }
        return min(1, max(0, UserDefaults.standard.double(forKey: "BeutlFakeProgress")))
    }

    /// Disclosure rows to open at launch, such as `work/t/0,tool/t/call` (`BeutlFakeExpand`), for screenshots.
    static var expandedRows: Set<String> {
        guard scenario != nil, let value = UserDefaults.standard.string(forKey: "BeutlFakeExpand"), !value.isEmpty
        else { return [] }
        return Set(value.split(separator: ",").map(String.init))
    }

    static var openRoute: (project: String, thread: String?)? {
        guard scenario != nil, let value = UserDefaults.standard.string(forKey: "BeutlFakeOpen"), !value.isEmpty
        else { return nil }
        let parts = value.split(separator: "/", maxSplits: 1).map(String.init)
        return (parts[0], parts.count > 1 ? parts[1] : nil)
    }

    static let studio = "q3J9bW1xN2Rk_8m2Yc0hZsVt4pEa6LwKfR1uXyB5gTo"
    static let laptop = "Z8xT0vC3nM6bQ1wE4rY7uI9oP2aS5dF8gH0jK3lL6zX"
    static let office = "M4nB7vC0xZ3lK6jH9gF2dS5aP8oI1uY4tR7eW0qQ3sD"
    static let phone = "hX2kQ9vLm4Rt7YpWc3Nb8JzS6dFg1AeU5oKiP0yTqZw"

    static let devicesJSON = #"""
    {"devices":[
      {"role":"host","key":"k1","fingerprint":"\#(studio)","name":"Studio Mac","platform":"macOS 26.2","version":"1.3.0","createdAt":"2026-11-02T09:12:44.120Z","lastSeenAt":"2026-12-11T03:58:10.004Z"},
      {"role":"client","key":"k2","fingerprint":"\#(phone)","name":"iPhone","platform":"iOS 26.2","version":"1.0.0","createdAt":"2026-12-10T22:01:00.000Z","lastSeenAt":"2026-12-11T03:59:00.000Z"},
      {"role":"host","key":"k3","fingerprint":"\#(laptop)","name":"ThinkPad X1","platform":"Windows 11","version":"1.3.0","createdAt":"2026-10-20T13:40:02.551Z","lastSeenAt":"2026-12-10T21:17:33.902Z"},
      {"role":"host","key":"k4","fingerprint":"\#(office)","name":"Office Linux","platform":"Ubuntu 24.04","version":"1.2.4","createdAt":"2026-08-01T08:00:00.000Z","lastSeenAt":"2026-11-28T17:05:41.000Z"}
    ]}
    """#

    @MainActor
    static func make() -> (AccountSession, HostDirectory) {
        let store = InMemorySecureStore()
        if scenario != "signed-out" {
            try? ProofKey.create(useSecureEnclave: false).save(to: store)
            try? TokenStore(store: store).save(
                Credentials(accessToken: "fake", refreshToken: "fake", expiresAt: .distantFuture))
        }
        let account = AccountSession(transport: FakeTransport(), store: store)
        let peers = [
            RelayPeer(role: .host, key: "k1", fingerprint: studio, name: "Studio Mac", platform: "macOS 26.2", version: "1.3.0"),
        ]
        let status = FakeRemoteControlStatus(
            onlinePeers: peers, deviceFingerprint: phone, projects: FakeProjectListSource.sample(),
            agent: FakeAgentSource.sample(
                historyDelay: .milliseconds(UserDefaults.standard.integer(forKey: "BeutlFakeHistoryDelay")),
                maxPageEvents: UserDefaults.standard.object(forKey: "BeutlFakePageEvents") == nil
                    ? .max : max(1, UserDefaults.standard.integer(forKey: "BeutlFakePageEvents"))),
            preview: FakePreviewSource.sample())
        switch scenario {
        case "approval": status.states[studio] = .approvalPending
        case "control-off": status.states[studio] = .controlOff
        case "offline": status.onlinePeers = []
        default: break
        }
        let selection = HostSelectionStore(defaults: UserDefaults(suiteName: "BeutlFakeData") ?? .standard)
        selection.remembered = studio
        return (account, HostDirectory(account: account, status: status, selection: selection))
    }

    private struct FakeTransport: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let path = request.url?.path() ?? ""
            let body: String
            switch path {
            case "/api/v3/remote/devices": body = FakeData.devicesJSON
            case "/api/v3/user": body = #"{"id":"u","name":"yuto","displayName":"Yuto"}"#
            default: body = "{}"
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }
    }
}
