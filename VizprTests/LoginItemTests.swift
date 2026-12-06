import ServiceManagement
import Testing
@testable import Vizpr

@Suite("LoginItem")
struct LoginItemTests {

    private final class FakeService: LoginItemService, @unchecked Sendable {
        struct Failure: Error {}
        var status: SMAppService.Status
        var registerError: Error?
        var unregisterError: Error?
        private(set) var registerCalls = 0
        private(set) var unregisterCalls = 0

        init(status: SMAppService.Status = .notRegistered) { self.status = status }

        func register() throws {
            registerCalls += 1
            if let registerError { throw registerError }
            status = .enabled
        }

        func unregister() throws {
            unregisterCalls += 1
            if let unregisterError { throw unregisterError }
            status = .notRegistered
        }
    }

    @Test("Enabling registers the app")
    func enableRegisters() throws {
        let service = FakeService()
        let item = LoginItem(service: service)
        try item.setEnabled(true)
        #expect(service.registerCalls == 1)
        #expect(service.unregisterCalls == 0)
        #expect(item.isEnabled)
    }

    @Test("Disabling unregisters the app")
    func disableUnregisters() throws {
        let service = FakeService(status: .enabled)
        let item = LoginItem(service: service)
        try item.setEnabled(false)
        #expect(service.unregisterCalls == 1)
        #expect(service.registerCalls == 0)
        #expect(!item.isEnabled)
    }

    @Test("A failing register leaves the item disabled and throws")
    func registerFailure() {
        let service = FakeService()
        service.registerError = FakeService.Failure()
        let item = LoginItem(service: service)
        #expect(throws: FakeService.Failure.self) { try item.setEnabled(true) }
        #expect(!item.isEnabled)
    }

    @Test("A failing unregister throws and leaves the item enabled")
    func unregisterFailure() {
        let service = FakeService(status: .enabled)
        service.unregisterError = FakeService.Failure()
        let item = LoginItem(service: service)
        #expect(throws: FakeService.Failure.self) { try item.setEnabled(false) }
        #expect(item.isEnabled)
    }

    @Test("Requires-approval is reported as needing approval, not as enabled")
    func requiresApproval() {
        let item = LoginItem(service: FakeService(status: .requiresApproval))
        #expect(item.needsApproval)
        #expect(!item.isEnabled)
    }

    @Test("Only the enabled status counts as enabled")
    func statusMapping() {
        for status: SMAppService.Status in [.notRegistered, .notFound, .requiresApproval] {
            #expect(!LoginItem(service: FakeService(status: status)).isEnabled)
        }
        #expect(LoginItem(service: FakeService(status: .enabled)).isEnabled)
        #expect(!LoginItem(service: FakeService(status: .enabled)).needsApproval)
    }
}
