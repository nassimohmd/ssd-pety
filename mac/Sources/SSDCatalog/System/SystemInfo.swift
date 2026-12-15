import AppKit
import IOKit
import IOKit.ps
import ServiceManagement
import UserNotifications

enum SystemInfo {
    /// A stable ID for this Mac, so reinstalling the app reuses its device record.
    static var machineID: String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let v = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return (v as? String) ?? UUID().uuidString
    }

    static var computerName: String { Host.current().localizedName ?? "Mac" }
    static var userName: String { NSFullUserName() }

    static var onACPower: Bool {
        guard let snap = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(snap)?.takeUnretainedValue() else { return true }
        return (type as String) == kIOPSACPowerValue
    }
}

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("SSD Catalog: login item change failed: \(error.localizedDescription)")
        }
    }
}

/// Notifications only for things that went wrong, at most once an hour per problem.
@MainActor
enum Notifier {
    private static var lastSent: [String: Date] = [:]
    private static var asked = false

    static func problem(_ key: String, title: String, body: String) {
        if let last = lastSent[key], Date().timeIntervalSince(last) < 3600 { return }
        lastSent[key] = Date()
        post(key, title: title, body: body)
    }

    /// Sends a notification now. Used for "safe to unplug" when the menu was closed.
    static func post(_ key: String, title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        if !asked {
            asked = true
            center.requestAuthorization(options: [.alert]) { _, _ in }
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        center.add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
    }
}
