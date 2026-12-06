import ServiceManagement

/// The system calls Launch at login needs, so tests can substitute a fake and
/// never touch the real login items.
protocol LoginItemService: Sendable {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

/// Launch at login. The system's registration is the only state: nothing is
/// stored in settings.json, so the toggle can never disagree with System
/// Settings → General → Login Items.
struct LoginItem {
    private let service: any LoginItemService

    init(service: any LoginItemService = SMAppService.mainApp) {
        self.service = service
    }

    var isEnabled: Bool { service.status == .enabled }

    /// The user has to allow the app in System Settings before it will launch.
    var needsApproval: Bool { service.status == .requiresApproval }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try service.register()
        } else {
            try service.unregister()
        }
    }
}
