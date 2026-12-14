import AppIntents
import SwiftUI

@main
struct FinancasApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var lockManager: LockManager
    @State private var accountManager: AccountManager
    @State private var incomeStore: IncomeStore
    @State private var expenseStore: ExpenseStore
    @State private var cardStore: CardStore
    @State private var suggestionStore: SuggestionStore
    @State private var avatarStore: AvatarStore
    @State private var reminders: ReminderScheduler
    @State private var navigation: AppNavigation

    init() {
        let lock = LockManager(authenticator: BiometricAuthenticator(), pinStore: KeychainPINStore())
        let config: SupabaseConfig
        do {
            config = try SupabaseConfig(info: Bundle.main.infoDictionary ?? [:])
        } catch {
            fatalError("Configure Config/Secrets.xcconfig com a URL e a chave do Supabase.")
        }

        let client = SupabaseClientFactory.make(config: config)
        let incomes = IncomeStore(service: SupabaseIncomeService(client: client))
        let expenses = ExpenseStore(service: SupabaseExpenseService(client: client))
        AppDependencyManager.shared.add(dependency: expenses)
        let suggestions = SuggestionStore(service: SupabaseSuggestionService(client: client), expenses: expenses)
        AppDependencyManager.shared.add(dependency: suggestions)
        let cards = CardStore(service: SupabaseCardService(client: client))
        let scheduler = ReminderScheduler(center: SystemReminderCenter())
        let navigation = AppNavigation()
        AppDependencyManager.shared.add(dependency: navigation)

        _lockManager = State(initialValue: lock)
        _incomeStore = State(initialValue: incomes)
        _expenseStore = State(initialValue: expenses)
        _cardStore = State(initialValue: cards)
        _suggestionStore = State(initialValue: suggestions)
        _reminders = State(initialValue: scheduler)
        _navigation = State(initialValue: navigation)
        let account = AccountManager(
            service: SupabaseAccountService(client: client),
            devicePINPresence: { lock.refreshPINPresence() },
            onAuthenticated: { lock.beginAfterAccountLogin() },
            onSignedOut: {
                lock.resetForSignOut()
                incomes.reset()
                expenses.reset()
                suggestions.reset()
                cards.reset()
                navigation.reset()
                Task { await scheduler.reset() }
            }
        )
        _accountManager = State(initialValue: account)
        _avatarStore = State(initialValue: AvatarStore(
            service: SupabaseAvatarService(client: client),
            cache: .standard
        ) { version throws(AccountError) in
            try await account.updateAvatarVersion(version)
        })
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(lockManager)
                .environment(accountManager)
                .environment(incomeStore)
                .environment(expenseStore)
                .environment(cardStore)
                .environment(suggestionStore)
                .environment(avatarStore)
                .environment(reminders)
                .environment(appDelegate.router)
                .environment(navigation)
                .task { await accountManager.start() }
                .onOpenURL { url in
                    Task { await accountManager.handle(url: url) }
                }
        }
        .backgroundTask(.appRefresh(ReminderConstants.refreshTaskID)) {
            await refreshReminders()
        }
    }

    @MainActor
    private func refreshReminders() async {
        BackgroundRefresh.schedule()
        await BackgroundReminderRefresh.run(hasSession: { await accountManager.hasSession() }, incomes: incomeStore, expenses: expenseStore) { items in
            await reminders.reschedule(items: items, settings: incomeStore.snapshot.settings, clearingDelivered: false)
        }
    }
}
