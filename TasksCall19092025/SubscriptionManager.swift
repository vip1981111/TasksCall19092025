//
//  SubscriptionManager.swift
//  TasksCall19092025 (أنجز)
//
//  نظام الاشتراكات — شهري + سنوي + مدى الحياة
//

import SwiftUI
import Combine
import StoreKit

// MARK: - معرفات المنتجات
struct SubscriptionProducts {
    // ⚠️ غيّر هذه المعرفات حسب ما تعرّفه في App Store Connect
    static let monthlyID = "com.MHD.TasksCall19092025.premium.monthly"
    static let yearlyID = "com.MHD.TasksCall19092025.premium.yearly"
    static let lifetimeID = "com.MHD.TasksCall19092025.premium.lifetime"

    static let allIDs: Set<String> = [monthlyID, yearlyID, lifetimeID]
}

// MARK: - نوع الخطة
enum PlanType: String, Identifiable {
    case monthly = "شهري"
    case yearly = "سنوي"
    case lifetime = "مدى الحياة"

    var id: String { rawValue }

    /// شارة ثابتة لا تعتمد على الأسعار. نسبة توفير السنوي تُحسب من أسعار المتجر
    /// الفعلية في SubscriptionManager.yearlySavingsPercent (لا رقم ثابت يخالف السعر).
    var badge: String? {
        switch self {
        case .monthly: return nil
        case .yearly: return nil
        case .lifetime: return "الأفضل قيمة"
        }
    }

    var icon: String {
        switch self {
        case .monthly: return "calendar"
        case .yearly: return "star.fill"
        case .lifetime: return "crown.fill"
        }
    }
}

/// نتيجة محاولة الشراء — ثلاث حالات متمايزة بدل Bool
enum PurchaseOutcome {
    case success
    case pending      // بانتظار موافقة ولي الأمر أو مصادقة البنك
    case cancelled    // المستخدم ألغى
    case failed       // خطأ فعلي، والرسالة في errorMessage
}

// MARK: - مدير الاشتراكات
@MainActor
final class SubscriptionManager: ObservableObject {
    @Published var products: [Product] = []
    @Published var purchasedProductIDs: Set<String> = []
    @Published var isLoading: Bool = false
    @Published var errorMessage: String? = nil
    @Published var infoMessage: String? = nil

    var isPremium: Bool {
        !purchasedProductIDs.isEmpty || TrialService.shared.isTrialActive
    }

    /// هل المستخدم في فترة تجربة PRO 7 أيام
    var isSevenDayTrialActive: Bool {
        TrialService.shared.isTrialActive
    }

    /// هل الإعلانات مخفية مؤقتاً (من إعلان المكافأة)
    var isAdFreeFromReward: Bool {
        guard let until = adFreeUntil else { return false }
        return Date() < until
    }

    /// الوقت المتبقي لإخفاء الإعلانات (نص مقروء)
    var adFreeRemainingText: String? {
        guard let until = adFreeUntil, Date() < until else { return nil }
        let remaining = until.timeIntervalSince(Date())
        let hours = Int(remaining) / 3600
        let minutes = (Int(remaining) % 3600) / 60
        if hours > 0 { return "متبقي \(hours) ساعة و\(minutes) دقيقة" }
        return "متبقي \(minutes) دقيقة"
    }

    // MARK: - تخزين وقت إخفاء الإعلانات
    @Published var adFreeUntil: Date? {
        didSet {
            if let date = adFreeUntil {
                UserDefaults.standard.set(date.timeIntervalSince1970, forKey: "adFreeUntil")
            } else {
                UserDefaults.standard.removeObject(forKey: "adFreeUntil")
            }
        }
    }

    /// تفعيل إخفاء الإعلانات لمدة ساعتين
    // MARK: - عرض الاشتراك بعد الإنجاز
    /// يُفعَّل مرة واحدة فقط بعد أن يُنجز المستخدم غير المشترك عدداً من المهام.
    /// ContentView يراقبه ويعرض PaywallView ثم يعيده false.
    @Published var showUpsellPaywall: Bool = false
    static let upsellAfterCompletions = 5
    private let upsellCountKey = "upsell.completedTasksCount"
    private let upsellShownKey = "upsell.paywallShown"

    /// تُستدعى عند إنجاز مهمة. تعيد true إذا ستُعرض شاشة الاشتراك الآن
    /// (ليتجنّب المستدعي عرض إعلان بيني في نفس اللحظة).
    @discardableResult
    func registerTaskCompletion() -> Bool {
        guard !isPremium else { return false }
        // اختبارات الواجهة تعطّلها حتى لا تغطي الشاشة أثناء الاختبار
        guard ProcessInfo.processInfo.environment["UITEST_DISABLE_UPSELL"] != "1" else { return false }
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: upsellShownKey) else { return false }
        let count = defaults.integer(forKey: upsellCountKey) + 1
        defaults.set(count, forKey: upsellCountKey)
        guard count >= Self.upsellAfterCompletions else { return false }
        defaults.set(true, forKey: upsellShownKey)
        showUpsellPaywall = true
        return true
    }

    // MARK: - التجربة المجانية من المتجر (Introductory Offer)
    /// المنتجات التي يحق للمستخدم فيها العرض التمهيدي (يحددها المتجر لا التطبيق)
    @Published var introEligibleProductIDs: Set<String> = []

    /// نص التجربة المجانية إن كان للمنتج عرض تجربة مجانية والمستخدم مؤهل له.
    /// مثال: "7 أيام مجاناً". لا يظهر شيء إن لم يُضف العرض في App Store Connect.
    func freeTrialText(for product: Product) -> String? {
        guard introEligibleProductIDs.contains(product.id),
              let offer = product.subscription?.introductoryOffer,
              offer.paymentMode == .freeTrial else { return nil }
        let period = offer.period
        switch period.unit {
        case .day:
            return period.value == 1 ? "يوم مجاناً" : "\(period.value) أيام مجاناً"
        case .week:
            let days = period.value * 7
            return "\(days) أيام مجاناً"
        case .month:
            return period.value == 1 ? "شهر مجاناً" : "\(period.value) أشهر مجاناً"
        case .year:
            return "سنة مجاناً"
        @unknown default:
            return nil
        }
    }

    /// يقرأ أهلية العرض التمهيدي لكل اشتراك متجدد
    private func refreshIntroEligibility() async {
        var eligible: Set<String> = []
        for product in products {
            guard let subscription = product.subscription,
                  subscription.introductoryOffer != nil else { continue }
            if await subscription.isEligibleForIntroOffer {
                eligible.insert(product.id)
            }
        }
        introEligibleProductIDs = eligible
    }

    // MARK: - نسبة توفير السنوي (محسوبة من أسعار المتجر)
    /// مقارنة سعر السنوي بسعر 12 شهراً. nil إن لم تتحمل الأسعار أو لا توفير.
    var yearlySavingsPercent: Int? {
        guard let monthly = monthlyProduct, let yearly = yearlyProduct else { return nil }
        let twelveMonths = NSDecimalNumber(decimal: monthly.price).doubleValue * 12
        let yearlyPrice = NSDecimalNumber(decimal: yearly.price).doubleValue
        guard twelveMonths > 0, yearlyPrice < twelveMonths else { return nil }
        let percent = Int(((twelveMonths - yearlyPrice) / twelveMonths * 100).rounded(.down))
        return percent >= 5 ? percent : nil
    }

    /// الشارة المعروضة على بطاقة الخطة
    func badge(for type: PlanType) -> String? {
        if type == .yearly, let percent = yearlySavingsPercent {
            return "وفّر \(percent)%"
        }
        return type.badge
    }

    func activateAdFreeReward() {
        adFreeUntil = Date().addingTimeInterval(2 * 60 * 60) // ساعتين
    }

    /// تفعيل تجربة PRO لمدة 7 أيام (آمنة — Keychain)
    func activateSevenDayTrial() {
        TrialService.shared.claimTrial()
        objectWillChange.send()
    }

    var monthlyProduct: Product? {
        products.first { $0.id == SubscriptionProducts.monthlyID }
    }
    var yearlyProduct: Product? {
        products.first { $0.id == SubscriptionProducts.yearlyID }
    }
    var lifetimeProduct: Product? {
        products.first { $0.id == SubscriptionProducts.lifetimeID }
    }

    private var transactionListener: Task<Void, Never>?

    init() {
        // تحميل وقت إخفاء الإعلانات المحفوظ
        if let ts = UserDefaults.standard.object(forKey: "adFreeUntil") as? Double {
            self.adFreeUntil = Date(timeIntervalSince1970: ts)
        }

        transactionListener = listenForTransactions()
        Task {
            await loadProducts()
            await updatePurchasedProducts()
        }
    }

    deinit {
        transactionListener?.cancel()
    }

    // MARK: - تحميل المنتجات
    func loadProducts() async {
        isLoading = true
        errorMessage = nil
        do {
            let storeProducts = try await Product.products(for: SubscriptionProducts.allIDs)
            products = storeProducts.sorted { $0.price < $1.price }
            await refreshIntroEligibility()
            isLoading = false
        } catch {
            errorMessage = "تعذر تحميل خطط الاشتراك"
            isLoading = false
        }
    }

    // MARK: - شراء منتج
    func purchase(_ product: Product) async -> PurchaseOutcome {
        isLoading = true
        errorMessage = nil
        infoMessage = nil
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try checkVerified(verification)
                await transaction.finish()
                // مصدر الحقيقة الوحيد — يحترم revocationDate ولا نضيف يدوياً
                await updatePurchasedProducts()
                isLoading = false
                if transaction.revocationDate != nil {
                    errorMessage = "تم استرجاع هذه العملية."
                    return .failed
                }
                return .success
            case .userCancelled:
                errorMessage = nil
                infoMessage = nil
                isLoading = false
                return .cancelled
            case .pending:
                infoMessage = "طلبك بانتظار الموافقة. سيُفعّل الاشتراك تلقائياً فور اعتمادها."
                isLoading = false
                return .pending
            @unknown default:
                errorMessage = "تعذّر إتمام العملية."
                isLoading = false
                return .failed
            }
        } catch {
            errorMessage = "فشلت عملية الشراء"
            isLoading = false
            return .failed
        }
    }

    // MARK: - استعادة المشتريات
    func restorePurchases() async {
        isLoading = true
        errorMessage = nil
        do {
            // مزامنة مع سيرفر Apple للتأكد من آخر حالة
            try await AppStore.sync()
        } catch {
            #if DEBUG
            NSLog("⚠️ AppStore.sync failed: \(error.localizedDescription)")
            #endif
        }
        await updatePurchasedProducts()
        isLoading = false
        if purchasedProductIDs.isEmpty {
            errorMessage = "لم يتم العثور على مشتريات سابقة"
        }
    }

    /// يُعيد قراءة الاستحقاقات من App Store ويحدّث ما يعتمد على الوقت.
    /// تُستدعى عند عودة التطبيق للواجهة.
    func refreshEntitlements() async {
        await updatePurchasedProducts()
        // مكافأة إخفاء الإعلانات المنتهية تُصفّر صراحةً
        if let until = adFreeUntil, Date() >= until {
            adFreeUntil = nil
        }
        // حالة التجربة زمنية وليست @Published — أبلغ الواجهة صراحةً
        objectWillChange.send()
    }

    // MARK: - تحديث المشتريات
    func updatePurchasedProducts() async {
        var purchased: Set<String> = []

        for await result in Transaction.currentEntitlements {
            if let transaction = try? checkVerified(result) {
                // تأكد إن المعاملة ما تم إلغاؤها أو استرجاعها
                if transaction.revocationDate == nil {
                    purchased.insert(transaction.productID)
                }
            }
        }

        purchasedProductIDs = purchased
    }

    // MARK: - الاستماع للمعاملات
    private func listenForTransactions() -> Task<Void, Never> {
        Task.detached { [weak self] in
            guard let self else { return }
            for await result in Transaction.updates {
                if let transaction = try? self.checkVerified(result) {
                    let productID = transaction.productID
                    let isRevoked = transaction.revocationDate != nil
                    await MainActor.run {
                        if isRevoked {
                            self.purchasedProductIDs.remove(productID)
                        } else {
                            self.purchasedProductIDs.insert(productID)
                        }
                    }
                    await transaction.finish()
                }
            }
        }
    }

    nonisolated private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            throw StoreError.failedVerification
        case .verified(let safe):
            return safe
        }
    }

    enum StoreError: Error {
        case failedVerification
    }
}

// MARK: - مميزات PRO
struct PremiumFeatures {
    static let features: [(icon: String, title: String, description: String)] = [
        ("paintbrush.fill", "ثيمات حصرية", "3 ثيمات إضافية لتخصيص تطبيقك"),
        ("nosign", "بدون إعلانات", "تجربة نظيفة بدون أي إعلانات"),
        ("externaldrive.fill", "نسخ احتياطي وتصدير", "تصدير بياناتك ومرفقاتك بالكامل"),
        ("crown.fill", "دعم التطوير", "ساهم في تطوير وتحسين التطبيق"),
    ]
}

// MARK: - شاشة الاشتراك (Paywall) — احترافية
struct PaywallView: View {
    @EnvironmentObject var subscriptionManager: SubscriptionManager
    @Environment(\.dismiss) private var dismiss
    @State private var selectedPlan: String = SubscriptionProducts.yearlyID

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // العنوان
                    headerSection

                    // المميزات
                    featuresSection

                    // خطط الاشتراك
                    plansSection

                    // زرار الشراء
                    purchaseButton

                    // استعادة المشتريات
                    restoreButton

                    // ملاحظات قانونية
                    legalSection
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
            .background(
                LinearGradient(
                    colors: [Color.blue.opacity(0.05), Color.purple.opacity(0.05)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") { dismiss() }
                }
            }
            .task {
                if subscriptionManager.products.isEmpty {
                    await subscriptionManager.loadProducts()
                }
            }
        }
        // لا إعلان بيني لدقيقتين بعد إغلاق هذه الشاشة، من أي مكان فُتحت منه
        .onAppear { PaywallAdCooldown.markClosed() }
        .onDisappear { PaywallAdCooldown.markClosed() }
    }

    // MARK: - العنوان
    private var headerSection: some View {
        VStack(spacing: 12) {
            Image(systemName: "crown.fill")
                .font(.system(size: 50))
                .foregroundStyle(
                    LinearGradient(
                        colors: [.orange, .yellow],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .padding(.top, 20)

            Text("أنجز PRO")
                .font(.largeTitle)
                .fontWeight(.bold)

            Text("أطلق العنان لإنتاجيتك")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - المميزات
    private var featuresSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(PremiumFeatures.features, id: \.title) { feature in
                HStack(spacing: 14) {
                    Image(systemName: feature.icon)
                        .font(.title3)
                        .foregroundStyle(.blue)
                        .frame(width: 30)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(feature.title)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                        Text(feature.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.secondary.opacity(0.06))
        )
    }

    // MARK: - خطط الاشتراك
    private var plansSection: some View {
        VStack(spacing: 10) {
            // شهري — من المتجر أو افتراضي
            if let monthly = subscriptionManager.monthlyProduct {
                planCard(product: monthly, type: .monthly)
            } else if !subscriptionManager.isLoading {
                defaultPlanCard(title: "شهري", price: "$1.99/شهر", id: SubscriptionProducts.monthlyID, type: .monthly)
            }

            // سنوي — من المتجر أو افتراضي
            if let yearly = subscriptionManager.yearlyProduct {
                planCard(product: yearly, type: .yearly)
            } else if !subscriptionManager.isLoading {
                defaultPlanCard(title: "سنوي", price: "$9.99/سنة", id: SubscriptionProducts.yearlyID, type: .yearly)
            }

            // مدى الحياة — من المتجر أو افتراضي
            if let lifetime = subscriptionManager.lifetimeProduct {
                planCard(product: lifetime, type: .lifetime)
            } else if !subscriptionManager.isLoading {
                defaultPlanCard(title: "مدى الحياة", price: "$19.99", id: SubscriptionProducts.lifetimeID, type: .lifetime)
            }
        }
    }

    private func planCard(product: Product, type: PlanType) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                selectedPlan = product.id
            }
        } label: {
            HStack {
                Image(systemName: type.icon)
                    .font(.title2)
                    .foregroundStyle(selectedPlan == product.id ? .white : .blue)
                    .frame(width: 36)

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(type.rawValue)
                            .font(.headline)
                        if let badge = subscriptionManager.badge(for: type) {
                            Text(badge)
                                .font(.caption2)
                                .fontWeight(.bold)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.orange)
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                        }
                    }
                    Text(product.displayPrice + (type == .lifetime ? "" : type == .yearly ? "/سنة" : "/شهر"))
                        .font(.subheadline)
                        .foregroundStyle(selectedPlan == product.id ? .white.opacity(0.8) : .secondary)
                    if let trial = subscriptionManager.freeTrialText(for: product) {
                        Text("\(trial)، ثم يتجدد تلقائياً")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(selectedPlan == product.id ? .white : .green)
                    }
                }

                Spacer()

                Image(systemName: selectedPlan == product.id ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(selectedPlan == product.id ? .white : .secondary)
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(selectedPlan == product.id
                          ? LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)
                          : LinearGradient(colors: [Color.secondary.opacity(0.08)], startPoint: .leading, endPoint: .trailing)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(selectedPlan == product.id ? Color.clear : Color.secondary.opacity(0.2), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func defaultPlanCard(title: String, price: String, id: String, type: PlanType) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                selectedPlan = id
            }
        } label: {
            HStack {
                Image(systemName: type.icon)
                    .font(.title2)
                    .foregroundStyle(selectedPlan == id ? .white : .blue)
                    .frame(width: 36)

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(title)
                            .font(.headline)
                        if let badge = subscriptionManager.badge(for: type) {
                            Text(badge)
                                .font(.caption2)
                                .fontWeight(.bold)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.orange)
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                        }
                    }
                    Text(price)
                        .font(.subheadline)
                        .foregroundStyle(selectedPlan == id ? .white.opacity(0.8) : .secondary)
                }

                Spacer()

                Image(systemName: selectedPlan == id ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(selectedPlan == id ? .white : .secondary)
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(selectedPlan == id
                          ? LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing)
                          : LinearGradient(colors: [Color.secondary.opacity(0.08)], startPoint: .leading, endPoint: .trailing)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(selectedPlan == id ? Color.clear : Color.secondary.opacity(0.2), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - زرار الشراء
    /// "ابدأ التجربة المجانية" إن كانت الخطة المختارة فيها تجربة مجانية للمستخدم
    private var purchaseButtonTitle: String {
        if let product = subscriptionManager.products.first(where: { $0.id == selectedPlan }),
           subscriptionManager.freeTrialText(for: product) != nil {
            return "ابدأ التجربة المجانية"
        }
        return "اشترك الآن"
    }

    private var purchaseButton: some View {
        VStack(spacing: 8) {
            Button {
                Task {
                    if let product = subscriptionManager.products.first(where: { $0.id == selectedPlan }) {
                        switch await subscriptionManager.purchase(product) {
                        case .success: dismiss()
                        case .pending, .cancelled, .failed: break   // الرسالة معروضة أسفل الزر
                        }
                    } else if subscriptionManager.products.isEmpty {
                        // المنتجات لم تتحمل — حاول تحميلها مرة أخرى
                        await subscriptionManager.loadProducts()
                        if subscriptionManager.products.isEmpty {
                            subscriptionManager.errorMessage = "تعذر الاتصال بالمتجر. تأكد من اتصالك بالإنترنت وحاول مرة أخرى."
                        } else if let product = subscriptionManager.products.first(where: { $0.id == selectedPlan }) {
                            switch await subscriptionManager.purchase(product) {
                            case .success: dismiss()
                            case .pending, .cancelled, .failed: break   // الرسالة معروضة أسفل الزر
                            }
                        }
                    }
                }
            } label: {
                Group {
                    if subscriptionManager.isLoading {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(.white)
                    } else {
                        Text(purchaseButtonTitle)
                            .font(.headline)
                            .fontWeight(.bold)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(
                    LinearGradient(
                        colors: [.blue, .purple],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(subscriptionManager.isLoading)

            // رسالة الخطأ
            if let error = subscriptionManager.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            if let info = subscriptionManager.infoMessage {
                Text(info)
                    .font(.caption)
                    .foregroundStyle(.blue)
                    .multilineTextAlignment(.center)
            }
        }
    }

    // MARK: - استعادة المشتريات
    private var restoreButton: some View {
        Button {
            Task {
                await subscriptionManager.restorePurchases()
                if subscriptionManager.isPremium {
                    dismiss()
                }
            }
        } label: {
            Text("استعادة المشتريات")
                .font(.subheadline)
                .foregroundStyle(.blue)
        }
    }

    // MARK: - ملاحظات قانونية
    private var legalSection: some View {
        VStack(spacing: 12) {
            // معلومات الاشتراك المطلوبة من Apple
            VStack(spacing: 4) {
                Text("معلومات الاشتراك")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)

                Text("• الاشتراك يتجدد تلقائياً ما لم يتم إلغاؤه قبل 24 ساعة من انتهاء الفترة الحالية")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Text("• يتم خصم المبلغ من حساب iTunes عند تأكيد الشراء")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Text("• يمكنك إدارة أو إلغاء الاشتراك من إعدادات الجهاز > Apple ID > الاشتراكات")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            // روابط قانونية واضحة وبارزة
            HStack(spacing: 16) {
                Link(destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!) {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text")
                            .font(.caption)
                        Text("شروط الاستخدام")
                            .font(.caption)
                            .fontWeight(.medium)
                    }
                    .foregroundStyle(.blue)
                }

                Text("·")
                    .foregroundStyle(.secondary)

                Link(destination: URL(string: "https://vip1981111.github.io/anjaz-support/privacy.html")!) {
                    HStack(spacing: 4) {
                        Image(systemName: "hand.raised.fill")
                            .font(.caption)
                        Text("سياسة الخصوصية")
                            .font(.caption)
                            .fontWeight(.medium)
                    }
                    .foregroundStyle(.blue)
                }
            }

            Text("بالمتابعة، فإنك توافق على شروط الاستخدام وسياسة الخصوصية")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 8)
    }
}
