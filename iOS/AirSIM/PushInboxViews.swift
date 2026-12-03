import AVFoundation
import SwiftUI
import UIKit

// 推送（fork）：Bark 兼容的推送地址和推送记录，服务端在中继 push-keys.mjs。
// 别的系统往 https://<中继>/bark/<地址> 发消息，iPhone 收到的是 AirSIM 的普通通知。
// 每个地址带用途备注，可以一次建多个、单独改名或删除；推送记录存在中继，打开 App 时拉取。

extension Notification.Name {
    static let airsimOpenPushInbox = Notification.Name("AirSIMOpenPushInbox")
    static let airsimPushReceived = Notification.Name("AirSIMPushReceived")
}

/// A tapped push can cold-launch the app before the shell exists; the shell consumes this
/// on appear (same pattern as IncomingSMSPresentationRequest).
enum PushInboxPresentationRequest {
    static let key = "airsim.pending-push-inbox"
    static func markPending(defaults: UserDefaults = .standard) { defaults.set(true, forKey: key) }
    static func consume(defaults: UserDefaults = .standard) -> Bool {
        let pending = defaults.bool(forKey: key)
        defaults.removeObject(forKey: key)
        return pending
    }
}

struct PushKey: Codable, Identifiable, Hashable {
    let key: String
    var label: String
    var createdAt: String?
    var count: Int?
    var lastUsedAt: String?
    var id: String { key }
    enum CodingKeys: String, CodingKey {
        case key, label, count
        case createdAt = "created_at"
        case lastUsedAt = "last_used_at"
    }
}

struct PushItem: Codable, Identifiable, Equatable {
    let id: String
    let label: String
    let receivedAt: String
    var title: String?
    var subtitle: String?
    var body: String?
    var group: String?
    var url: String?
    var level: String?
    enum CodingKeys: String, CodingKey {
        case id, label, title, subtitle, body, group, url, level
        case receivedAt = "received_at"
    }
    var date: Date? { PushDates.parse(receivedAt) }
    var isCritical: Bool { level?.lowercased() == "critical" }
    var link: URL? {
        guard let url, let value = URL(string: url), ["http", "https"].contains(value.scheme?.lowercased() ?? "") else { return nil }
        return value
    }
}

enum PushDates {
    static func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }
    /// "10:32", "昨天 10:32", "11月18日 10:32".
    static func short(_ date: Date?) -> String {
        guard let date else { return "" }
        let time = date.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return time }
        if calendar.isDateInYesterday(date) { return "昨天 \(time)" }
        return "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日 \(time)"
    }
}

/// The relay calls; the UI-test fixture swaps in an in-memory service.
@MainActor
protocol PushKeyService {
    func send(_ action: String, _ body: [String: Any]) async throws -> Data
    func address(for key: String) -> String?
    func push(to key: String, _ body: [String: Any]) async throws
}

struct RelayPushKeyService: PushKeyService {
    func send(_ action: String, _ body: [String: Any]) async throws -> Data {
        try await VoIPPushController.shared.pushKeysRequest(action, body: body)
    }
    func address(for key: String) -> String? { VoIPPushController.shared.pushAddress(for: key) }
    /// Sends through the public Bark endpoint, exactly as another system would.
    func push(to key: String, _ body: [String: Any]) async throws {
        guard let address = address(for: key), let url = URL(string: address) else {
            throw CloudCommandError.failed("这台 iPhone 还没有在 AirSIM 中继登记")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        struct Reply: Decodable { let code: Int; let message: String? }
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        guard (response as? HTTPURLResponse)?.statusCode == 200, reply?.code == 200 else {
            throw CloudCommandError.failed(reply?.message ?? "测试推送没有发出去")
        }
    }
}

@MainActor
final class PushInbox: ObservableObject {
    static let shared = PushInbox()
    private static let cacheKey = "airsim.push.history-cache.v1"

    @Published private(set) var keys: [PushKey] = []
    @Published private(set) var items: [PushItem] = []
    @Published private(set) var loaded = false
    @Published var error: String?
    private let service: PushKeyService

    init(service: PushKeyService? = nil) {
#if DEBUG && targetEnvironment(simulator)
        let fixture: PushKeyService? = ProcessInfo.processInfo.environment["AIRSIM_UI_PUSH"] == "1" ? FixturePushKeyService() : nil
        self.service = service ?? fixture ?? RelayPushKeyService()
#else
        self.service = service ?? RelayPushKeyService()
#endif
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode([PushItem].self, from: data) { items = cached }
        NotificationCenter.default.addObserver(forName: .airsimPushReceived, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    func address(for key: PushKey) -> String { service.address(for: key.key) ?? "…/bark/\(key.key)" }

    func refresh() async {
        do {
            try apply(await service.send("list", [:]))
            try apply(await service.send("history", [:]))
            loaded = true
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    @discardableResult
    func create(labels: [String]) async -> Bool {
        await run { try self.apply(await self.service.send("create", ["labels": labels])) }
    }

    @discardableResult
    func rename(_ key: PushKey, to label: String) async -> Bool {
        await run { try self.apply(await self.service.send("update", ["key": key.key, "label": label])) }
    }

    @discardableResult
    func delete(_ key: PushKey) async -> Bool {
        await run { try self.apply(await self.service.send("delete", ["key": key.key])) }
    }

    func clearHistory() async {
        await run { try self.apply(await self.service.send("clear-history", [:])) }
    }

    @discardableResult
    func sendTest(_ key: PushKey) async -> Bool {
        await run {
            try await self.service.push(to: key.key, [
                "title": "测试推送", "body": "「\(key.label)」这个地址可以正常推送。", "group": "AirSIM 测试",
            ])
            try self.apply(await self.service.send("history", [:]))
            try self.apply(await self.service.send("list", [:]))
        }
    }

    private func run(_ work: () async throws -> Void) async -> Bool {
        do { try await work(); error = nil; return true }
        catch { self.error = error.localizedDescription; return false }
    }

    private func apply(_ data: Data) throws {
        struct Reply: Decodable { let keys: [PushKey]?; let items: [PushItem]? }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw CloudCommandError.invalidResponse }
        if let keys = reply.keys { self.keys = keys }
        if let items = reply.items {
            self.items = items
            if let data = try? JSONEncoder().encode(Array(items.prefix(200))) {
                UserDefaults.standard.set(data, forKey: Self.cacheKey)
            }
        }
    }
}

/// A two-tone alarm written to Library/Sounds once. Pushes with `sound: alarm` (Beacon's
/// severe alerts) play it; AirSIM has no critical-alerts entitlement, so this is how a
/// severe alert still sounds different from an ordinary one.
enum PushAlarmSound {
    static let fileName = "alarm.caf"

    static func installIfNeeded() {
        let directory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sounds", isDirectory: true)
        let url = directory.appendingPathComponent(fileName)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rate = 44_100.0
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let file = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        else { return }
        // 880 Hz then 660 Hz beeps, 0.75 s per cycle, ten cycles (well under iOS's 30 s limit).
        let tones: [(frequency: Double, seconds: Double)] = [(880, 0.18), (0, 0.07), (660, 0.18), (0, 0.32)]
        let cycleFrames = tones.reduce(0) { $0 + Int($1.seconds * rate) }
        let frames = AVAudioFrameCount(cycleFrames * 10)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let samples = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = frames
        var index = 0
        for _ in 0..<10 {
            for tone in tones {
                let count = Int(tone.seconds * rate)
                let fade = Int(0.005 * rate)
                for n in 0..<count {
                    let envelope = Double(min(n, count - n, fade)) / Double(fade)
                    let value = tone.frequency == 0 ? 0 : sin(2 * .pi * tone.frequency * Double(n) / rate) * 0.6 * min(1, envelope)
                    samples[index] = Float(value)
                    index += 1
                }
            }
        }
        do { try file.write(from: buffer) } catch { try? FileManager.default.removeItem(at: url) }
    }
}

// MARK: - Views

struct PushInboxView: View {
    @EnvironmentObject private var inbox: PushInbox
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var creating = false
    @State private var filter: String?
    @State private var confirmingClear = false

    var body: some View {
        let shown = inbox.items.filter { filter == nil || $0.label == filter }
        NavigationStack {
            List {
                if let error = inbox.error {
                    Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(Warm.warningText) }
                }
                Section {
                    ForEach(inbox.keys) { key in
                        NavigationLink(value: key) { keyRow(key) }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { Task { await inbox.delete(key) } } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                .tint(Warm.danger)
                            }
                    }
                    Button { creating = true } label: { Label("新建地址", systemImage: "plus") }
                } header: {
                    Text("推送地址")
                } footer: {
                    Text("把地址填到要发通知的系统里，用法和 Bark 一样。每个地址单独计数，不用了左滑删除。")
                }
                Section {
                    if shown.isEmpty {
                        Text(inbox.loaded || !inbox.items.isEmpty ? "没有推送记录" : "正在读取…")
                            .foregroundStyle(Warm.secondary)
                    }
                    ForEach(shown) { item in itemRow(item) }
                } header: {
                    HStack {
                        Text("最近推送")
                        Spacer()
                        if !inbox.keys.isEmpty {
                            Menu {
                                Button("全部地址") { filter = nil }
                                ForEach(inbox.keys) { key in Button(key.label) { filter = key.label } }
                            } label: {
                                Label(filter ?? "全部地址", systemImage: "line.3.horizontal.decrease")
                                    .font(.footnote).textCase(nil)
                            }
                            .accessibilityLabel("按地址筛选")
                        }
                    }
                }
            }
            .navigationTitle("推送")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: PushKey.self) { key in PushKeyDetailView(pushKey: key) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(role: .destructive) { confirmingClear = true } label: { Label("清空推送记录", systemImage: "trash") }
                            .disabled(inbox.items.isEmpty)
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("更多操作")
                }
            }
            .refreshable { await inbox.refresh() }
            .task { await inbox.refresh() }
            .sheet(isPresented: $creating) { PushKeyCreateSheet().environmentObject(inbox) }
            .confirmationDialog("清空推送记录？", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) { Task { await inbox.clearHistory() } }
                Button("取消", role: .cancel) {}
            } message: { Text("只删除记录，推送地址照常可用。") }
        }
        .tint(Warm.accent)
    }

    private func keyRow(_ key: PushKey) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(key.label).font(.body.weight(.medium)).foregroundStyle(Warm.text)
            Text(key.count.map { $0 > 0 ? "已推送 \($0) 次 · 最近 \(PushDates.short(PushDates.parse(key.lastUsedAt)))" : "还没有推送" } ?? "")
                .font(.footnote).monospacedDigit().foregroundStyle(Warm.secondary)
        }
        .padding(.vertical, 2)
    }

    private func itemRow(_ item: PushItem) -> some View {
        Button {
            if let link = item.link { openURL(link) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if item.isCritical {
                        Text("严重").font(.caption2.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Warm.danger, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    Text(item.label).font(.caption.weight(.semibold)).foregroundStyle(Warm.secondary).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(PushDates.short(item.date)).font(.caption).monospacedDigit().foregroundStyle(Warm.secondary)
                }
                if let title = item.title, !title.isEmpty {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Warm.text)
                }
                if let body = item.body, !body.isEmpty {
                    Text(body).font(.subheadline).foregroundStyle(Warm.text).lineLimit(5)
                }
                if item.link != nil {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right.square")
                        Text("打开链接")
                    }
                    .font(.caption).foregroundStyle(Warm.accent)
                }
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { UIPasteboard.general.string = [item.title, item.body].compactMap { $0 }.joined(separator: "\n") } label: {
                Label("复制内容", systemImage: "doc.on.doc")
            }
            if let link = item.link {
                Button { openURL(link) } label: { Label("打开链接", systemImage: "safari") }
            }
        }
    }
}

struct PushKeyCreateSheet: View {
    @EnvironmentObject private var inbox: PushInbox
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var saving = false
    @FocusState private var focused: Bool

    private var labels: [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 150)
                        .focused($focused)
                        .accessibilityIdentifier("push.labels")
                } header: {
                    Text("用途备注")
                } footer: {
                    Text("每行写一个用途，一次建多个地址，例如：\nBeacon 告警\nkite 交易\n家里 NAS")
                }
                if let error = inbox.error { Section { Text(error).foregroundStyle(Warm.danger) } }
            }
            .navigationTitle(labels.count > 1 ? "新建 \(labels.count) 个地址" : "新建地址")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        saving = true
                        Task {
                            if await inbox.create(labels: labels) { dismiss() }
                            saving = false
                        }
                    }
                    .disabled(labels.isEmpty || saving)
                }
            }
            .onAppear { focused = true }
        }
        .tint(Warm.accent)
        .presentationDetents([.medium, .large])
    }
}

struct PushKeyDetailView: View {
    @EnvironmentObject private var inbox: PushInbox
    @Environment(\.dismiss) private var dismiss
    let pushKey: PushKey
    @State private var label = ""
    @State private var copied: String?
    @State private var testing = false
    @State private var tested = false
    @State private var confirmingDelete = false

    private var current: PushKey { inbox.keys.first { $0.key == pushKey.key } ?? pushKey }

    var body: some View {
        let address = inbox.address(for: current)
        Form {
            Section("用途备注") {
                TextField("用途备注", text: $label)
                    .submitLabel(.done)
                    .onSubmit(save)
                if label.trimmingCharacters(in: .whitespaces) != current.label {
                    Button("保存备注", action: save)
                        .disabled(label.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section {
                Text(address).font(.callout.monospaced()).textSelection(.enabled)
                Button { copy(address, as: "地址") } label: { Label(copied == "地址" ? "已复制" : "复制地址", systemImage: "doc.on.doc") }
            } header: {
                Text("推送地址")
            } footer: {
                Text("和 Bark 的设备地址一样用：POST JSON（title、body、group、url、level、sound 等字段），或者 GET 地址/标题/内容。")
            }
            Section("示例") {
                let command = "curl -X POST '\(address)' -H 'Content-Type: application/json' -d '{\"title\":\"标题\",\"body\":\"内容\"}'"
                Text(command).font(.caption.monospaced()).foregroundStyle(Warm.secondary).textSelection(.enabled)
                Button { copy(command, as: "示例") } label: { Label(copied == "示例" ? "已复制" : "复制示例命令", systemImage: "terminal") }
            }
            Section {
                Button {
                    testing = true
                    Task { tested = await inbox.sendTest(current); testing = false }
                } label: {
                    Label(testing ? "正在发送…" : tested ? "已发送，看看通知" : "发送测试推送", systemImage: "bell.badge")
                }
                .disabled(testing)
                LabeledContent("已推送", value: "\(current.count ?? 0) 次")
                if let last = PushDates.parse(current.lastUsedAt) {
                    LabeledContent("最近一次", value: PushDates.short(last))
                }
                if let created = PushDates.parse(current.createdAt) {
                    LabeledContent("创建于", value: PushDates.short(created))
                }
            }
            if let error = inbox.error { Section { Text(error).foregroundStyle(Warm.danger) } }
            Section {
                Button("删除这个地址", role: .destructive) { confirmingDelete = true }
            } footer: {
                Text("删除后，用这个地址推送会失败，其他地址不受影响。")
            }
        }
        .navigationTitle(current.label)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { label = current.label }
        .confirmationDialog("删除「\(current.label)」？", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                Task { if await inbox.delete(current) { dismiss() } }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func save() {
        let value = label.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, value != current.label else { return }
        Task { await inbox.rename(current, to: value) }
    }

    private func copy(_ value: String, as what: String) {
        UIPasteboard.general.string = value
        copied = what
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}
