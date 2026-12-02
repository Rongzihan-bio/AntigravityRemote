import Foundation

struct QuotaContext: Equatable, Hashable {
    let account: String
    let instance: String
}

/// Optional, read-only catalog. It never starts or reconnects a conversation stream.
@MainActor
final class QuotaStore: ObservableObject {
    @Published private(set) var context: QuotaContext?
    @Published private(set) var summary: Agremote_Validation_QuotaSummary?
    @Published private(set) var updatedAt: Date?
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    private let auth: AuthSessionManager
    private let client: RemoteClient
    private let now: () -> Date
    private var task: Task<Void, Never>?
    private var generation = 0
    private var updatedSessionEpoch: Int?
    private var observers: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var observationTask: Task<Void, Never>?
    private var observationContext: QuotaContext?
    private var observationGeneration = 0

    init(auth: AuthSessionManager, client: RemoteClient, now: @escaping () -> Date = Date.init) {
        self.auth = auth; self.client = client; self.now = now
    }

    /// Each visible surface owns a lease through its SwiftUI task. One poll serves the
    /// composer and detail sheet; dismissing either surface cannot cancel the other's read.
    func observe(context requested: QuotaContext) async {
        guard !Task.isCancelled else { return }
        if context != requested { reset(); context = requested }
        guard valid(requested) else { reset(); return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(); return }
                observers[id] = continuation
                if observationTask == nil { startObservation(context: requested) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.removeObserver(id) }
        }
    }

    private func startObservation(context requested: QuotaContext) {
        observationContext = requested
        let ticket = observationGeneration
        observationTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, ticket == self.observationGeneration, !self.observers.isEmpty {
                await self.refresh(context: requested)
                guard !Task.isCancelled, ticket == self.observationGeneration else { return }
                guard self.valid(requested), self.observationContext == requested else { self.stopObservation(); return }
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
            }
        }
    }

    private func removeObserver(_ id: UUID) {
        guard let continuation = observers.removeValue(forKey: id) else { return }
        continuation.resume()
        if observers.isEmpty { stopObservation(); cancel() }
    }

    private func stopObservation() {
        observationGeneration += 1; observationTask?.cancel(); observationTask = nil; observationContext = nil
        let continuations = Array(observers.values); observers.removeAll()
        for continuation in continuations { continuation.resume() }
    }

    func refresh(context requested: QuotaContext, force: Bool = false) async {
        guard !Task.isCancelled else { return }
        if context != requested { reset(); context = requested }
        guard valid(requested) else { reset(); return }
        let authEpoch = auth.sessionEpoch
        if !force, let task { await task.value; return }
        if !force, error == nil, summary != nil, updatedSessionEpoch == authEpoch,
           let updatedAt, (0..<60).contains(now().timeIntervalSince(updatedAt)) { return }
        cancel()
        let ticket = generation
        loading = true; error = nil
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if ticket == self.generation { self.loading = false; self.task = nil } }
            do {
                let value = try await self.client.quotaSummary(instance: requested.instance, forceRefresh: force)
                try Task.checkCancellation()
                guard ticket == self.generation else { return }
                guard self.valid(requested), authEpoch == self.auth.sessionEpoch else { self.reset(); return }
                self.summary = value; self.updatedAt = self.now(); self.updatedSessionEpoch = authEpoch
            } catch {
                guard ticket == self.generation, !Task.isCancelled else { return }
                guard self.valid(requested), authEpoch == self.auth.sessionEpoch else { self.reset(); return }
                if (error as? RemoteError) == .loginRequired { self.auth.markExpired(); self.reset(); return }
                if let remote = error as? RemoteError, remote == .rpc(12) || remote == .unsupportedEncoding {
                    self.error = "当前电脑未提供额度查询，请更新电脑端 Antigravity 后重试。"
                } else { self.error = "额度刷新失败：" + RemoteError.safeDescription(error) }
            }
        }
        self.task = task
        await task.value
    }

    func cancel() {
        generation += 1; task?.cancel(); task = nil; loading = false
    }
    func reset() {
        stopObservation()
        cancel(); context = nil; summary = nil; updatedAt = nil; updatedSessionEpoch = nil; error = nil
    }
    private func valid(_ requested: QuotaContext) -> Bool {
        context == requested && auth.accountKey == requested.account &&
            (auth.state == .available || auth.state == .verified)
    }
}

enum QuotaRemaining: Equatable {
    case fraction(Double), amount(Int64), unavailable, unknown
    init(_ bucket: Agremote_Validation_QuotaBucket) {
        if bucket.disabled { self = .unavailable; return }
        switch bucket.remaining {
        case .remainingFraction(let value) where value.isFinite && (0...1).contains(value): self = .fraction(Double(value))
        case .remainingAmount(let value) where value >= 0: self = .amount(value)
        default: self = .unknown
        }
    }
    var text: String {
        switch self {
        case .fraction(let value): return "\(Int((value * 100).rounded()))%"
        case .amount(let value): return "剩余 \(value.formatted())"
        case .unavailable: return "不可用"
        case .unknown: return "暂未提供"
        }
    }
}

enum QuotaPresentation {
    static func groups(_ summary: Agremote_Validation_QuotaSummary) -> [Agremote_Validation_QuotaGroup] {
        if !summary.groups.isEmpty { return summary.groups }
        guard !summary.buckets.isEmpty else { return [] }
        var group = Agremote_Validation_QuotaGroup(); group.displayName = "模型额度"; group.buckets = summary.buckets
        return [group]
    }
    static func resetDate(_ bucket: Agremote_Validation_QuotaBucket) -> Date? {
        guard bucket.hasResetTime, bucket.resetTime.seconds > 0,
              bucket.resetTime.seconds <= 253_402_300_799, (0..<1_000_000_000).contains(bucket.resetTime.nanos) else { return nil }
        return Date(timeIntervalSince1970: Double(bucket.resetTime.seconds) + Double(bucket.resetTime.nanos) / 1_000_000_000)
    }
}
