import Foundation
import Testing
@testable import TasksCall19092025

// Acceptance tests using synthetic files and an in-memory cloud boundary.
// CloudKit maps unknownItem to AttachmentCloudError.recordNotFound.
@MainActor
private final class DiagnosisCloudStore: AttachmentCloudStore {
    var stored: [UUID: Data] = [:]
    var downloadAttempts: [UUID: Int] = [:]
    var uploadAttempts: [UUID: Int] = [:]
    var missingError: Error = AttachmentCloudError.recordNotFound
    var downloadErrors: [Error] = []

    func uploadAttachment(id: UUID, fileName: String, fileURL: URL) async throws {
        uploadAttempts[id, default: 0] += 1
        stored[id] = try Data(contentsOf: fileURL)
    }
    func downloadAttachment(id: UUID, to destination: URL) async throws {
        downloadAttempts[id, default: 0] += 1
        if !downloadErrors.isEmpty { throw downloadErrors.removeFirst() }
        guard let data = stored[id] else { throw missingError }
        try data.write(to: destination)
    }
    func deleteAttachment(id: UUID) async throws { stored[id] = nil }
    func listAttachmentIDs() async throws -> Set<UUID> { Set(stored.keys) }
}

@MainActor
struct SyncStatusDiagnosisTests {
    private func fixture(_ body: (URL, UserDefaults, UserDefaults, DiagnosisCloudStore) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SyncStatusDiagnosis-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: directory) }
            catch { Issue.record("تعذر تنظيف المجلد المؤقت: \(error)") }
        }
        let suiteA = "SyncStatusDiagnosis.A.\(UUID())"
        let a = try #require(UserDefaults(suiteName: suiteA))
        defer { a.removePersistentDomain(forName: suiteA) }
        let suiteB = "SyncStatusDiagnosis.B.\(UUID())"
        let b = try #require(UserDefaults(suiteName: suiteB))
        defer { b.removePersistentDomain(forName: suiteB) }
        try await body(directory, a, b, DiagnosisCloudStore())
    }
    private func attachment(_ directory: URL, _ name: String = "synthetic.txt") -> TaskAttachment {
        TaskAttachment(fileName: name, fileURL: directory.appendingPathComponent(name), kind: .document)
    }
    private func manager(_ cloud: DiagnosisCloudStore, _ defaults: UserDefaults) -> AttachmentSyncManager {
        AttachmentSyncManager(cloudStore: cloud, defaults: defaults, sleep: { _ in })
    }
    private func isFailed(_ state: AttachmentSyncState) -> Bool {
        if case .failed = state { return true }
        return false
    }

    @Test func errorClearsAfterSuccessfulDownload() async throws {
        try await fixture { directory, defaults, _, cloud in
            let att = attachment(directory)
            cloud.stored[att.id] = Data("synthetic".utf8)
            cloud.downloadErrors = Array(repeating: URLError(.notConnectedToInternet), count: 4)
            let manager = manager(cloud, defaults)
            let first = await manager.ensureLocalFile(for: att, at: att.fileURL)
            try #require(!first)
            try #require(isFailed(manager.state(for: att)))
            try #require(manager.lastError != nil)
            try #require(cloud.downloadAttempts[att.id] == 4)
            let second = await manager.ensureLocalFile(for: att, at: att.fileURL)
            try #require(second)
            #expect(manager.state(for: att) == .available)
            #expect(manager.lastError == nil, "الخطأ بقي معروضاً بعد نجاح المزامنة")
        }
    }

    @Test func twoDevicesAgreeAfterUploadAndDownload() async throws {
        try await fixture { directory, defaultsA, defaultsB, cloud in
            let a = manager(cloud, defaultsA)
            let b = manager(cloud, defaultsB)
            let attachments = [attachment(directory, "one.txt"), attachment(directory, "two.txt")]
            for att in attachments {
                try Data("synthetic".utf8).write(to: att.fileURL)
                await a.uploadIfNeeded(att, at: att.fileURL)
                // Sequentially reuse the exact paths; removing A's synthetic file forces B to download.
                try FileManager.default.removeItem(at: att.fileURL)
                let downloaded = await b.ensureLocalFile(for: att, at: att.fileURL)
                try #require(downloaded)
                #expect(cloud.downloadAttempts[att.id] == 1)
            }
            let snapshot = attachments.map { ($0, $0.fileURL) }
            await a.refreshSummary(for: snapshot)
            await b.refreshSummary(for: snapshot)
            #expect(a.pendingCount == b.pendingCount)
            #expect(a.uploadedCount == b.uploadedCount)
            #expect(a.pendingCount == 0)
            #expect(a.uploadedCount == 2)
        }
    }

    @Test func successfulDeletionPrunesUploadedIDsAndStates() async throws {
        try await fixture { directory, defaults, _, cloud in
            let att = attachment(directory)
            try Data("synthetic".utf8).write(to: att.fileURL)
            let manager = manager(cloud, defaults)
            await manager.uploadIfNeeded(att, at: att.fileURL)
            await manager.refreshSummary(for: [(att, att.fileURL)])
            try #require(manager.uploadedCount == 1)
            await manager.deleteFromCloud(att)
            #expect(manager.states[att.id] == nil)
            #expect(defaults.stringArray(forKey: "synced_attachment_ids") == [])
            await manager.refreshSummary(for: [])
            #expect(cloud.stored[att.id] == nil)
            #expect(manager.uploadedCount == 0)
            #expect(manager.pendingCount == 0)
            #expect(manager.states[att.id] == nil)
            #expect(defaults.stringArray(forKey: "synced_attachment_ids") == [])
        }
    }

    @Test func unknownItemIsNotRetriedOrShownAsFailure() async throws {
        try await fixture { directory, defaults, _, cloud in
            let att = attachment(directory)
            let manager = manager(cloud, defaults)
            let available = await manager.ensureLocalFile(for: att, at: att.fileURL)
            #expect(!available)
            let attempts = cloud.downloadAttempts[att.id, default: 0]
            #expect(attempts == 1, "السجل غير موجود؛ عدد محاولات التنزيل الفعلي: \(attempts)")
            #expect(manager.lastError == nil, "غياب السجل أبقى مثلث الخطر؛ المحاولات: \(attempts)")
            #expect(manager.state(for: att) == .unavailable, "غياب السجل صُنّف failed؛ المحاولات: \(attempts)")
        }
    }

    @Test func missingAssetIsNotRetriedOrShownAsFailure() async throws {
        try await fixture { directory, defaults, _, cloud in
            let att = attachment(directory)
            cloud.missingError = AttachmentCloudError.missingAsset
            let manager = manager(cloud, defaults)
            _ = await manager.ensureLocalFile(for: att, at: att.fileURL)
            let attempts = cloud.downloadAttempts[att.id, default: 0]
            #expect(attempts == 1, "عدد محاولات missingAsset الفعلي: \(attempts)")
            #expect(manager.lastError == nil, "غياب الملف أبقى الخطأ؛ المحاولات: \(attempts)")
            #expect(manager.state(for: att) == .unavailable, "غياب الملف صُنّف failed؛ المحاولات: \(attempts)")
        }
    }

    // Legacy name retained: explicit requests retry once; automatic requests do not retry.
    @Test func repeatedRequestsRetryUnknownItemAgain() async throws {
        try await fixture { directory, defaults, _, cloud in
            let att = attachment(directory)
            let manager = manager(cloud, defaults)
            for invocation in 1...2 {
                _ = await manager.ensureLocalFile(for: att, at: att.fileURL)
                #expect(cloud.downloadAttempts[att.id] == invocation)
                #expect(manager.state(for: att) == .unavailable)
                #expect(manager.lastError == nil)
                _ = await manager.ensureLocalFile(for: att, at: att.fileURL, userInitiated: false)
                #expect(cloud.downloadAttempts[att.id] == invocation)
            }
        }
    }

    @Test func snapshotRemovalPrunesUploadedHistoryAndStates() async throws {
        try await fixture { directory, defaults, _, cloud in
            let att = attachment(directory)
            try Data("synthetic".utf8).write(to: att.fileURL)
            let manager = manager(cloud, defaults)
            await manager.uploadIfNeeded(att, at: att.fileURL)
            await manager.refreshSummary(for: [(att, att.fileURL)])
            try #require(manager.uploadedCount == 1)
            await manager.refreshSummary(for: [])
            #expect(manager.uploadedCount == 0, "العداد يحتفظ بمرفق لم يعد في قائمة البيانات")
            #expect(manager.states.isEmpty, "الحالات تحتفظ بمرفق أزيل من البيانات")
            #expect(defaults.stringArray(forKey: "synced_attachment_ids") == [])
            #expect(manager.summary == AttachmentSyncSummary())
            #expect(manager.pendingCount == 0)
        }
    }

    @Test func remoteDeletionReconcilesLocalUploadHistory() async throws {
        try await fixture { directory, defaultsA, defaultsB, cloud in
            let att = attachment(directory)
            try Data("synthetic".utf8).write(to: att.fileURL)
            let a = manager(cloud, defaultsA)
            let b = manager(cloud, defaultsB)
            await a.uploadIfNeeded(att, at: att.fileURL)
            let snapshot = [(att, att.fileURL)]
            await a.refreshSummary(for: snapshot)
            try #require(a.summary.synced == 1)
            cloud.stored[att.id] = nil
            await a.refreshSummary(for: snapshot)
            await b.refreshSummary(for: snapshot)
            #expect(a.summary == b.summary)
            #expect(a.summary == AttachmentSyncSummary(pendingUpload: 1))
            #expect(a.pendingCount == 1)
            #expect(defaultsA.stringArray(forKey: "synced_attachment_ids") == [])
        }
    }

    // Legacy name retained: removed references now stay pruned even before another refresh.
    @Test func staleAttachmentOperationReintroducesPendingUntilRefresh() async throws {
        try await fixture { directory, defaults, _, cloud in
            let att = attachment(directory)
            cloud.missingError = AttachmentCloudError.missingAsset
            let manager = manager(cloud, defaults)
            await manager.refreshSummary(for: [])
            #expect(manager.pendingCount == 0)
            _ = await manager.ensureLocalFile(for: att, at: att.fileURL)
            #expect(manager.pendingCount == 0)
            #expect(cloud.downloadAttempts.isEmpty)
            await manager.refreshSummary(for: [])
            #expect(manager.pendingCount == 0)
            #expect(manager.states[att.id] == nil)
        }
    }

    @Test func existingLocalFileProducesSameCountersOnFreshDevice() async throws {
        try await fixture { directory, defaultsA, defaultsB, cloud in
            let att = attachment(directory)
            try Data("synthetic".utf8).write(to: att.fileURL)
            let a = manager(cloud, defaultsA)
            let b = manager(cloud, defaultsB)
            await a.uploadIfNeeded(att, at: att.fileURL)
            let available = await b.ensureLocalFile(for: att, at: att.fileURL)
            try #require(available)
            #expect(cloud.downloadAttempts.isEmpty)
            let snapshot = [(att, att.fileURL)]
            await a.refreshSummary(for: snapshot)
            await b.refreshSummary(for: snapshot)
            #expect(a.summary == b.summary)
            #expect(a.summary == AttachmentSyncSummary(synced: 1))
            #expect(a.pendingCount == b.pendingCount, "الملف المحلي المتاح يُعدّ منتظراً على الجهاز الجديد")
        }
    }
}

// Optional command-line runner: compiles the unchanged production manager and models on macOS.
// Excluded from the application's regular test target.
#if SYNC_STATUS_DIAGNOSIS_STANDALONE
@main
struct SyncStatusDiagnosisRunner {
    static func main() async {
        let result: CInt = await Testing.__swiftPMEntryPoint()
        exit(result)
    }
}
#endif
