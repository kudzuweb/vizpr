import Foundation
import ServiceManagement
import Testing
@testable import Vizpr

@Suite("LoginItem")
struct LoginItemTests {

    private final class FakeService: LoginItemService, @unchecked Sendable {
        var status: SMAppService.Status
        private(set) var registerCalls = 0
        private(set) var unregisterCalls = 0

        init(status: SMAppService.Status = .notRegistered) { self.status = status }

        func register() throws {
            registerCalls += 1
            status = .enabled
        }

        func unregister() throws {
            unregisterCalls += 1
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
    }

    @Test("Disabling unregisters the app")
    func disableUnregisters() throws {
        let service = FakeService(status: .enabled)
        let item = LoginItem(service: service)
        try item.setEnabled(false)
        #expect(service.unregisterCalls == 1)
        #expect(service.registerCalls == 0)
    }

    @Test("Display follows the system status when there is no error", arguments: [
        (SMAppService.Status.notRegistered, false, false),
        (.notFound, false, false),
        (.enabled, true, false),
        (.requiresApproval, true, true)
    ])
    func displayForStatus(status: SMAppService.Status, isOn: Bool, needsApproval: Bool) {
        let display = LoginItemDisplay(status: status, lastError: nil)
        #expect(display.isOn == isOn)
        #expect(display.needsApproval == needsApproval)
        #expect(display.errorMessage == nil)
    }

    @Test("A denied launch while awaiting approval shows the approval prompt and no error")
    func deniedLaunchHidesError() {
        let denied = NSError(domain: SMAppServiceErrorDomain, code: Int(kSMErrorLaunchDeniedByUser))
        let display = LoginItemDisplay(status: .requiresApproval, lastError: denied)
        #expect(display.needsApproval)
        #expect(display.isOn)
        #expect(display.errorMessage == nil)
    }

    @Test("Any other error is shown")
    func otherErrorShown() {
        let failure = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "boom"])
        let display = LoginItemDisplay(status: .notRegistered, lastError: failure)
        #expect(display.errorMessage == "Couldn't change launch at login: boom")
        #expect(!display.isOn)
    }
}
