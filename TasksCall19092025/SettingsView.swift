//
//  SettingsView.swift
//  TasksCall19092025 (أنجز)
//
//  واجهة الإعدادات
//

import SwiftUI
import QuickLook

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: TasksStore
    @EnvironmentObject var themeManager: ThemeManager
    @EnvironmentObject var subscriptionManager: SubscriptionManager
    @EnvironmentObject var rewardedAd: RewardedAdManager
    @State private var showPaywall: Bool = false
    @State private var showSyncAlert: Bool = false
    @State private var isAttachmentSyncRunning = false
    @State private var syncAlertMessage: String = ""

    private struct ShareItem: Identifiable { let id = UUID(); let url: URL }
    @State private var shareItem: ShareItem? = nil
    @State private var isImporterPresented: Bool = false
    @State private var importError: Bool = false
    @State private var importErrorMessage: String = ""
    @State private var importSuccess: Bool = false
    @State private var exportError: Bool = false
    @State private var exportErrorMessage: String = ""
    @State private var showDocumentsBrowser: Bool = false

    private struct PreviewPayload: Identifiable {
        let url: URL
        var id: URL { url }
    }
    @State private var previewPayload: PreviewPayload? = nil

    @State private var showCleanupConfirm: Bool = false
    @State private var showCleanupResult: Bool = false
    @State private var cleanupResultMessage: String = ""
    @State private var unusedAttachmentsCount: Int = 0
    @State private var showTrialAdAlert: Bool = false
    @State private var trialAdMessage: String = ""
    @State private var waitingForAdToShow: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                premiumSection
                cloudSyncSection
                ThemePickerView(themeManager: themeManager, showPaywall: $showPaywall)
                notificationsSection
                backupSection
                attachmentDeletionSection
                cleanupSection
                aboutSection
            }
            .sheet(isPresented: $showPaywall) {
                PaywallView()
            }
            .navigationTitle("الإعدادات")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("إغلاق") { dismiss() } } }
            .onAppear {
                updateUnusedAttachmentsCount()
                themeManager.validateTheme(isPremium: subscriptionManager.isPremium)
                // تحميل إعلان المكافأة مسبقاً لزر التجربة
                if !rewardedAd.isAdReady {
                    rewardedAd.loadAd()
                }
            }
            .alert("التجربة المجانية", isPresented: $showTrialAdAlert) {
                Button("حسنًا", role: .cancel) { }
            } message: {
                Text(trialAdMessage)
            }
            .sheet(item: $shareItem) { item in
                ShareLink(item: item.url) { Label("مشاركة الملف", systemImage: "square.and.arrow.up") }
                    .presentationDetents([.medium, .large])
            }
            .sheet(item: $previewPayload) { payload in
                previewSheet(payload)
            }
        }
    }

    // MARK: - Notifications Section

    private var notificationsSection: some View {
        Section("الإشعارات") {
            Toggle("تفعيل الإشعارات", isOn: $store.notificationsEnabled)
            DatePicker("وقت التذكير اليومي", selection: $store.dailyReminderTime, displayedComponents: .hourAndMinute)
            Button("اختبار إشعار الآن") { store.scheduleTestNotification() }
        }
        .onChange(of: store.notificationsEnabled) { _, newVal in
            if newVal {
                store.requestNotificationAuthorizationIfNeeded()
                store.scheduleDailyReminder(at: store.dailyReminderTime)
            } else {
                store.cancelScheduledDailyAtTime()
            }
        }
        .onChange(of: store.dailyReminderTime) { _, new in
            if store.notificationsEnabled { store.scheduleDailyReminder(at: new) }
        }
    }

    // MARK: - Backup Section

    private var backupSection: some View {
        Section("النسخ الاحتياطي والاستعادة") {
            exportButtons
            importButtons
            helpText
        }
        .fileImporter(isPresented: $isImporterPresented, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            handleImportResult(result)
        }
        .alert("فشل الاستيراد", isPresented: $importError) {
            Button("حسنًا", role: .cancel) { }
        } message: {
            Text(importErrorMessage.isEmpty ? "تعذر استيراد الملف. تأكد أن الصيغة JSON أو ZIP صحيحة." : importErrorMessage)
        }
        .alert("نجح الاستيراد", isPresented: $importSuccess) {
            Button("حسنًا", role: .cancel) { }
        } message: {
            Text("تم استعادة البيانات والمرفقات بنجاح!")
        }
        .alert("فشل التصدير", isPresented: $exportError) {
            Button("حسنًا", role: .cancel) { }
        } message: {
            Text(exportErrorMessage.isEmpty ? "حدث خطأ غير معروف أثناء التصدير." : exportErrorMessage)
        }
    }

    private var exportButtons: some View {
        Group {
            HStack {
                Text("عدد المرفقات في النظام:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(verbatim: "\(totalAttachmentsCount)")
                    .font(.subheadline)
                    .fontWeight(.semibold)
            }

            if subscriptionManager.isPremium {
                Button("نسخة احتياطية كاملة (ZIP)") {
                    if let url = store.exportFullBackupZIP() {
                        shareItem = ShareItem(url: url)
                    } else {
                        exportErrorMessage = "تعذر إنشاء ملف ZIP. تأكد من إضافة ZIPFoundation."
                        exportError = true
                    }
                }
                .disabled(store.pages.isEmpty)

                Button("تصدير البيانات فقط (JSON)") {
                    if let url = store.exportData() {
                        shareItem = ShareItem(url: url)
                    } else {
                        exportErrorMessage = "تعذر إنشاء ملف JSON للتصدير."
                        exportError = true
                    }
                }
                .disabled(store.pages.isEmpty)
            } else {
                Button {
                    showPaywall = true
                } label: {
                    HStack {
                        Image(systemName: "lock.fill").foregroundStyle(.orange)
                        Text("نسخة احتياطية كاملة (ZIP)")
                        Spacer()
                        Text("PRO")
                            .font(.caption2).fontWeight(.bold)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.orange.opacity(0.2))
                            .foregroundStyle(.orange)
                            .clipShape(Capsule())
                    }
                }

                Button {
                    showPaywall = true
                } label: {
                    HStack {
                        Image(systemName: "lock.fill").foregroundStyle(.orange)
                        Text("تصدير البيانات فقط (JSON)")
                        Spacer()
                        Text("PRO")
                            .font(.caption2).fontWeight(.bold)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.orange.opacity(0.2))
                            .foregroundStyle(.orange)
                            .clipShape(Capsule())
                    }
                }
            }
        }
    }

    private var totalAttachmentsCount: Int {
        var count = 0
        for page in store.pages {
            for task in page.tasks { count += task.attachments.count }
        }
        return count
    }

    private var importButtons: some View {
        Group {
            Button("استيراد نسخة احتياطية") { isImporterPresented = true }
                .buttonStyle(.borderedProminent)

            Button("فتح مجلد الحفظ في الملفات") { showDocumentsBrowser = true }
                .buttonStyle(.borderedProminent)
                .tint(.accentColor)
                .sheet(isPresented: $showDocumentsBrowser) {
                    DocumentsBrowserView { pickedURL in handleDocumentsBrowserPick(pickedURL) }
                        .ignoresSafeArea()
                }
        }
    }

    private var helpText: some View {
        Text("• النسخة الكاملة (ZIP) تحتوي على البيانات والمرفقات\n• تصدير JSON يحفظ البيانات فقط بدون المرفقات\n• يمكنك تصفح جميع الملفات من خلال مجلد التطبيق")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
    }

    // MARK: - Attachment Deletion Section

    private var attachmentDeletionSection: some View {
        Section {
            Toggle(isOn: $store.deleteAttachmentFilesOnRemove) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("حذف ملف المرفق عند الإزالة")
                    Text("عند التفعيل: سيُحذف الملف الفعلي من التخزين عند إزالة المرفق من المهمة.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } footer: {
            Text("يساعد هذا الخيار على توفير المساحة ومنع تراكم ملفات غير مستخدمة داخل التطبيق.")
        }
    }

    // MARK: - Cloud Sync Section

    #if DEBUG
    private var forceSyncStatusForUITests: Bool {
        ProcessInfo.processInfo.arguments.contains("-UITestShowSyncStatus")
    }
    #endif

    @ViewBuilder
    private var cloudSyncSection: some View {
        #if DEBUG
        // Short-circuit before accessing the lazy CloudKit manager: no account query.
        if forceSyncStatusForUITests {
            Section {
                NavigationLink {
                    UnsyncedAttachmentsView(store: store, manager: store.attachmentSync)
                } label: {
                    AttachmentSyncStatusRow(manager: store.attachmentSync)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("attachmentSyncDetailsLink")
                .task {
                    await store.attachmentSync.refreshSummary(for: store.allAttachmentsWithURLs())
                }
            }
        } else {
            productionCloudSyncSection
        }
        #else
        productionCloudSyncSection
        #endif
    }

    private var productionCloudSyncSection: some View {
        Section {
            if store.cloudKit.iCloudAvailable {
                // حالة iCloud
                HStack {
                    Image(systemName: "icloud.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("iCloud متصل")
                            .fontWeight(.medium)
                        Text("المزامنة عبر حساب Apple ID")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.cloudKit.isSyncing {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }

                Toggle("المزامنة التلقائية", isOn: Binding(
                    get: { store.cloudKit.syncEnabled },
                    set: { newVal in
                        store.cloudKit.syncEnabled = newVal
                        if newVal { Task { await store.syncNow() } }
                    }
                ))

                if let lastSync = store.cloudKit.lastSyncDate {
                    HStack {
                        Text("آخر مزامنة")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        Text(lastSync, style: .relative)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                // عرض أي خطأ في المزامنة
                if let error = store.cloudKit.syncError {
                    Text(error)
                        .font(.caption).foregroundStyle(.red)
                        .padding(.vertical, 4)
                }

                NavigationLink {
                    UnsyncedAttachmentsView(store: store, manager: store.attachmentSync)
                } label: {
                    AttachmentSyncStatusRow(manager: store.attachmentSync)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                    .accessibilityIdentifier("attachmentSyncDetailsLink")
                    .task {
                        await store.attachmentSync.refreshSummary(for: store.allAttachmentsWithURLs())
                    }
                    .onReceive(store.$pages) { pages in
                        let attachments = pages.flatMap { $0.tasks }.flatMap { $0.attachments }
                        store.attachmentSync.updatePendingAttachments(
                            attachments.map { ($0, store.resolvedURL(for: $0)) }
                        )
                    }

                Button {
                    isAttachmentSyncRunning = true
                    Task {
                        defer { isAttachmentSyncRunning = false }
                        await store.syncNowImmediately()
                        await store.attachmentSync.refreshSummary(for: store.allAttachmentsWithURLs())
                        if let error = store.cloudKit.syncError {
                            syncAlertMessage = "فشلت المزامنة: \(error)"
                        } else {
                            syncAlertMessage = "تمت المزامنة بنجاح ✓"
                        }
                        showSyncAlert = true
                    }
                } label: {
                    HStack {
                        Label("مزامنة الآن", systemImage: "arrow.triangle.2.circlepath")
                        if isAttachmentSyncRunning {
                            ProgressView().tint(themeManager.currentTheme.accentColor)
                        }
                    }
                    .foregroundStyle(themeManager.currentTheme.accentColor)
                }
                .disabled(isAttachmentSyncRunning || !store.cloudKit.syncEnabled)
                .accessibilityIdentifier("attachmentSyncNowButton")

                Button {
                    Task {
                        await store.syncNow()
                        if let error = store.cloudKit.syncError {
                            syncAlertMessage = "فشل التحميل: \(error)"
                        } else {
                            syncAlertMessage = "تم تحميل ودمج البيانات من iCloud"
                        }
                        showSyncAlert = true
                    }
                } label: {
                    Label("تحميل من iCloud", systemImage: "icloud.and.arrow.down")
                }
            } else {
                // غير متصل
                HStack {
                    Image(systemName: "icloud.slash")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("المزامنة السحابية")
                            .fontWeight(.medium)
                        Text("زامن مهامك بين أجهزتك عبر iCloud")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if let error = store.cloudKit.syncError {
                    Text(error)
                        .font(.caption).foregroundStyle(.red)
                }

                Button("إعادة فحص iCloud") {
                    Task { await store.cloudKit.checkiCloudStatus() }
                }
            }
        } header: {
            Label("المزامنة السحابية", systemImage: "icloud")
        } footer: {
            Text("البيانات تُزامن عبر حساب iCloud الخاص بك. لا حاجة لتسجيل دخول إضافي.")
        }
        .alert("المزامنة", isPresented: $showSyncAlert) {
            Button("حسنًا", role: .cancel) { }
        } message: {
            Text(syncAlertMessage)
        }
    }

    // MARK: - Cleanup Section

    private var cleanupSection: some View {
        Section {
            cleanupDescription
            cleanupButton
        } header: {
            Text("صيانة المرفقات")
        } footer: {
            Text(verbatim: "الملفات غير المستخدمة: \(unusedAttachmentsCount)")
        }
        .alert("تأكيد التنظيف", isPresented: $showCleanupConfirm) {
            Button("حذف", role: .destructive) { performCleanup() }
            Button("إلغاء", role: .cancel) { }
        } message: {
            Text(verbatim: "سيتم حذف \(unusedAttachmentsCount) ملف غير مرتبط بأي مهمة بشكل نهائي. هل أنت متأكد؟")
        }
        .alert("نتيجة التنظيف", isPresented: $showCleanupResult) {
            Button("حسنًا", role: .cancel) { }
        } message: {
            Text(cleanupResultMessage)
        }
    }

    private var cleanupDescription: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("تنظيف المرفقات غير المستخدمة")
                Text("حذف الملفات الموجودة في المجلد لكنها غير مرتبطة بأي مهمة")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if unusedAttachmentsCount > 0 {
                Text(verbatim: "\(unusedAttachmentsCount)")
                    .font(.caption).fontWeight(.bold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.red)
                    .clipShape(Capsule())
            }
        }
    }

    private var cleanupButton: some View {
        Button(role: .destructive) { showCleanupConfirm = true } label: {
            Label("تنظيف الآن", systemImage: "trash.circle.fill")
        }
        .disabled(unusedAttachmentsCount == 0)
    }

    // MARK: - Premium Section

    private var premiumSection: some View {
        Section {
            if subscriptionManager.isPremium && !TrialService.shared.isTrialActive {
                // مشترك فعلي (ليس تجربة)
                HStack {
                    Image(systemName: "crown.fill").foregroundStyle(.orange)
                    Text("أنت مشترك في أنجز PRO").fontWeight(.medium)
                    Spacer()
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                }
            } else if TrialService.shared.isTrialActive {
                // تجربة 7 أيام نشطة — يظهر حالة التجربة + زر الاشتراك
                HStack {
                    Image(systemName: "crown.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("تجربة أنجز PRO مفعّلة").fontWeight(.medium)
                        if let remaining = TrialService.shared.remainingText {
                            Text(remaining)
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                }

                // زر الاشتراك أثناء التجربة
                Button { showPaywall = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "star.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.purple)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("اشترك الآن واحتفظ بـ PRO للأبد")
                                .font(.subheadline).fontWeight(.medium)
                                .foregroundStyle(.primary)
                            Text("لا تنتظر انتهاء التجربة")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.left").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Button { showPaywall = true } label: {
                    HStack {
                        Image(systemName: "crown.fill")
                            .font(.title2)
                            .foregroundStyle(
                                LinearGradient(colors: [.orange, .yellow], startPoint: .topLeading, endPoint: .bottomTrailing)
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ترقية إلى أنجز PRO").font(.headline).foregroundStyle(.primary)
                            Text("ثيمات حصرية • بدون إعلانات • مميزات متقدمة")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.left").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                // زر تجربة PRO 7 أيام بمشاهدة إعلان
                #if !targetEnvironment(macCatalyst)
                if TrialService.shared.canClaimTrial {
                    Button {
                        if rewardedAd.isAdReady {
                            waitingForAdToShow = false
                            rewardedAd.showAd {
                                subscriptionManager.activateSevenDayTrial()
                            }
                        } else {
                            // حمّل الإعلان وانتظر — سيُعرض تلقائياً عند الجاهزية
                            waitingForAdToShow = true
                            rewardedAd.loadAd()
                            // مهلة 10 ثوانٍ — لو ما تحمّل أخبر المستخدم
                            DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                                if waitingForAdToShow {
                                    waitingForAdToShow = false
                                    trialAdMessage = "تعذر تحميل الإعلان. تأكد من اتصالك بالإنترنت وحاول مرة أخرى."
                                    showTrialAdAlert = true
                                    // أعد المحاولة
                                    rewardedAd.loadAd()
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "gift.fill")
                                .font(.title2)
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("جرّب PRO مجاناً لمدة 7 أيام")
                                    .font(.subheadline).fontWeight(.medium)
                                    .foregroundStyle(.primary)
                                Text(waitingForAdToShow ? "جارٍ تحميل الإعلان..." : "شاهد إعلان قصير واستمتع بكل المميزات لأسبوع كامل")
                                    .font(.caption).foregroundStyle(waitingForAdToShow ? .orange : .secondary)
                            }
                            Spacer()
                            if waitingForAdToShow {
                                ProgressView()
                                    .scaleEffect(0.8)
                            } else if rewardedAd.isAdReady {
                                Image(systemName: "play.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(.green)
                            } else {
                                Image(systemName: "play.circle")
                                    .font(.title2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .disabled(waitingForAdToShow)
                    .onChange(of: rewardedAd.isAdReady) { _, isReady in
                        if isReady && waitingForAdToShow {
                            waitingForAdToShow = false
                            rewardedAd.showAd {
                                subscriptionManager.activateSevenDayTrial()
                            }
                        }
                    }
                } else if TrialService.shared.trialClaimed {
                    // التجربة انتهت
                    HStack(spacing: 10) {
                        Image(systemName: "clock.badge.xmark")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("انتهت التجربة المجانية")
                                .font(.subheadline).fontWeight(.medium)
                                .foregroundStyle(.secondary)
                            Text("اشترك الآن للاستمتاع بمميزات PRO بدون حدود")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
                #endif
            }
        }
    }

    // MARK: - About Section

    private var aboutSection: some View {
        Section("حول التطبيق") {
            HStack {
                Text("الإصدار").foregroundStyle(.primary)
                Spacer()
                Text(appVersion).foregroundStyle(.secondary)
            }
            Link("سياسة الخصوصية", destination: URL(string: "https://vip1981111.github.io/anjaz-support/privacy.html")!)

            VStack(alignment: .leading, spacing: 6) {
                Label("التخزين المحلي", systemImage: "internaldrive.fill")
                    .font(.footnote).fontWeight(.medium)
                    .foregroundStyle(.primary)
                Text("جميع بياناتك تُحفظ على جهازك مباشرة في مجلد التطبيق (Documents). لا توجد خوادم خارجية.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Label("المزامنة عبر iCloud", systemImage: "icloud.fill")
                    .font(.footnote).fontWeight(.medium)
                    .foregroundStyle(.primary)
                Text("عند تفعيل المزامنة، تُرسل بياناتك إلى iCloud الخاص بحساب Apple ID الخاص بك فقط. لا أحد غيرك يملك الوصول إليها.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    // MARK: - Preview Sheet

    private func previewSheet(_ payload: PreviewPayload) -> some View {
        NavigationStack {
            QLPreview(urls: [payload.url])
                .ignoresSafeArea()
                .navigationTitle("معاينة")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareLink(item: payload.url) { Image(systemName: "square.and.arrow.up") }
                    }
                    ToolbarItem(placement: .cancellationAction) {
                        Button("إغلاق") { previewPayload = nil }
                    }
                }
        }
    }

    // MARK: - Helper Methods

    private func handleImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            if let url = urls.first {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    try store.importBackup(from: url)
                    importSuccess = true
                } catch {
                    importErrorMessage = error.localizedDescription
                    importError = true
                }
            }
        case .failure(let error):
            importErrorMessage = error.localizedDescription
            importError = true
        }
    }

    private func handleDocumentsBrowserPick(_ pickedURL: URL) {
        let ext = pickedURL.pathExtension.lowercased()
        if ["png","jpg","jpeg","heic"].contains(ext) {
            previewPayload = PreviewPayload(url: pickedURL)
        } else {
            shareItem = ShareItem(url: pickedURL)
        }
    }

    private func performCleanup() {
        let result = store.cleanUnusedAttachments()
        let sizeInKB = result.freedSpace / 1024
        let sizeInMB = Double(result.freedSpace) / (1024 * 1024)

        if result.deletedCount > 0 {
            if sizeInMB >= 1 {
                cleanupResultMessage = "تم حذف \(result.deletedCount) ملف غير مستخدم\nتم تحرير \(String(format: "%.2f", sizeInMB)) MB"
            } else {
                cleanupResultMessage = "تم حذف \(result.deletedCount) ملف غير مستخدم\nتم تحرير \(sizeInKB) KB"
            }
        } else {
            cleanupResultMessage = "لا توجد ملفات غير مستخدمة للحذف"
        }

        showCleanupResult = true
        updateUnusedAttachmentsCount()
    }

    private func updateUnusedAttachmentsCount() {
        unusedAttachmentsCount = store.countUnusedAttachments()
    }
}

/// مراقبة المدير مباشرةً لتحديث العدّادات أثناء عمليات النقل.
private struct AttachmentSyncStatusRow: View {
    @ObservedObject var manager: AttachmentSyncManager
    @EnvironmentObject private var themeManager: ThemeManager

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("حالة مزامنة المرفقات")
                .foregroundStyle(themeManager.currentTheme.primaryTextColor)
            Text(verbatim: "متزامن: \(manager.summary.synced)")
                .foregroundStyle(themeManager.currentTheme.secondaryTextColor)
            Text(verbatim: "بانتظار الرفع: \(manager.summary.pendingUpload)")
                .foregroundStyle(themeManager.currentTheme.secondaryTextColor)
            Text(verbatim: "بانتظار التنزيل: \(manager.summary.pendingDownload)")
                .foregroundStyle(themeManager.currentTheme.secondaryTextColor)
            Text(verbatim: "غير متوفر: \(manager.summary.unavailable)")
                .foregroundStyle(themeManager.currentTheme.secondaryTextColor)
            if let error = manager.lastError {
                Label("آخر خطأ: \(error.message) — \(error.at.formatted(.dateTime.locale(Locale(identifier: "ar")).day().month().year().hour().minute()))", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(themeManager.currentTheme.highlightColor)
            }
        }
        .font(.subheadline)
        .accessibilityIdentifier("attachmentSyncStatus")
    }
}


private struct UnsyncedAttachmentsView: View {
    @ObservedObject var store: TasksStore
    @ObservedObject var manager: AttachmentSyncManager
    @EnvironmentObject private var themeManager: ThemeManager

    private struct Row: Identifiable {
        let id: String
        let attachment: TaskAttachment
        let taskTitle: String
        let reason: String
    }

    private var rows: [Row] {
        store.pages.flatMap { page in
            page.tasks.flatMap { task in
                task.attachments.compactMap { attachment -> Row? in
                    // .available from state(for:) means locally readable, not necessarily synced.
                    let state = manager.states[attachment.id] ?? manager.state(for: attachment)
                    let reason: String
                    switch state {
                    case .available: return nil
                    case .uploading: reason = "بانتظار الرفع إلى iCloud"
                    case .downloading: reason = "بانتظار التنزيل من iCloud"
                    case .missing:
                        reason = manager.isUsableFile(at: store.resolvedURL(for: attachment))
                            ? "بانتظار الرفع إلى iCloud" : "بانتظار التنزيل من iCloud"
                    case .unavailable: reason = "الملف الأصلي غير متوفر على أي جهاز"
                    case .failed(let message): reason = message
                    }
                    return Row(id: "\(page.id)-\(task.id)-\(attachment.id)",
                               attachment: attachment, taskTitle: task.title, reason: reason)
                }
            }
        }
    }

    var body: some View {
        List {
            if rows.isEmpty {
                ContentUnavailableView("كل المرفقات متزامنة", systemImage: "checkmark.icloud")
                    .foregroundStyle(themeManager.currentTheme.secondaryTextColor)
                    .listRowBackground(themeManager.currentTheme.backgroundColor)
            } else {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.attachment.fileName)
                            .foregroundStyle(themeManager.currentTheme.primaryTextColor)
                        Text(row.taskTitle)
                            .foregroundStyle(themeManager.currentTheme.secondaryTextColor)
                        Text(row.reason)
                            .font(.caption)
                            .foregroundStyle(themeManager.currentTheme.secondaryTextColor)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("unsyncedRow-\(row.attachment.fileName)")
                    .listRowBackground(themeManager.currentTheme.backgroundColor)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(themeManager.currentTheme.backgroundColor)
        .navigationTitle("المرفقات غير المتزامنة")
    }
}
