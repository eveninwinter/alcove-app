import SwiftUI
import UIKit

// MARK: - 1230 #8447 发文件、下文件的进度条
//
// 她：「加上上传 发送进度条」。四处发东西（主聊天、工作室、圆桌、工作台）和点开文件往下下，都从这里走：
//  · 超过半秒还没传完就在顶上出一条：名字、百分之几、几兆 / 几兆，右边 × 不传了。
//  · 文件没传上去不许一声不吭：那条留在原地写「没传上去」，点「再发」接着传同一份。
//  · 传的时候不自己锁屏；切出去再给系统要一小会儿时间。
// 条挂在 .videoSendBanner() 里。进度直接问系统的任务（每 0.25 秒看一眼），不靠代理回调。
@MainActor final class FileTransfer: ObservableObject {
    static let shared = FileTransfer()

    struct Row: Identifiable {
        let id = UUID()
        let name: String
        let up: Bool
        var done: Int64 = 0
        var total: Int64
        var shown = false
        var failed = false
        var canRetry = false
        var why = ""

        var fraction: Double? { total > 0 ? min(1, Double(done) / Double(total)) : nil }
        var status: String {
            if failed, !why.isEmpty { return why }
            if failed { return up ? "没传上去" : "没下下来" }
            guard let f = fraction else { return done > 0 ? Self.mb(done) + "M" : "" }
            if f >= 1 { return up ? "传完了，等家里收好" : "下完了" }
            return "\(Int(f * 100))%  \(Self.mb(done)) / \(Self.mb(total))M"
        }
        private static func mb(_ n: Int64) -> String { String(format: "%.1f", Double(n) / 1_048_576) }
    }

    @Published private(set) var rows: [Row] = []
    private var tasks: [UUID: URLSessionTask] = [:]
    private var waiting: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var dropped: Set<UUID> = []
    private var keptAwake = false
    private var background: UIBackgroundTaskIdentifier = .invalid

    // MARK: 外面用的

    /// 发一份。retry：没传上去就停在那儿等她点「再发」或 ×；不 retry 的写三秒「没传上去」就收，错误照旧抛给原来那处
    nonisolated static func send(_ req: URLRequest, data: Data, name: String, retry: Bool) async throws -> (Data, URLResponse) {
        let id = await shared.begin(name, up: true, total: Int64(data.count))
        if data.count > 99_000_000 {            // 后台一次最多收 100M
            _ = await shared.fail(id, retry: false, why: "超过 99M，传不了")
            throw URLError(.dataLengthExceedsMaximum)
        }
        while true {
            do {
                let out = try await HomeDoor.again {
                    var r = req
                    r.url = req.url.map(HomeDoor.route)
                    r.timeoutInterval = 120      // 是「多久没动静」，不是总共多久
                    return try await push(r, data, id)
                }
                if let code = (out.1 as? HTTPURLResponse)?.statusCode, code >= 500 { throw URLError(.badServerResponse) }
                await shared.end(id)
                return out
            } catch {
                guard await shared.fail(id, retry: retry) else { throw error }
            }
        }
    }

    /// 下一份到 dst（钥匙、换门都跟 AlcoveAPI.session 一样）
    nonisolated static func fetch(_ url: URL, name: String, to dst: URL) async throws {
        let id = await shared.begin(name, up: false, total: 0)
        do {
            try await HomeDoor.again { try await pull(HomeDoor.route(url), dst, id) }
            await shared.end(id)
        } catch {
            _ = await shared.fail(id, retry: false)
            throw error
        }
    }

    /// ×：正在传的掐掉；停在「没传上去」的收走
    func drop(_ id: UUID) {
        dropped.insert(id)
        tasks[id]?.cancel()
        if let w = waiting.removeValue(forKey: id) { w.resume(returning: false) }
        rows.removeAll { $0.id == id }
        settle()
    }

    func again(_ id: UUID) {
        guard let w = waiting.removeValue(forKey: id) else { return }
        change(id) { $0.failed = false; $0.done = 0 }
        w.resume(returning: true)
    }

    // MARK: 里面

    private nonisolated static func push(_ r: URLRequest, _ data: Data, _ id: UUID) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<(Data, URLResponse), Error>) in
            let t = AlcoveAPI.session.uploadTask(with: r, from: data) { d, resp, e in
                if let d, let resp { c.resume(returning: (d, resp)) } else { c.resume(throwing: e ?? URLError(.unknown)) }
            }
            t.resume()
            Task { @MainActor in FileTransfer.shared.watch(id, t) }
        }
    }

    private nonisolated static func pull(_ url: URL, _ dst: URL, _ id: UUID) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let t = AlcoveAPI.session.downloadTask(with: url) { tmp, resp, e in
                // 这个闭包一结束临时文件就没了，得在里面搬走
                do {
                    guard let tmp, (resp as? HTTPURLResponse)?.statusCode == 200 else { throw e ?? URLError(.badServerResponse) }
                    let fm = FileManager.default
                    try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.removeItem(at: dst)
                    try fm.moveItem(at: tmp, to: dst)
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
            t.resume()
            Task { @MainActor in FileTransfer.shared.watch(id, t) }
        }
    }

    private func begin(_ name: String, up: Bool, total: Int64) -> UUID {
        let row = Row(name: name, up: up, total: total)
        let id = row.id
        rows.append(row)
        if !UIApplication.shared.isIdleTimerDisabled { UIApplication.shared.isIdleTimerDisabled = true; keptAwake = true }
        if background == .invalid {
            background = UIApplication.shared.beginBackgroundTask(withName: "传文件") { [weak self] in
                MainActor.assumeIsolated { self?.endBackground() }
            }
        }
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            change(id) { $0.shown = true }
        }
        return id
    }

    private func watch(_ id: UUID, _ t: URLSessionTask) {
        if dropped.contains(id) { t.cancel(); return }
        guard rows.contains(where: { $0.id == id }) else { return }
        tasks[id] = t
        Task {
            while tasks[id] === t, t.state == .running {
                change(id) { r in
                    r.done = r.up ? t.countOfBytesSent : t.countOfBytesReceived
                    if !r.up { r.total = max(0, t.countOfBytesExpectedToReceive) }
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    private func end(_ id: UUID) {
        tasks[id] = nil
        dropped.remove(id)
        rows.removeAll { $0.id == id }
        settle()
    }

    /// 返回 true = 她点了「再发」
    private func fail(_ id: UUID, retry: Bool, why: String = "") async -> Bool {
        tasks[id] = nil
        if dropped.remove(id) != nil { return false }
        change(id) { $0.failed = true; $0.shown = true; $0.canRetry = retry; $0.why = why }
        guard retry else {
            Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                end(id)
            }
            return false
        }
        let yes = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in waiting[id] = c }
        if !yes { dropped.remove(id) }
        return yes
    }

    private func change(_ id: UUID, _ edit: (inout Row) -> Void) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        edit(&rows[i])
    }

    /// 都传完了：锁屏、后台时间还回去
    private func settle() {
        guard rows.isEmpty else { return }
        if keptAwake { UIApplication.shared.isIdleTimerDisabled = false; keptAwake = false }
        endBackground()
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }
}

/// 顶上那几条
struct FileTransferRows: View {
    @ObservedObject private var box = FileTransfer.shared

    var body: some View {
        VStack(spacing: 6) {
            ForEach(box.rows.filter { $0.shown }) { line($0) }
        }
        .animation(.easeInOut(duration: 0.2), value: box.rows.map(\.shown))
    }

    private func line(_ r: FileTransfer.Row) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(r.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                if r.canRetry && r.failed {
                    Button { box.again(r.id) } label: {
                        Text("再发").font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .overlay(Capsule().stroke(Color.white.opacity(0.6), lineWidth: 0.8))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button { box.drop(r.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !r.failed {
                ProgressView(value: r.fraction ?? 0).tint(.white)
            }
            Text(r.status).font(.system(size: 11.5).monospacedDigit()).opacity(0.8)
        }
        .foregroundColor(.white)
        .padding(.leading, 14).padding(.trailing, 6).padding(.top, 4).padding(.bottom, 10)
        .frame(maxWidth: 330)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.76)))
        .transition(.opacity)
    }
}
