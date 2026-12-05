import Foundation
import Network
import SwiftUI
import Combine

enum DiagnosticLevel: String, Codable, Equatable {
    case checking
    case success
    case warning
    case failure

    var symbol: String {
        switch self {
        case .checking: return "ellipsis"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failure: return "xmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .checking: return .secondary
        case .success: return .green
        case .warning: return .yellow
        case .failure: return .red
        }
    }
}

enum DiagnosticLayer: String, Codable, CaseIterable, Identifiable {
    case configuration = "配置"
    case watchNetwork = "Watch 网络"
    case productionEndpoint = "公网入口"
    case bridge = "Bridge"
    case openClaw = "OpenClaw"
    case notifications = "通知"

    var id: String { rawValue }
}

struct DiagnosticRow: Identifiable, Codable, Equatable {
    let layer: DiagnosticLayer
    var level: DiagnosticLevel
    var summary: String
    var technicalCode: String?
    var durationMS: Int?

    var id: DiagnosticLayer { layer }
}

struct StartupDiagnosticsSnapshot: Codable, Equatable {
    let completedAt: Date
    let rows: [DiagnosticRow]
}

enum StartupDiagnosticsStore {
    private static let key = "RyougiStartupDiagnosticsSnapshot"

    static func load() -> StartupDiagnosticsSnapshot? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(StartupDiagnosticsSnapshot.self, from: data)
    }

    static func save(_ snapshot: StartupDiagnosticsSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

@MainActor
final class StartupDiagnosticsModel: ObservableObject {
    @Published private(set) var rows: [DiagnosticRow]
    @Published private(set) var isRunning = false
    @Published private(set) var lastRunAt: Date?

    private var tasks: [Task<Void, Never>] = []

    init() {
        let snapshot = StartupDiagnosticsStore.load()
        rows = snapshot?.rows ?? Self.initialRows
        lastRunAt = snapshot?.completedAt
    }

    func run(notificationManager: NotificationManager) {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        rows = Self.initialRows
        isRunning = true

        update(Self.configurationResult())

        tasks.append(Task { [weak self] in
            let started = Date()
            let network = await NetworkPathProbe.check()
            guard !Task.isCancelled else { return }
            let duration = Int(Date().timeIntervalSince(started) * 1_000)
            let row: DiagnosticRow
            switch network {
            case .satisfied:
                row = DiagnosticRow(layer: .watchNetwork, level: .success, summary: "已连接", durationMS: duration)
            case .requiresConnection:
                row = DiagnosticRow(layer: .watchNetwork, level: .warning, summary: "需要建立连接", technicalCode: "NWPathRequiresConnection", durationMS: duration)
            case .unsatisfied:
                row = DiagnosticRow(layer: .watchNetwork, level: .failure, summary: "无可用网络", technicalCode: "NWPathUnsatisfied", durationMS: duration)
            case .unknown:
                row = DiagnosticRow(layer: .watchNetwork, level: .warning, summary: "状态未知", technicalCode: "NWPathUnknown", durationMS: duration)
            }
            await self?.update(row)
        })

        tasks.append(Task { [weak self] in
            let results = await Self.checkProductionHealth()
            guard !Task.isCancelled else { return }
            await self?.update(results.endpoint)
            await self?.update(results.bridge)
        })

        tasks.append(Task { [weak self] in
            let started = Date()
            let row: DiagnosticRow
            do {
                let response = try await OpenClawClient().deepDiagnostics(environment: .production)
                let value = response.components["openclaw"] ?? response.components["gateway"] ?? "unknown"
                let ok = value == "ok" || value == "configured"
                row = DiagnosticRow(
                    layer: .openClaw,
                    level: ok ? .success : .failure,
                    summary: ok ? "Gateway reachable" : "Gateway unavailable",
                    technicalCode: ok ? nil : "OPENCLAW_UNAVAILABLE",
                    durationMS: Int(Date().timeIntervalSince(started) * 1_000)
                )
            } catch let error as AppRequestError {
                row = DiagnosticRow(
                    layer: .openClaw,
                    level: .failure,
                    summary: "深度诊断失败",
                    technicalCode: error.technicalCode,
                    durationMS: Int(Date().timeIntervalSince(started) * 1_000)
                )
            } catch {
                row = DiagnosticRow(layer: .openClaw, level: .failure, summary: "深度诊断失败", technicalCode: "DIAGNOSTICS_UNKNOWN")
            }
            await self?.update(row)
        })

        tasks.append(Task { [weak self] in
            let started = Date()
            await notificationManager.refreshStatus()
            guard !Task.isCancelled else { return }
            let notificationRow: DiagnosticRow
            switch notificationManager.authorizationStatus {
            case .authorized, .provisional:
                notificationRow = DiagnosticRow(layer: .notifications, level: .success, summary: "已授权", durationMS: Int(Date().timeIntervalSince(started) * 1_000))
            case .notDetermined:
                notificationRow = DiagnosticRow(layer: .notifications, level: .warning, summary: "尚未授权", technicalCode: "NOTIFICATION_NOT_DETERMINED")
            case .denied:
                notificationRow = DiagnosticRow(layer: .notifications, level: .failure, summary: "未授权；聊天仍可使用", technicalCode: "NOTIFICATION_DENIED")
            case .unknown:
                notificationRow = DiagnosticRow(layer: .notifications, level: .warning, summary: "权限状态未知", technicalCode: "NOTIFICATION_UNKNOWN")
            }
            await self?.update(notificationRow)

        })

        tasks.append(Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_500_000_000)
            guard !Task.isCancelled else { return }
            await self?.finishRun()
        })
    }

    private static var initialRows: [DiagnosticRow] {
        DiagnosticLayer.allCases.map {
            DiagnosticRow(layer: $0, level: .checking, summary: "检查中")
        }
    }

    private static func configurationResult() -> DiagnosticRow {
        let validation = AppConfiguration.startupValidation
        return DiagnosticRow(
            layer: .configuration,
            level: validation.isValid ? .success : .failure,
            summary: validation.summary,
            technicalCode: validation.technicalCode,
            durationMS: 0
        )
    }

    private static func checkProductionHealth() async -> (endpoint: DiagnosticRow, bridge: DiagnosticRow) {
        guard let url = AppConfiguration.productionHealthURL else {
            let failure = DiagnosticRow(layer: .productionEndpoint, level: .failure, summary: "Production URL 无效", technicalCode: "INVALID_PRODUCTION_URL")
            return (failure, DiagnosticRow(layer: .bridge, level: .failure, summary: "无法检查", technicalCode: "ENDPOINT_UNAVAILABLE"))
        }
        let started = Date()
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let duration = Int(Date().timeIntervalSince(started) * 1_000)
            guard let http = response as? HTTPURLResponse else {
                let endpoint = DiagnosticRow(layer: .productionEndpoint, level: .failure, summary: "响应无效", technicalCode: "INVALID_HTTP_RESPONSE", durationMS: duration)
                return (endpoint, DiagnosticRow(layer: .bridge, level: .failure, summary: "响应无效", technicalCode: "INVALID_HTTP_RESPONSE", durationMS: duration))
            }
            guard (200...299).contains(http.statusCode) else {
                let endpoint = DiagnosticRow(layer: .productionEndpoint, level: .failure, summary: "HTTP \(http.statusCode)", technicalCode: "HTTP_\(http.statusCode)", durationMS: duration)
                return (endpoint, DiagnosticRow(layer: .bridge, level: .failure, summary: "Bridge HTTP 错误", technicalCode: "HTTP_\(http.statusCode)", durationMS: duration))
            }
            let endpoint = DiagnosticRow(layer: .productionEndpoint, level: .success, summary: "HTTPS reachable", durationMS: duration)
            do {
                let health = try JSONDecoder().decode(BridgeHealth.self, from: data)
                let ok = health.success && health.status.lowercased() == "ok"
                let bridge = DiagnosticRow(
                    layer: .bridge,
                    level: ok ? .success : .failure,
                    summary: ok ? "Online · \(health.mode)" : "Bridge reported failure",
                    technicalCode: ok ? nil : "BRIDGE_UNHEALTHY",
                    durationMS: duration
                )
                return (endpoint, bridge)
            } catch {
                return (endpoint, DiagnosticRow(layer: .bridge, level: .failure, summary: "无法解析 /health", technicalCode: "HEALTH_DECODING", durationMS: duration))
            }
        } catch let error as URLError {
            let duration = Int(Date().timeIntervalSince(started) * 1_000)
            let summary: String
            switch error.code {
            case .timedOut: summary = "连接超时"
            case .cannotFindHost, .dnsLookupFailed: summary = "DNS 解析失败"
            case .secureConnectionFailed, .serverCertificateUntrusted: summary = "TLS 连接失败"
            case .notConnectedToInternet: summary = "无网络"
            default: summary = "公网入口不可达"
            }
            let endpoint = DiagnosticRow(layer: .productionEndpoint, level: .failure, summary: summary, technicalCode: error.diagnosticTechnicalCode, durationMS: duration)
            return (endpoint, DiagnosticRow(layer: .bridge, level: .failure, summary: "未连接到 Bridge", technicalCode: "ENDPOINT_UNAVAILABLE", durationMS: duration))
        } catch {
            let endpoint = DiagnosticRow(layer: .productionEndpoint, level: .failure, summary: "公网入口不可达", technicalCode: "ENDPOINT_UNKNOWN")
            return (endpoint, DiagnosticRow(layer: .bridge, level: .failure, summary: "未连接到 Bridge", technicalCode: "ENDPOINT_UNAVAILABLE"))
        }
    }

    private func update(_ row: DiagnosticRow) {
        guard let index = rows.firstIndex(where: { $0.layer == row.layer }) else { return }
        rows[index] = row
        if rows.allSatisfy({ $0.level != .checking }) {
            finishRun()
        }
    }

    private func finishRun() {
        guard isRunning else { return }
        for index in rows.indices where rows[index].level == .checking {
            rows[index].level = .warning
            rows[index].summary = "检查超时"
            rows[index].technicalCode = "DIAGNOSTIC_TIMEOUT"
        }
        isRunning = false
        let completedAt = Date()
        lastRunAt = completedAt
        StartupDiagnosticsStore.save(
            StartupDiagnosticsSnapshot(completedAt: completedAt, rows: rows)
        )
    }
}

private final class NetworkProbeCompletion {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<WatchNetworkStatus, Never>?
    private var finished = false
    private let monitor: NWPathMonitor

    init(monitor: NWPathMonitor, continuation: CheckedContinuation<WatchNetworkStatus, Never>) {
        self.monitor = monitor
        self.continuation = continuation
    }

    func finish(_ value: WatchNetworkStatus) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        monitor.cancel()
        continuation?.resume(returning: value)
    }
}

private enum NetworkPathProbe {
    static func check() async -> WatchNetworkStatus {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "RyougiWatch.NetworkDiagnostics")
        return await withCheckedContinuation { continuation in
            let completion = NetworkProbeCompletion(monitor: monitor, continuation: continuation)
            monitor.pathUpdateHandler = { path in
                completion.finish(WatchNetworkStatus(path.status))
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) {
                completion.finish(.unknown)
            }
        }
    }
}

private extension URLError {
    var diagnosticTechnicalCode: String {
        switch code {
        case .timedOut: return "NSURLErrorTimedOut"
        case .cannotFindHost: return "NSURLErrorCannotFindHost"
        case .dnsLookupFailed: return "NSURLErrorDNSLookupFailed"
        case .cannotConnectToHost: return "NSURLErrorCannotConnectToHost"
        case .notConnectedToInternet: return "NSURLErrorNotConnectedToInternet"
        case .secureConnectionFailed: return "NSURLErrorSecureConnectionFailed"
        case .serverCertificateUntrusted: return "NSURLErrorServerCertificateUntrusted"
        default: return "NSURLError_\(code.rawValue)"
        }
    }
}

struct StartupDiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var notificationManager: NotificationManager
    @StateObject private var model = StartupDiagnosticsModel()

    var body: some View {
        NavigationStack {
            List {
                if let lastRunAt = model.lastRunAt, !model.isRunning {
                    Text("最近检测：\(lastRunAt.formatted(date: .omitted, time: .standard))")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }

                ForEach(model.rows) { row in
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: row.level.symbol)
                            .foregroundStyle(row.level.color)
                            .frame(width: 14)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.layer.rawValue)
                                .font(.caption.weight(.semibold))
                            Text(row.summary)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let code = row.technicalCode {
                                Text(code)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 2)
                        if let duration = row.durationMS {
                            Text("\(duration) ms")
                                .font(.system(size: 8, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Button("重新检测") {
                    model.run(notificationManager: notificationManager)
                }
                .disabled(model.isRunning)

                Button("关闭") { dismiss() }
            }
            .navigationTitle("启动自检")
        }
        .task {
            model.run(notificationManager: notificationManager)
        }
    }
}
