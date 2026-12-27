import Foundation

/// Readable names for macOS background services that commonly use the network. Their executables have short,
/// cryptic names (`apsd`, `rapportd`) and no icon, so NETORA shows "Push Notifications (apsd)" instead.
public enum SystemServices {
    public static let names: [String: String] = [
        "akd": "Apple Account Sign-in",
        "amsaccountsd": "Apple Media Services",
        "amsengagementd": "Apple Media Services",
        "apsd": "Push Notifications",
        "appstoreagent": "App Store Updates",
        "assistantd": "Siri",
        "bird": "iCloud Drive",
        "calaccessd": "Calendar Sync",
        "callservicesd": "Phone & FaceTime Calls",
        "cloudd": "iCloud",
        "cloudpaird": "iCloud Device Pairing",
        "cloudphotod": "iCloud Photos",
        "commerce": "App Store Purchases",
        "geod": "Maps Data",
        "helpd": "macOS Help",
        "identityservicesd": "iMessage & FaceTime Accounts",
        "IMTransferAgent": "Messages Attachments",
        "itunescloudd": "Music Library Sync",
        "kernel_task": "macOS Kernel",
        "locationd": "Location Services",
        "mDNSResponder": "Network Name Lookup",
        "mediaanalysisd": "Photo Analysis",
        "mobileassetd": "System Downloads",
        "nehelper": "VPN & Network Extensions",
        "netbiosd": "Windows File Sharing",
        "newsd": "Apple News",
        "nsurlsessiond": "Background Downloads",
        "ocspd": "Certificate Checks",
        "parsecd": "Siri Suggestions",
        "photolibraryd": "Photos Library",
        "rapportd": "Continuity & Handoff",
        "remindd": "Reminders Sync",
        "replicatord": "Device Sync",
        "sharingd": "AirDrop & Sharing",
        "softwareupdated": "Software Update",
        "storedownloadd": "App Store Downloads",
        "suggestd": "Siri Suggestions",
        "symptomsd": "Network Diagnostics",
        "syspolicyd": "App Security Checks",
        "timed": "Time Sync",
        "trustd": "Certificate Checks",
    ]

    /// "Push Notifications (apsd)" for a known service, otherwise nil.
    public static func friendlyName(forExecutable name: String) -> String? {
        names[name].map { "\($0) (\(name))" }
    }
}

extension AppIdentity {
    /// The same identity with a readable name if it is a known macOS service. Applied when reading stored rows too,
    /// so history recorded before names were added shows them as well.
    public func withFriendlyName() -> AppIdentity {
        guard bundlePath == nil, id.hasPrefix("proc:") || id.hasPrefix("name:") else { return self }
        let executable = id.hasPrefix("proc:") ? (id.split(separator: "/").last.map(String.init) ?? displayName) : String(id.dropFirst(5))
        guard let friendly = SystemServices.friendlyName(forExecutable: executable) else { return self }
        var copy = self
        copy.displayName = friendly
        return copy
    }
}
