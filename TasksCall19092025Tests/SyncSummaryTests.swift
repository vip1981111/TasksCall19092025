import Foundation
import Testing
@testable import TasksCall19092025

@MainActor
private final class SummaryCloudStore: AttachmentCloudStore {
    var records: [UUID: Data] = [:]
    var downloadAttempts: [UUID: Int] = [:]
    var networkFailures = 0

    func uploadAttachment(id: UUID, fileName: String, fileURL: URL) async throws {
        records[id] = try Data(contentsOf: fileURL)
    }
    func downloadAttachment(id: UUID, to destination: URL) async throws {
        downloadAttempts[id, default: 0] += 1
        if networkFailures > 0 {
            networkFailures -= 1
            throw URLError(.notConnectedToInternet)
        }
        guard let data = records[id] else { throw AttachmentCloudError.recordNotFound }
        try data.write(to: destination)
    }
    func deleteAttachment(id: UUID) async throws { records[id] = nil }
    func listAttachmentIDs() async throws -> Set<UUID> { Set(records.keys) }
}

@MainActor
struct SyncSummaryTests {
    private func fixture(_ body: (URL, UserDefaults, UserDefaults, SummaryCloudStore) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SyncSummary-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: directory) }
            catch { Issue.record("تعذر تنظيف المجلد المؤقت: \(error)") }
        }
        let suiteA = "SyncSummary.A.\(UUID())"
        let a = try #require(UserDefaults(suiteName: suiteA))
        defer { a.removePersistentDomain(forName: suiteA) }
        let suiteB = "SyncSummary.B.\(UUID())"
        let b = try #require(UserDefaults(suiteName: suiteB))
        defer { b.removePersistentDomain(forName: suiteB) }
        try await body(directory, a, b, SummaryCloudStore())
    }

    private func attachment(_ directory: URL, _ name: String = "synthetic.txt") -> TaskAttachment {
        TaskAttachment(fileName: name, fileURL: directory.appendingPathComponent(name), kind: .document)
    }
    private func manager(_ cloud: SummaryCloudStore, _ defaults: UserDefaults) -> AttachmentSyncManager {
        AttachmentSyncManager(cloudStore: cloud, defaults: defaults, sleep: { _ in })
    }

    @Test("مرفق منزَّل من جهاز آخر يُعدّ متزامناً")
    func downloadedAttachmentCountsAsSynced() async throws {
        try await fixture { directory, defaults, _, cloud in
            let att = attachment(directory)
            cloud.records[att.id] = Data("synthetic remote content".utf8)
            let manager = manager(cloud, defaults)
            let downloaded = await manager.ensureLocalFile(for: att, at: att.fileURL)
            try #require(downloaded)
            await manager.refreshSummary(for: [(att, att.fileURL)])
            #expect(manager.summary == AttachmentSyncSummary(synced: 1))
            #expect(manager.pendingCount == 0)
            #expect(manager.state(for: att) == .available)
        }
    }

    @Test("سجل غير موجود وملف غير محلي ⇒ غير متوفر")
    func absentRecordAndLocalFileAreUnavailable() async throws {
        try await fixture { directory, defaults, _, cloud in
            let att = attachment(directory)
            let manager = manager(cloud, defaults)
            let downloaded = await manager.ensureLocalFile(for: att, at: att.fileURL)
            #expect(!downloaded)
            await manager.refreshSummary(for: [(att, att.fileURL)])
            #expect(manager.summary == AttachmentSyncSummary(unavailable: 1))
            #expect(manager.pendingCount == 0)
            #expect(manager.lastError == nil)
            #expect(manager.state(for: att) == .unavailable)
            #expect(cloud.downloadAttempts[att.id] == 1)
        }
    }

    @Test("خطأ شبكة ثم نجاح يمسح الخطأ")
    func successfulDownloadClearsNetworkError() async throws {
        try await fixture { directory, defaults, _, cloud in
            let att = attachment(directory)
            cloud.records[att.id] = Data("synthetic".utf8)
            cloud.networkFailures = 4 // Exhaust the initial attempt and all three retries.
            let manager = manager(cloud, defaults)
            let failed = await manager.ensureLocalFile(for: att, at: att.fileURL)
            try #require(!failed)
            try #require(manager.lastError != nil)
            #expect(cloud.downloadAttempts[att.id] == 4)
            let succeeded = await manager.ensureLocalFile(for: att, at: att.fileURL)
            #expect(succeeded)
            #expect(manager.lastError == nil)
            #expect(cloud.downloadAttempts[att.id] == 5)
        }
    }

    @Test("غير المتوفر يصير متاحاً إذا ظهر سجله لاحقاً")
    func explicitRetryRecoversNewRemoteRecord() async throws {
        try await fixture { directory, defaults, _, cloud in
            let att = attachment(directory)
            let manager = manager(cloud, defaults)
            _ = await manager.ensureLocalFile(for: att, at: att.fileURL)
            await manager.refreshSummary(for: [(att, att.fileURL)])
            try #require(manager.summary == AttachmentSyncSummary(unavailable: 1))
            cloud.records[att.id] = Data("recovered".utf8)
            let recovered = await manager.ensureLocalFile(for: att, at: att.fileURL, userInitiated: true)
            #expect(recovered)
            #expect(manager.state(for: att) == .available)
            await manager.refreshSummary(for: [(att, att.fileURL)])
            #expect(manager.summary == AttachmentSyncSummary(synced: 1))
            #expect(cloud.downloadAttempts[att.id] == 2)
        }
    }

    private func uniqueFilename() -> String { "test_\(UUID().uuidString).json" }

    @Test("إزالة مرجع المرفق تحفظ ملفه وكل الملفات الأخرى")
    func removingAttachmentReferencePreservesFiles() throws {
        let fm = FileManager.default
        let directory = try #require(fm.urls(for: .documentDirectory, in: .userDomainMask).first)
        let filename = uniqueFilename()
        let storeURL = directory.appendingPathComponent(filename)
        let attachmentURL = directory.appendingPathComponent("test-attachment-\(UUID()).txt")
        let otherURL = directory.appendingPathComponent("test-other-\(UUID()).txt")
        defer {
            for url in [storeURL, attachmentURL, otherURL] where fm.fileExists(atPath: url.path) {
                do { try fm.removeItem(at: url) }
                catch { Issue.record("تعذر تنظيف ملف الاختبار: \(error)") }
            }
        }
        let original = Data("synthetic attachment content".utf8)
        let otherOriginal = Data("synthetic unrelated content".utf8)
        let att = TaskAttachment(fileName: attachmentURL.lastPathComponent,
                                 fileURL: attachmentURL, kind: .document)
        // تحميل المرجع من ملف الاختبار يتجنب جدولة رفع بسبب إضافة المرفق.
        let pages = [TaskPage(name: "اختبار", tasks: [
            TaskItem(title: "مرفق أول", attachments: [att]),
            TaskItem(title: "مرجع آخر", attachments: [att])
        ], sortIndex: 0)]
        try JSONEncoder().encode(pages).write(to: storeURL)
        UserDefaults.standard.set(false, forKey: "notificationsEnabled")
        let store = TasksStore(filename: filename)
        let resolved = store.attachmentsDirectory.appendingPathComponent(att.fileName)
        try #require(resolved == attachmentURL)
        try original.write(to: resolved)
        try otherOriginal.write(to: otherURL)
        try #require(store.pages.flatMap { $0.tasks }.filter {
            $0.attachments.contains { $0.id == att.id }
        }.count == 2)

        store.removeAttachmentReference(attachmentID: att.id)

        #expect(store.pages.flatMap { $0.tasks }.allSatisfy { task in
            task.attachments.allSatisfy { $0.id != att.id }
        })
        #expect(fm.fileExists(atPath: resolved.path))
        #expect(try Data(contentsOf: resolved) == original)
        #expect(fm.fileExists(atPath: otherURL.path))
        #expect(try Data(contentsOf: otherURL) == otherOriginal)
        #expect(fm.fileExists(atPath: storeURL.path))
    }

    @Test("جهازان بنفس البيانات يعطيان نفس الملخّص")
    func twoDevicesAgreeOnMixedSnapshot() async throws {
        try await fixture { directory, defaultsA, defaultsB, cloud in
            let directoryA = directory.appendingPathComponent("device-a")
            let directoryB = directory.appendingPathComponent("device-b")
            try FileManager.default.createDirectory(at: directoryA, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: directoryB, withIntermediateDirectories: true)
            let attachments = ["synced", "upload", "download", "unavailable"].map {
                attachment(directoryA, "\($0).txt")
            }
            for index in [0, 1] {
                let att = attachments[index]
                try Data("synthetic".utf8).write(to: att.fileURL)
                try Data("synthetic".utf8).write(to: directoryB.appendingPathComponent(att.fileName))
            }
            for index in [0, 2] { cloud.records[attachments[index].id] = Data("synthetic".utf8) }
            // Different historical upload IDs must not change the same current snapshot.
            defaultsA.set([attachments[0].id.uuidString, UUID().uuidString], forKey: "synced_attachment_ids")
            let a = manager(cloud, defaultsA)
            let b = manager(cloud, defaultsB)
            await a.refreshSummary(for: attachments.map { ($0, $0.fileURL) })
            await b.refreshSummary(for: attachments.map { ($0, directoryB.appendingPathComponent($0.fileName)) })
            #expect(a.summary == b.summary)
            #expect(a.summary == AttachmentSyncSummary(synced: 1, pendingUpload: 1, pendingDownload: 1, unavailable: 1))
            #expect(a.pendingCount == 2)
            #expect(b.pendingCount == 2)
            #expect(cloud.downloadAttempts.isEmpty)
        }
    }

    @Test("سجل موجود وأصله غير صالح يبقى غير متوفر لا بانتظار التنزيل")
    func invalidRemoteAssetStaysUnavailableUntilExplicitRetry() async throws {
        try await fixture { directory, defaults, _, cloud in
            let att = attachment(directory)
            cloud.records[att.id] = Data() // Existing record with a zero-byte asset.
            let manager = manager(cloud, defaults)
            let first = await manager.ensureLocalFile(for: att, at: att.fileURL)
            try #require(!first)
            try #require(manager.state(for: att) == .unavailable)
            #expect(cloud.downloadAttempts[att.id] == 1)
            await manager.refreshSummary(for: [(att, att.fileURL)])
            // Regression guard: summary refresh must preserve the sticky unavailable state.
            #expect(manager.summary == AttachmentSyncSummary(unavailable: 1))
            #expect(manager.pendingCount == 0)
            #expect(manager.state(for: att) == .unavailable)
            #expect(manager.lastError == nil)
            _ = await manager.ensureLocalFile(for: att, at: att.fileURL, userInitiated: false)
            #expect(cloud.downloadAttempts[att.id] == 1)
            cloud.records[att.id] = Data("valid recovered asset".utf8)
            let recovered = await manager.ensureLocalFile(for: att, at: att.fileURL, userInitiated: true)
            #expect(recovered)
            await manager.refreshSummary(for: [(att, att.fileURL)])
            #expect(manager.summary == AttachmentSyncSummary(synced: 1))
            #expect(manager.state(for: att) == .available)
            #expect(cloud.downloadAttempts[att.id] == 2)
        }
    }
}
