import Foundation
import Combine

/// حالة ملف المرفق من منظور المزامنة.
enum AttachmentSyncState: Equatable {
    case available, uploading, downloading, missing
    /// لا سجل ولا ملف محلي؛ لا انتظار ولا إعادة محاولة تلقائية.
    case unavailable
    case failed(String)
}

struct AttachmentSyncSummary: Equatable {
    var synced = 0
    var pendingUpload = 0
    var pendingDownload = 0
    var unavailable = 0
}

/// عملية التخزين السحابي لملف مرفق — تُستبدل بطبقة بديلة في الاختبارات.
@MainActor
protocol AttachmentCloudStore: AnyObject {
    func uploadAttachment(id: UUID, fileName: String, fileURL: URL) async throws
    func downloadAttachment(id: UUID, to destination: URL) async throws
    func deleteAttachment(id: UUID) async throws
    func listAttachmentIDs() async throws -> Set<UUID>
}

enum AttachmentCloudError: LocalizedError {
    case unavailable, missingAsset
    /// لا سجل لهذا المرفق في iCloud — ليس خطأً عابراً.
    case recordNotFound
    var errorDescription: String? {
        switch self {
        case .unavailable: return "مزامنة iCloud غير متاحة أو غير مفعّلة"
        case .recordNotFound: return "لا يوجد سجل لهذا المرفق في iCloud"
        case .missingAsset: return "ملف المرفق غير موجود في السحابة"
        }
    }
}

@MainActor
final class AttachmentSyncManager: ObservableObject {
    @Published private(set) var states: [UUID: AttachmentSyncState] = [:] {
        didSet {
            for (id, state) in states where oldValue[id] != state {
                switch state {
                case .uploading, .downloading, .missing: pendingIDs.insert(id)
                case .failed(let message):
                    pendingIDs.insert(id)
                    recordFailure(message)
                case .available, .unavailable: pendingIDs.remove(id)
                }
            }
            for id in oldValue.keys where states[id] == nil { pendingIDs.remove(id) }
            pendingCount = pendingIDs.count
        }
    }
    /// عدد المرفقات التي اكتمل رفعها
    var uploadedCount: Int { summary.synced }
    /// المرفقات التي ما زالت تنتظر الرفع أو التنزيل
    @Published private(set) var pendingCount: Int = 0
    /// آخر خطأ مزامنة للعرض في الإعدادات
    @Published private(set) var lastError: (message: String, at: Date)? = nil
    var lastErrorMessage: String? { lastError?.message }
    @Published private(set) var summary = AttachmentSyncSummary()
    private var roundDepth = 0
    private var roundFailed = false
    private var snapshotVersion = 0
    private var currentIDs: Set<UUID>?
    private var remoteIDs: Set<UUID>?
    private var unavailableIDs: Set<UUID> = []

    func beginSyncRound() {
        if roundDepth == 0 { roundFailed = false }
        roundDepth += 1
    }

    func endSyncRound(hadFailures: Bool) {
        roundFailed = roundFailed || hadFailures
        roundDepth = max(0, roundDepth - 1)
        if roundDepth == 0 && !roundFailed { lastError = nil }
    }

    private func recordFailure(_ message: String) {
        roundFailed = true
        lastError = (message, Date())
    }

    private func prune(to attachments: [(TaskAttachment, URL)]) {
        let ids = Set(attachments.map { $0.0.id })
        currentIDs = ids
        unavailableIDs.formIntersection(ids)
        uploadedIDs.formIntersection(ids)
        states = states.filter { ids.contains($0.key) }
        pendingIDs.formIntersection(ids)
        locations = Dictionary(attachments.map { ($0.0.id, $0.1) }, uniquingKeysWith: { first, _ in first })
        persistUploadedIDs()
    }

    private func applySummary(_ attachments: [(TaskAttachment, URL)], remote: Set<UUID>) {
        prune(to: attachments)
        var result = AttachmentSyncSummary()
        var pending: Set<UUID> = []
        var seen: Set<UUID> = []
        for (attachment, url) in attachments where seen.insert(attachment.id).inserted {
            let id = attachment.id
            let local = isUsableFile(at: url)
            let exists = remote.contains(id)
            let state: AttachmentSyncState
            switch (local, exists) {
            case (true, true): result.synced += 1; state = .available
            case (true, false): result.pendingUpload += 1; pending.insert(id); state = .missing
            case (false, true):
                // سجل موجود لكن محاولة تنزيل سابقة أثبتت أن أصله غير صالح:
                // يبقى «غير متوفر» حتى محاولة صريحة من المستخدم، ولا يُحسب بانتظار التنزيل.
                if unavailableIDs.contains(id) {
                    result.unavailable += 1
                    state = .unavailable
                } else {
                    result.pendingDownload += 1
                    pending.insert(id)
                    state = .missing
                }
            case (false, false): result.unavailable += 1; state = .unavailable
            }
            if !inFlight.contains(id) { states[id] = state }
        }
        uploadedIDs = remote.intersection(seen)
        persistUploadedIDs()
        summary = result
        pendingIDs = pending
        pendingCount = result.pendingUpload + result.pendingDownload
    }

    /// مصدر الحقيقة: السجلات السحابية والملفات المحلية للمرفقات الحالية فقط.
    func refreshSummary(for attachments: [(TaskAttachment, URL)]) async {
        beginSyncRound()
        defer { endSyncRound(hadFailures: false) }
        snapshotVersion += 1
        let version = snapshotVersion
        prune(to: attachments)
        #if DEBUG
        // Synthetic, isolated UI fixture: classify without contacting CloudKit.
        if ProcessInfo.processInfo.arguments.contains("-UITestShowSyncStatus") {
            remoteIDs = []
            applySummary(attachments, remote: [])
            return
        }
        #endif
        do {
            let remote = try await cloud.listAttachmentIDs()
            guard version == snapshotVersion else { return }
            remoteIDs = remote
            applySummary(attachments, remote: remote)
        } catch {
            // فشل جلب القائمة عابر؛ أبقِ آخر ملخّص ناجح.
            recordFailure("تعذّر تحديث حالة المرفقات؛ أعد المحاولة")
        }
    }
    private var pendingIDs: Set<UUID> = []

    /// لقطة محلية تقريبية تعتمد آخر قائمة سحابية ناجحة؛ لا تجلب الشبكة.
    func updatePendingAttachments(_ attachments: [(TaskAttachment, URL)]) {
        snapshotVersion += 1
        prune(to: attachments)
        if let remoteIDs {
            applySummary(attachments, remote: remoteIDs)
        } else {
            pendingIDs = Set(attachments.compactMap { attachment, _ in
                states[attachment.id] == .unavailable ? nil : attachment.id
            })
            pendingCount = pendingIDs.count
        }
    }
    private var uploadedIDs: Set<UUID>
    private var inFlight: Set<UUID> = []
    private var deleting: Set<UUID> = []
    private var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var locations: [UUID: URL] = [:]
    private let cloud: AttachmentCloudStore
    private let defaults: UserDefaults
    private let sleep: (UInt64) async throws -> Void

    init(cloudStore: AttachmentCloudStore, defaults: UserDefaults = .standard,
         sleep: @escaping (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) {
        cloud = cloudStore
        self.defaults = defaults
        self.sleep = sleep
        uploadedIDs = Set((defaults.stringArray(forKey: "synced_attachment_ids") ?? []).compactMap(UUID.init(uuidString:)))
    }

    func state(for attachment: TaskAttachment) -> AttachmentSyncState {
        if let state = states[attachment.id], state != .available && state != .missing { return state }
        return isUsableFile(at: locations[attachment.id] ?? attachment.fileURL) ? .available : .missing
    }

    /// الملف متاح فقط إذا كان موجوداً وحجمه أكبر من صفر.
    /// ملف بحجم صفر يفتح معاينة فارغة، فيُعامَل كغائب ويُعاد تنزيله.
    func isUsableFile(at url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        var currentURL = url
        currentURL.removeAllCachedResourceValues()
        let size = (try? currentURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return size > 0
    }

    private func persistUploadedIDs() {
        defaults.set(uploadedIDs.map(\.uuidString).sorted(), forKey: "synced_attachment_ids")
    }

    private func finish(_ id: UUID) {
        inFlight.remove(id)
        if let currentIDs, !currentIDs.contains(id) {
            states[id] = nil
            pendingIDs.remove(id)
            uploadedIDs.remove(id)
            persistUploadedIDs()
        }
        let pending = waiters.removeValue(forKey: id) ?? []
        pending.forEach { $0.resume() }
    }

    private func waitForTransfer(_ id: UUID) async {
        while inFlight.contains(id) {
            await withCheckedContinuation { waiters[id, default: []].append($0) }
        }
    }

    // Initial attempt plus three retries, after 1, 2 and 4 seconds.
    private func withRetries<T>(_ operation: () async throws -> T) async throws -> T {
        for attempt in 0...3 {
            try Task.checkCancellation()
            do { return try await operation() }
            catch {
                if let cloudError = error as? AttachmentCloudError {
                    switch cloudError {
                    case .recordNotFound, .missingAsset: throw error
                    case .unavailable: break
                    }
                }
                if error is CancellationError || attempt == 3 { throw error }
                try await sleep(UInt64(1 << attempt) * 1_000_000_000)
            }
        }
        throw CancellationError()
    }

    func uploadIfNeeded(_ attachment: TaskAttachment, at url: URL) async {
        guard currentIDs?.contains(attachment.id) != false else { return }
        locations[attachment.id] = url
        guard !deleting.contains(attachment.id), !inFlight.contains(attachment.id) else { return }
        guard isUsableFile(at: url) else { states[attachment.id] = .missing; return }
        guard !uploadedIDs.contains(attachment.id) else { states[attachment.id] = .available; return }
        inFlight.insert(attachment.id)
        defer { finish(attachment.id) }
        states[attachment.id] = .uploading
        do {
            try await withRetries { try await cloud.uploadAttachment(id: attachment.id, fileName: attachment.fileName, fileURL: url) }
            unavailableIDs.remove(attachment.id)
            uploadedIDs.insert(attachment.id)
            persistUploadedIDs()
            states[attachment.id] = .available
        } catch { states[attachment.id] = .failed("تعذّر رفع المرفق؛ أعد المحاولة") }
    }

    func ensureLocalFile(for attachment: TaskAttachment, at url: URL, userInitiated: Bool = true) async -> Bool {
        guard currentIDs?.contains(attachment.id) != false else { return false }
        if !userInitiated && unavailableIDs.contains(attachment.id) && !isUsableFile(at: url) { return false }
        if userInitiated { unavailableIDs.remove(attachment.id) }
        beginSyncRound()
        defer { endSyncRound(hadFailures: false) }
        locations[attachment.id] = url
        await waitForTransfer(attachment.id)
        guard !deleting.contains(attachment.id) else { return false }
        if isUsableFile(at: url) { states[attachment.id] = .available; return true }
        inFlight.insert(attachment.id)
        defer { finish(attachment.id) }
        states[attachment.id] = .downloading
        // Preserve usable local files; replace only an unusable destination after validating the download.
        let staging = url.deletingLastPathComponent().appendingPathComponent(".attachment-download-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            try await withRetries {
                try? FileManager.default.removeItem(at: staging)
                try await cloud.downloadAttachment(id: attachment.id, to: staging)
            }
            guard !deleting.contains(attachment.id) else { return false }
            guard isUsableFile(at: staging) else { throw AttachmentCloudError.missingAsset }
            if !isUsableFile(at: url) {
                if FileManager.default.fileExists(atPath: url.path) {
                    // احتفظ حتى بالملف غير الصالح بدلاً من حذفه تلقائياً.
                    let preserved = url.deletingLastPathComponent().appendingPathComponent(".attachment-preserved-\(UUID().uuidString)")
                    try FileManager.default.moveItem(at: url, to: preserved)
                }
                try FileManager.default.moveItem(at: staging, to: url)
            }
            guard isUsableFile(at: url) else { throw AttachmentCloudError.missingAsset }
            unavailableIDs.remove(attachment.id)
            uploadedIDs.insert(attachment.id)
            persistUploadedIDs()
            states[attachment.id] = .available
            return true
        } catch {
            if isUsableFile(at: url) {
                states[attachment.id] = .available
                return true
            }
            if let cloudError = error as? AttachmentCloudError {
                switch cloudError {
                case .recordNotFound, .missingAsset:
                    unavailableIDs.insert(attachment.id)
                    states[attachment.id] = .unavailable
                    return false
                case .unavailable: break
                }
            }
            states[attachment.id] = .failed("تعذّر تنزيل المرفق؛ أعد المحاولة")
            return false
        }
    }

    func deleteFromCloud(_ attachment: TaskAttachment) async {
        await deleteIDFromCloud(attachment.id)
    }

    private func deleteIDFromCloud(_ id: UUID) async {
        guard deleting.insert(id).inserted else { return }
        defer { deleting.remove(id) }
        await waitForTransfer(id)
        inFlight.insert(id)
        defer { finish(id) }
        do {
            try await withRetries { try await cloud.deleteAttachment(id: id) }
            uploadedIDs.remove(id)
            persistUploadedIDs()
            states[id] = nil
        } catch { states[id] = .failed("تعذّر حذف المرفق من السحابة؛ أعد المحاولة") }
    }

    func syncPendingUploads(_ attachments: [(TaskAttachment, URL)]) async {
        beginSyncRound()
        defer { endSyncRound(hadFailures: Task.isCancelled) }
        for (attachment, url) in attachments {
            guard !Task.isCancelled else { return }
            await uploadIfNeeded(attachment, at: url)
        }
    }

    /// تقليم السجل المحلي فقط؛ لا حذف سحابي تلقائي من لقطة جهاز.
    func reconcileDeletions(localIDs: Set<UUID>) async {
        uploadedIDs.formIntersection(localIDs)
        states = states.filter { localIDs.contains($0.key) }
        pendingIDs.formIntersection(localIDs)
        pendingCount = pendingIDs.count
        persistUploadedIDs()
    }

    func retry(_ attachment: TaskAttachment, at url: URL) async {
        beginSyncRound()
        defer { endSyncRound(hadFailures: false) }
        if isUsableFile(at: url) {
            await uploadIfNeeded(attachment, at: url)
        } else { _ = await ensureLocalFile(for: attachment, at: url) }
    }
}
