import Foundation
import ServiceManagement

protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

struct LoginItem {
    private let service: any LoginItemService
    private let defaults: UserDefaults
    private let configuredKey = "loginItemConfigured"
    let isInstalled: Bool

    init(service: any LoginItemService = SMAppService.mainApp, defaults: UserDefaults = .standard,
         appURL: URL = Bundle.main.bundleURL) {
        self.service = service
        self.defaults = defaults
        let directories = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        isInstalled = directories.contains { appURL.standardizedFileURL.pathComponents.starts(with: $0.pathComponents) }
    }

    var status: SMAppService.Status {
        // macOS can return .notFound before the main app has a login item record.
        let current = service.status
        return current == .notFound ? .notRegistered : current
    }

    func configureIfNeeded() throws {
        // Register once so removing SenseArc in System Settings survives the next launch.
        guard isInstalled, !defaults.bool(forKey: configuredKey) else { return }
        switch status {
        case .notRegistered:
            try service.register()
        case .enabled, .requiresApproval:
            break
        default:
            return
        }
        defaults.set(true, forKey: configuredKey)
    }

    func toggle() throws {
        switch status {
        case .enabled:
            try service.unregister()
        case .notRegistered:
            try service.register()
        default:
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        defaults.set(true, forKey: configuredKey)
    }
}
