import Foundation

/// An app's Info.plist, found where `Bundle` looks for it, without making a `Bundle`.
///
/// Foundation keeps every `Bundle` it makes, with its parsed Info.plist, for as long as the app
/// runs. Scans look at every installed app (and the ones macOS ships) several times, so those
/// added up to megabytes that were never needed again. This reads the file, bounded in size,
/// and keeps nothing.
nonisolated enum BundleInfoReader {
    /// Where an Info.plist can be, in the order `Bundle` tries them: a Mac app's macOS-only
    /// variant, a Mac app's own, a wrapped iPhone or iPad app's, and a bundle without Contents.
    static let locations = ["Contents/Info-macos.plist", "Contents/Info.plist", "WrappedBundle/Info.plist", "Info.plist"]

    /// The Info.plist of the bundle at `url`. Empty for a folder without a readable one, as
    /// `Bundle` gives; nil when `url` isn't a folder.
    static func info(at url: URL) -> [String: Any]? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        for location in locations {
            if let info = MetadataReader.propertyList(from: url.appendingPathComponent(location)) { return info }
        }
        return [:]
    }

    /// The bundle's identifier, or nil when it has none.
    static func identifier(at url: URL) -> String? {
        info(at: url)?["CFBundleIdentifier"] as? String
    }
}
