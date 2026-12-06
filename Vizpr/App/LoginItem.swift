import ServiceManagement

/// The SMAppService calls that Launch at login needs, so tests can substitute a fake and
/// never touch the real login items.
protocol LoginItemService: Sendable {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

/// Launch at login. The system's registration is the only state: nothing is
/// stored in settings.json. The toggle re-reads the system status when it
/// appears, after each change and whenever Vizpr becomes active, so it follows
/// System Settings → General → Login Items.
struct LoginItem {
    private let service: any LoginItemService

    init(service: any LoginItemService = SMAppService.mainApp) {
        self.service = service
    }

    var status: SMAppService.Status { service.status }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try service.register()
        } else {
            try service.unregister()
        }
    }
}

/// What the Launch at login row shows for a system status and the last error.
struct LoginItemDisplay: Equatable {
    /// On while registered, including while the user still has to approve it.
    let isOn: Bool
    /// The user has to allow the app in System Settings before it will launch.
    let needsApproval: Bool
    let errorMessage: String?

    init(status: SMAppService.Status, lastError: Error?) {
        isOn = status == .enabled || status == .requiresApproval
        needsApproval = status == .requiresApproval
        errorMessage = Self.message(for: lastError)
    }

    /// A launch denied by the user is not an error to report: the approval
    /// caption already explains it.
    private static func message(for error: Error?) -> String? {
        guard let error else { return nil }
        let nsError = error as NSError
        if nsError.domain == SMAppServiceErrorDomain, nsError.code == kSMErrorLaunchDeniedByUser {
            return nil
        }
        return "Couldn't change launch at login: \(error.localizedDescription)"
    }
}
