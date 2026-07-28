import Foundation
import ServiceManagement

/// What macOS currently reports about the app's login-item registration.
///
/// `requiresApproval` is kept distinct from `notRegistered` because the registration itself
/// succeeded — the item simply stays inert until the user allows it under System Settings > General
/// > Login Items. Folding it into "off" makes the toggle look broken, and folding it into "on"
/// promises a launch that will never happen.
enum LoginItemState: Sendable, Equatable {
    case notRegistered
    case enabled
    case requiresApproval

    /// macOS has no registration record for this bundle.
    case notFound

    /// Whether the toggle should read as on — true wherever a registration exists.
    var isRegistered: Bool {
        self == .enabled || self == .requiresApproval
    }

    /// What the user still has to do, or `nil` when the state needs no explanation.
    var advice: String? {
        switch self {
        case .notRegistered, .enabled:
            return nil
        case .requiresApproval:
            return "Registered, but macOS is waiting for you to allow Claude Watch in System Settings > General > Login Items. It will not start at login until you do."
        case .notFound:
            return "macOS has no login-item record for this app, so it will not start at login. Login items must be code signed — a copy running from a build folder often cannot register."
        }
    }
}

enum LoginItemError: Error, LocalizedError {
    case invalidSignature

    var errorDescription: String? {
        switch self {
        case .invalidSignature:
            return "macOS rejected this build's code signature. Login items must be signed, so an ad-hoc-signed copy run from a build folder cannot register."
        }
    }
}

/// Launch-at-login registration for the app's own bundle.
///
/// Never registers implicitly at launch: a background agent that installs itself into the user's
/// login items unasked is exactly the behaviour that gets an app deleted. Every read goes back to
/// `SMAppService` rather than a mirrored `UserDefaults` flag, because the system owns this setting
/// and the user can change or revoke it from System Settings without the app ever running.
enum LoginItemService {
    static var state: LoginItemState {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        case .notRegistered: .notRegistered
        @unknown default: .notRegistered
        }
    }

    /// Registers the app to launch at the next login.
    ///
    /// "Already registered" is reported as success: the caller is asking for an end state, and
    /// macOS returns that error for an item that exists but awaits approval — the very case a user
    /// is most likely to be retrying from.
    static func register() throws {
        do {
            try SMAppService.mainApp.register()
        } catch let error as NSError where error.code == Int(kSMErrorAlreadyRegistered) {
            return
        } catch let error as NSError where error.code == Int(kSMErrorInvalidSignature) {
            throw LoginItemError.invalidSignature
        }
    }

    /// Removes the registration. The running instance keeps going; only future logins change.
    ///
    /// "Job not found" is reported as success for the same reason `register()` forgives "already
    /// registered": nothing left to remove is the state that was asked for.
    static func unregister() throws {
        do {
            try SMAppService.mainApp.unregister()
        } catch let error as NSError where error.code == Int(kSMErrorJobNotFound) {
            return
        }
    }

    /// Opens the System Settings pane where login items are approved or revoked.
    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
