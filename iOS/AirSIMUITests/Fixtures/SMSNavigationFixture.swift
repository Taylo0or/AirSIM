#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Simulator-only UI-test data. Never compiled into device or Release binaries.
/// Uses temporary history and process-local preference overrides, not paired data.
@MainActor
struct SMSNavigationFixture {
    let model: AppModel
    let updates: AppUpdateController
    let defaults: UserDefaults

    private static let previewStartedAt = Date()

    static var previewCall: CallRecord? {
        guard let phase = ProcessInfo.processInfo.environment["AIRSIM_UI_CALL"],
              ["incoming", "active"].contains(phase) else { return nil }
        return CallRecord(id: "layout-preview", index: 0, direction: "incoming", state: phase,
            number: ProcessInfo.processInfo.environment["AIRSIM_UI_REGION_NUMBER"] ?? (ProcessInfo.processInfo.environment["AIRSIM_UI_REGION"] == "1" ? "+86 138 0013 8000" : "+86 138 0000 0000"),
            startedAt: previewStartedAt, updatedAt: previewStartedAt, endedAt: nil, missed: false,
            slotIndex: ProcessInfo.processInfo.environment["AIRSIM_UI_REGION"] == "1" ? 1 : nil)
    }

    static func fromLaunchEnvironment() -> Self? {
        guard ProcessInfo.processInfo.environment["AIRSIM_UI_FIXTURE"] == "sms-navigation" else { return nil }
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        // The unit-test host also uses this inert root view. Its routing tests
        // must be able to write preferences; reserve UI overrides for UI runners.
        if NSClassFromString("XCTestCase") == nil {
            arguments[ConnectionModePreference.key] = AirSIMConnectionMode.bluetooth.rawValue
            arguments[CloudSignalingPreference.key] = false
            // Since v0.9.8.27 saved paired devices stay listed while offline. Each UI fixture
            // starts with none, so a device another fixture launch saved cannot leak in.
            // Heard voicemails persist the same way; without the reset the fixture voicemail
            // stays "heard" after any earlier 全部标为已读 on this simulator.
            for key in ["airsim.paired-android-devices.v1", "airsim.forgotten-android-devices.v1",
                        "airsim.warm.heard-voicemails"] {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_SMS_SIM"] == "1" {
            let agentID = "sms-sim-fixture"
            arguments[AndroidAgentBindingPreference.key] = agentID
            let slots = try! JSONDecoder().decode([AndroidSIMSlot].self, from: Data("""
            [{"id":"fixture-1","label":"SIM 1","slot_index":0},
             {"id":"fixture-2","label":"SIM 2","slot_index":1,"is_default_sms":true}]
            """.utf8))
            SMSSIMPreference.forget(agentID: agentID)
            SMSSIMPreference.remember(agentID: agentID, slots: slots)
        }
        let withLines = ProcessInfo.processInfo.environment["AIRSIM_UI_LINES"] == "1"
        if withLines, NSClassFromString("XCTestCase") == nil {
            // Shell screenshots with a realistic roster: 家中 K40 (one SIM) + voip.ms (two DIDs), all online.
            // The cloud status comes from `linesStatus` below; nothing reaches a Relay.
            arguments[ConnectionModePreference.key] = AirSIMConnectionMode.cloud.rawValue
            arguments[AndroidAgentBindingPreference.key] = "k40-fixture"
        }
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let defaults = UserDefaults(suiteName: "AirSIM.UITest.\(UUID().uuidString)")!
        defaults.set(true, forKey: "airsim.first-connection-complete")
        defaults.set(PhoneTab.messages.rawValue, forKey: "airsim.selected-tab")
        let history = LocalHistoryStore(directoryURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("AirSIM-UI-\(UUID().uuidString)", isDirectory: true))
        let content = ProcessInfo.processInfo.environment["AIRSIM_UI_CODE_SMS"] == "1"
            ? "【AirSIM测试】验证码：123456，5分钟内有效。请勿泄露。" : "test message"
        if ProcessInfo.processInfo.environment["AIRSIM_STORE_SCREENSHOTS"] != "1" {
            history.saveMessages([SMSMessage(sender: "sms-navigation-fixture", content: content,
                code: nil, timestamp: Date(timeIntervalSince1970: 1_790_000_000), deliveryID: "navigation-fixture")])
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_MESSAGES_DESIGN"] == "1" {
            let samples = [
                "【天气提醒】未来三天可能出现强降雨，请留意当地天气预警，出行注意安全。如需了解更多信息，请访问 https://example.com/weather 。",
                "【账单提醒】本月账单已生成。套餐、通话及短信明细可通过服务页面查询。客服电话 10010。",
                "【安全提示】请保护个人信息，不向陌生人提供短信验证码。遇到可疑链接，请先通过官方渠道核实。",
                "【服务通知】您的业务已办理成功。您可以在服务页面查看办理进度和详细说明，感谢使用。"
            ]
            let edgeSamples = ProcessInfo.processInfo.environment["AIRSIM_UI_SMS_EDGES"] == "1"
                ? (0..<16).map { samples[$0 % samples.count] + samples[($0 + 1) % samples.count] }
                : samples
            history.saveMessages(edgeSamples.enumerated().map { index, text in
                SMSMessage(sender: "10010", content: text, code: nil,
                           timestamp: Date(timeIntervalSince1970: 1_790_000_000 + Double(index) * 86400))
            })
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_SEARCH"] == "1" {
            history.saveMessages([
                SMSMessage(sender: "2025550100", content: "pickup-token 123456", code: nil, timestamp: Date(timeIntervalSince1970: 100)),
                SMSMessage(sender: "2025550100", content: "latest-only", code: nil, timestamp: Date(timeIntervalSince1970: 200)),
                SMSMessage(sender: "3035550123", content: "travel-plan", code: nil, timestamp: Date(timeIntervalSince1970: 300))])
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_WARM"] == "1" {
            // 暖橙 shell screenshots: voip.ms-style lines, an MMS, a voicemail and line-tagged calls.
            let agent = "voipms-fixture", now = Date()
            SIMLineDisplay.update(agentID: agent, slots: try! JSONDecoder().decode([AndroidSIMSlot].self, from: Data("""
            [{"id":"voipms:2365550777","label":"voip.ms","number":"+12365550777","slot_index":0},
             {"id":"voipms:6725550111","label":"voip.ms","number":"+16725550111","slot_index":1}]
            """.utf8)))
            history.saveMessages([
                SMSMessage(sender: "22922", content: "Best Buy: Your verification code is 640970. It's valid for 5 minutes.",
                           code: "640970", timestamp: now.addingTimeInterval(-3_600), deliveryID: "warm-1",
                           sourceAgentID: agent, simSlot: "SIM 1"),
                SMSMessage(sender: "+17785550591", content: "语音留言 0:12", code: nil, timestamp: now.addingTimeInterval(-7_200),
                           deliveryID: "warm-vm", sourceAgentID: agent, simSlot: "SIM 2",
                           attachments: [SMSAttachment(kind: .audio, url: "https://relay.example/voipms/media/s/vm.wav", mime: "audio/wav", duration: 12)]),
                SMSMessage(sender: "10086", content: "尊敬的客户，您本月套餐剩余流量 12.3GB。", code: nil,
                           timestamp: now.addingTimeInterval(-10_800), deliveryID: "warm-10086", sourceAgentID: agent, simSlot: "SIM 1"),
                SMSMessage(sender: "95588", content: "您尾号 0000 的工行账户 11月20日 收入 100.00 元。", code: nil,
                           timestamp: now.addingTimeInterval(-14_400), deliveryID: "warm-95588", sourceAgentID: agent, simSlot: "SIM 1"),
                SMSMessage(sender: "+16045550100", content: "[图片]", code: nil, timestamp: now.addingTimeInterval(-90_000),
                           deliveryID: "warm-mms", sourceAgentID: agent, simSlot: "SIM 2",
                           attachments: [SMSAttachment(kind: .image, url: "https://relay.example/voipms/media/s/a.jpg", mime: "image/jpeg")]),
            ])
            let calls = [
                CallRecord(id: "warm-c1", index: 0, direction: "outgoing", state: "ended", number: "+17785550591",
                           startedAt: now.addingTimeInterval(-1_800), updatedAt: now, endedAt: now.addingTimeInterval(-1_779),
                           missed: false, connectedAt: now.addingTimeInterval(-1_800), sourceAgentID: agent, slotIndex: 1),
                CallRecord(id: "warm-c2", index: 0, direction: "incoming", state: "ended", number: "+17785550591",
                           startedAt: now.addingTimeInterval(-7_205), updatedAt: now, endedAt: now.addingTimeInterval(-7_190),
                           missed: true, sourceAgentID: agent, slotIndex: 1),
                CallRecord(id: "warm-c3", index: 0, direction: "incoming", state: "ended", number: "+14375550937",
                           startedAt: now.addingTimeInterval(-95_000), updatedAt: now, endedAt: now.addingTimeInterval(-94_900),
                           missed: false, connectedAt: now.addingTimeInterval(-95_000), sourceAgentID: agent, slotIndex: 0),
            ]
            history.saveCallHistory(calls)
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_INBOX_EDGES"] == "1" {
            let rows = (0..<24).map { index in
                SMSMessage(sender: "inbox-edge-\(index)", content: "滚动边缘测试 \(index)", code: nil,
                           timestamp: Date(timeIntervalSince1970: 1_780_000_000 - Double(index) * 60))
            }
            history.saveMessages(history.loadMessages() + rows)
        }
        if ProcessInfo.processInfo.environment["AIRSIM_STORE_SCREENSHOTS"] == "1" {
            // Fictional demonstration content. This entire fixture is excluded
            // from device/Release builds and never sends calls or messages.
            let now = Date()
            history.saveMessages([
                SMSMessage(sender: "2025550101", content: "周末一起喝咖啡吗？", code: nil,
                           timestamp: now.addingTimeInterval(-7200), simSlot: "SIM 1"),
                SMSMessage(sender: "2025550101", content: "我们下午三点见。", code: nil,
                           timestamp: now.addingTimeInterval(-3600), simSlot: "SIM 1"),
                SMSMessage(sender: "2025550102", content: "到家后联系我。", code: nil,
                           timestamp: now.addingTimeInterval(-86400), simSlot: "SIM 2"),
                SMSMessage(sender: "2025550103", content: "明天的会议改到上午十点，记得查看日历。", code: nil,
                           timestamp: now.addingTimeInterval(-172800), simSlot: "SIM 1")
            ])
        }
        let contactCache = ContactCacheStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("AirSIM-UI-contacts-\(UUID().uuidString).json"))
        let model = withLines
            ? AppModel(contactStore: ContactStore(fetcher: NavigationContactFetcher(), cache: contactCache),
                       historyStore: history, cloudStatusFetcher: { linesStatus })
            : AppModel(contactStore: ContactStore(fetcher: NavigationContactFetcher(), cache: contactCache),
                       historyStore: history)
        model.messages = history.loadMessages()
        if withLines { Task { @MainActor in await model.refreshCloudStatusForDiagnostics() } }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_SMS_NOTIFICATION"] == "1" {
            IncomingSMSPresentationRequest.markPending(sender: "sms-navigation-fixture")
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_RECENTS"] == "1" {
            let now = Date()
            var calls = [CallRecord(id: "recent-a", index: 0, direction: "incoming", state: "ended", number: "13800138000", startedAt: now, updatedAt: now, endedAt: now, missed: true),
                CallRecord(id: "recent-b", index: 0, direction: "outgoing", state: "ended", number: "+86 138 0013 8000", startedAt: now.addingTimeInterval(-600), updatedAt: now, endedAt: now, missed: false)]
            if ProcessInfo.processInfo.environment["AIRSIM_UI_RECENTS_LONG_REGION"] == "1" {
                calls.append(CallRecord(id: "recent-long", index: 0, direction: "incoming", state: "ended",
                    number: "18844737195", startedAt: now.addingTimeInterval(-300), updatedAt: now,
                    endedAt: now, missed: false))
            }
            history.saveCallHistory(calls); model.callHistory = calls
            if ProcessInfo.processInfo.environment["AIRSIM_UI_LATE_MISSED"] == "1" {
                // A cloud line's record lands seconds after Recents is already on screen.
                let earlier = calls
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(10))
                    let late = CallRecord(id: "recent-late", index: 0, direction: "incoming", state: "ended",
                        number: "16045550188", startedAt: Date(), updatedAt: Date(), endedAt: Date(), missed: true)
                    history.saveCallHistory([late] + earlier); model.callHistory = [late] + earlier
                }
            }
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_WARM"] == "1" { model.callHistory = history.loadCallHistory() }
        let updates = AppUpdateController(defaults: defaults, fetch: { [] },
            fetchAndroid: { throw URLError(.notConnectedToInternet) })
        updates.acknowledgeNotes()
        return Self(model: model, updates: updates, defaults: defaults)
    }
}

/// AIRSIM_UI_LINES roster. Numbers are fictional (555-01xx / masked mainland range).
@MainActor private var linesStatus: CloudAgentStatus {
    let now = Date().timeIntervalSince1970 * 1000
    return try! JSONDecoder().decode(CloudAgentStatus.self, from: Data("""
    {"cloud_online":true,"active_agent_id":"k40-fixture","agents":[
     {"agent_id":"k40-fixture","device_name":"家中 K40","cloud_online":true,
      "battery":{"percent":82,"charging":false,"observed_at_ms":\(now)},
      "sim_slots":[{"id":"k40-1","label":"SIM 1","slot_index":0,"carrier_name":"中国电信","number":"+8613800000426",
                    "default":true,"signal":{"level":3,"observed_at_ms":\(now)}}]},
     {"agent_id":"voipms-fixture","agent_kind":"voipms","device_name":"voip.ms","cloud_online":true,
      "sim_slots":[{"id":"voipms:2365550777","label":"voip.ms","number":"+12365550777","slot_index":0,"signal":{"level":4,"observed_at_ms":\(now)}},
                   {"id":"voipms:6725550111","label":"voip.ms","number":"+16725550111","slot_index":1,"signal":{"level":4,"observed_at_ms":\(now)}}]}]}
    """.utf8))
}

private struct NavigationContactFetcher: ContactFetching {
    func authorizationState() -> ContactAuthorizationState { .authorized }
    func requestAccess() async throws -> Bool { true }
    func fetchAll() throws -> [ContactStore.Contact] {
        if ProcessInfo.processInfo.environment["AIRSIM_STORE_SCREENSHOTS"] == "1" {
            return [
                .init(id: "store-alex", name: "Alex", phones: ["2025550101"], emails: [], photoData: nil),
                .init(id: "store-sam", name: "Sam", phones: ["2025550102"], emails: [], photoData: nil),
                .init(id: "store-taylor", name: "Taylor", phones: ["2025550103"], emails: [], photoData: nil)
            ]
        }
        var all: [ContactStore.Contact] = [.init(id: "navigation-contact", name: "Navigation Alice", phones: ["2025550100"], emails: [], photoData: nil)]
        if ProcessInfo.processInfo.environment["AIRSIM_UI_LINES"] == "1" {
            all += [.init(id: "c-lin", name: "林青", phones: ["+17785550591"], emails: [], photoData: nil),
                    .init(id: "c-zhou", name: "周宁", phones: ["+16045550142", "+8613800000188"], emails: [], photoData: nil),
                    .init(id: "c-chen", name: "陈岚", phones: ["+14375550937"], emails: [], photoData: nil)]
        }
        return all
    }
}

/// AIRSIM_UI_PUSH: push addresses and history kept in memory, nothing reaches a relay.
final class FixturePushKeyService: PushKeyService {
    private let now = Date()
    private lazy var keys: [[String: Any]] = [
        ["key": "FixtureBeaconKey0000001", "label": "Beacon 告警", "created_at": iso(-86_400 * 9), "count": 12, "last_used_at": iso(-1_500)],
        ["key": "FixtureKiteKey000000002", "label": "kite 交易", "created_at": iso(-86_400 * 3), "count": 3, "last_used_at": iso(-90_000)],
        ["key": "FixtureNASKey0000000003", "label": "家里 NAS", "created_at": iso(-3_600), "count": 0],
    ]
    private lazy var items: [[String: Any]] = [
        ["id": "p2", "label": "Beacon 告警", "received_at": iso(-1_200), "title": "【恢复】k8s-w1 NotReady", "body": "节点已恢复。",
         "group": "Beacon", "level": "passive"],
        ["id": "p1", "label": "Beacon 告警", "received_at": iso(-1_500), "title": "【严重】k8s-w1 NotReady",
         "body": "节点失联 5 分钟，Pod 正在迁移。", "group": "Beacon", "level": "critical", "url": "https://beacon.example/alerts/42"],
        ["id": "p3", "label": "kite 交易", "received_at": iso(-90_000), "title": "成交", "body": "BTC/USDT 买入 0.01（dry-run）", "group": "kite"],
    ]

    private func iso(_ offset: TimeInterval) -> String { ISO8601DateFormatter().string(from: now.addingTimeInterval(offset)) }
    private func reply(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value) }

    func send(_ action: String, _ body: [String: Any]) async throws -> Data {
        switch action {
        case "create":
            for label in body["labels"] as? [String] ?? [] {
                keys.append(["key": "Fixture\(UUID().uuidString.prefix(15))", "label": label, "created_at": iso(0), "count": 0])
            }
        case "update":
            if let index = keys.firstIndex(where: { $0["key"] as? String == body["key"] as? String }) {
                keys[index]["label"] = body["label"]
            }
        case "delete":
            keys.removeAll { $0["key"] as? String == body["key"] as? String }
        case "history":
            return try reply(["items": items])
        case "clear-history":
            items = []
            return try reply(["items": items])
        default:
            break
        }
        return try reply(["keys": keys])
    }

    func address(for key: String) -> String? { "https://airsim.example/bark/\(key)" }

    func push(to key: String, _ body: [String: Any]) async throws {
        let label = keys.first { $0["key"] as? String == key }?["label"] as? String ?? "推送"
        items.insert(["id": UUID().uuidString, "label": label, "received_at": iso(0),
                      "title": body["title"] ?? "", "body": body["body"] ?? ""], at: 0)
    }
}
#endif
