import Combine
import Foundation

struct LocalSignOutCompleted: Error {}

@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var status: AccountStatus
    @Published private(set) var session: AccountSession? {
        didSet {
            if oldValue != session { accountGeneration &+= 1 }
        }
    }
    @Published private(set) var isOperationInProgress = false
    @Published var message: String?
    @Published private(set) var outstandingLegalDocuments: [LegalDocument] = []
    @Published private(set) var privacy = ProfilePrivacySettings()
    private var authenticationService: (any AuthenticationService)?
    private var legalAcceptanceService: (any LegalAcceptanceService)?
    private var accountDeletionService: (any AccountDeletionService)?
    private(set) var accountGeneration = 0
    private var restoreRequestID: UUID?

    init(
        status: AccountStatus = .restoring,
        session: AccountSession? = nil,
        authenticationService: (any AuthenticationService)? = nil,
        legalAcceptanceService: (any LegalAcceptanceService)? = nil,
        accountDeletionService: (any AccountDeletionService)? = nil
    ) {
        self.status = status
        self.session = session
        self.authenticationService = authenticationService
        self.legalAcceptanceService = legalAcceptanceService
        self.accountDeletionService = accountDeletionService
    }

    var isDemoMode: Bool { status == .demo }
    var isGuestMode: Bool { session?.isGuest == true }

    var isAuthenticated: Bool {
        status == .authenticated || status == .needsOnboarding || status == .needsLegalAcceptance || status == .guest
    }

    var isAuthenticationConfigured: Bool { authenticationService?.isConfigured == true }
    var usesDemoAuthenticationService: Bool { authenticationService?.isDemoMode == true }

    func updateServices(
        authenticationService: any AuthenticationService,
        legalAcceptanceService: any LegalAcceptanceService,
        accountDeletionService: any AccountDeletionService
    ) {
        self.authenticationService = authenticationService
        self.legalAcceptanceService = legalAcceptanceService
        self.accountDeletionService = accountDeletionService
        accountGeneration &+= 1
    }

    func restoreAccountSession() async throws -> (session: AccountSession?, generation: Int) {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        let generation = accountGeneration
        let requestID = UUID()
        restoreRequestID = requestID
        defer {
            if restoreRequestID == requestID { restoreRequestID = nil }
        }
        do {
            let restored = try await authenticationService.restoreSession()
            guard accountGeneration == generation, restoreRequestID == requestID,
                  !Task.isCancelled else { throw CancellationError() }
            session = restored
            return (restored, accountGeneration)
        } catch {
            guard accountGeneration == generation, restoreRequestID == requestID,
                  !Task.isCancelled else { throw CancellationError() }
            throw error
        }
    }

    @discardableResult
    func signInAnonymously() async throws -> AccountSession {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        let anonymousSession = try await authenticationService.signInAnonymously()
        session = anonymousSession
        message = nil
        status = .needsOnboarding
        return anonymousSession
    }

    @discardableResult
    func addEmailToGuestAccount(email: String, password: String) async throws -> AccountSession {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        let upgradedSession = try await authenticationService.addEmailToGuestAccount(email: email, password: password)
        session = upgradedSession
        return upgradedSession
    }

    @discardableResult
    func signUp(email: String, password: String) async throws -> AccountSession {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        let signedUp = try await authenticationService.signUp(email: email, password: password)
        session = signedUp
        return signedUp
    }

    func resendConfirmation(email: String) async throws {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        try await authenticationService.resendConfirmation(email: email)
    }

    func hasRestorableSession() async throws -> Bool {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        guard let ownerID = session?.userID else { return false }
        let generation = accountGeneration
        let restored = try await authenticationService.restoreSession()
        guard accountGeneration == generation else { throw CancellationError() }
        return restored?.userID == ownerID
    }

    @discardableResult
    func signIn(email: String, password: String) async throws -> AccountSession {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        let signedIn = try await authenticationService.signIn(email: email, password: password)
        session = signedIn
        return signedIn
    }

    @discardableResult
    func signInWithApple(identityToken: String, nonce: String) async throws -> AccountSession {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        let signedIn = try await authenticationService.signInWithApple(identityToken: identityToken, nonce: nonce)
        session = signedIn
        return signedIn
    }

    func requestPasswordReset(email: String) async throws {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        try await authenticationService.requestPasswordReset(email: email)
    }

    func handleAuthCallback(_ url: URL) async throws -> Int {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        let generation = accountGeneration
        let callbackSession = try await authenticationService.handleAuthCallback(url)
        guard accountGeneration == generation, !Task.isCancelled else { throw CancellationError() }
        session = callbackSession
        return accountGeneration
    }

    func updatePassword(_ password: String) async throws {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        try await authenticationService.updatePassword(password)
    }

#if DEBUG
    @discardableResult
    func enterDemoAuthentication() async throws -> UserProfile {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        let profile = try await authenticationService.signInDemo()
        session = nil
        message = nil
        status = .demo
        return profile
    }
#endif

    @discardableResult
    func signOut() async throws -> Bool {
        guard let authenticationService else { throw LiftRankServiceError.configurationMissing }
        accountGeneration &+= 1
        let generation = accountGeneration
        do {
            try await authenticationService.signOut()
        } catch is LocalSignOutCompleted {
            guard generation == accountGeneration else { return false }
            message = "Signed out on this device. Sign-out on other devices could not be confirmed."
        } catch {
            guard generation == accountGeneration else { return false }
            throw error
        }
        return generation == accountGeneration
    }

    @discardableResult
    func deleteAuthenticatedAccount(appleAuthorizationCode: String? = nil) async throws -> Bool {
        guard isAuthenticated, !isDemoMode else { throw LiftRankServiceError.permissionDenied }
        guard let ownerID = session?.userID else { throw LiftRankServiceError.sessionExpired }
        guard let accountDeletionService else { throw LiftRankServiceError.configurationMissing }
        let generation = accountGeneration
        do {
            try await accountDeletionService.deleteAccount(ownerID: ownerID, appleAuthorizationCode: appleAuthorizationCode)
        } catch {
            guard generation == accountGeneration, isAuthenticated else { return false }
            throw error
        }
        return generation == accountGeneration && isAuthenticated
    }

    @discardableResult
    func refreshLegalAcceptanceStatus() async throws -> [LegalDocument] {
        guard let legalAcceptanceService else { throw LiftRankServiceError.configurationMissing }
        guard let userID = session?.userID else { throw LiftRankServiceError.sessionExpired }
        let generation = accountGeneration
        let accepted = try await legalAcceptanceService.acceptances()
        guard session?.userID == userID, accountGeneration == generation else { throw LiftRankServiceError.sessionExpired }
        let acceptedKeys = Set(accepted.map { "\($0.documentKind):\($0.documentVersion)" })
        let outstanding = LegalDocument.current.filter {
            !acceptedKeys.contains("\($0.kind.rawValue):\($0.version)")
        }
        outstandingLegalDocuments = outstanding
        status = outstanding.isEmpty ? (session?.isGuest == true ? .guest : .authenticated) : .needsLegalAcceptance
        return outstanding
    }

    func acceptCurrentLegalDocuments() async throws {
        guard isAuthenticated, !isDemoMode else { throw LiftRankServiceError.permissionDenied }
        guard let legalAcceptanceService else { throw LiftRankServiceError.configurationMissing }
        try await legalAcceptanceService.accept(documents: LegalDocument.current)
        try await refreshLegalAcceptanceStatus()
    }

    func transition(to status: AccountStatus) {
        self.status = status
    }

    func updateSession(_ session: AccountSession?) {
        self.session = session
    }

    func updateOutstandingLegalDocuments(_ documents: [LegalDocument]) {
        outstandingLegalDocuments = documents
    }

    func updatePrivacy(_ privacy: ProfilePrivacySettings) {
        self.privacy = privacy
    }

    @discardableResult
    func beginOperation() -> Bool {
        guard !isOperationInProgress else { return false }
        isOperationInProgress = true
        accountGeneration &+= 1
        message = nil
        return true
    }

    func endOperation() {
        isOperationInProgress = false
    }

    func clearRemoteAccountState() {
        if session == nil { accountGeneration &+= 1 }
        session = nil
        outstandingLegalDocuments = []
    }
}
