import Cocoa
import CGSPrivate

struct Space {
    let uuid: String
    let id: Int
}

struct SpaceDisplay {
    let uuid: String
    let spaces: [Space]          // Same order as the Mission Control thumbnails.
    let currentUUID: String?

    var currentIndex: Int? { spaces.firstIndex { $0.uuid == currentUUID } }
}

enum Spaces {
    static func displays() -> [SpaceDisplay] {
        guard let raw = CGSCopyManagedDisplaySpaces(CGSMainConnectionID())?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return raw.map { d in
            var id = (d["Display Identifier"] as? String ?? "").uppercased()
            // With "Displays have separate Spaces" off, the identifier is "Main" instead of a UUID.
            if id == "MAIN", let main = uuid(of: CGMainDisplayID()) { id = main }
            let spaces = (d["Spaces"] as? [[String: Any]] ?? []).map {
                Space(uuid: $0["uuid"] as? String ?? "", id: ($0["id64"] as? NSNumber)?.intValue ?? -1)
            }
            return SpaceDisplay(uuid: id, spaces: spaces, currentUUID: (d["Current Space"] as? [String: Any])?["uuid"] as? String)
        }
    }

    static func uuid(of screen: NSScreen) -> String? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).flatMap(uuid(of:))
    }

    private static func uuid(of display: CGDirectDisplayID) -> String? {
        guard let cf = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return (CFUUIDCreateString(nil, cf) as String?)?.uppercased()
    }

    /// True if the window belongs to more than one Space, i.e. its app is assigned to All Desktops.
    static func isOnAllDesktops(_ window: CGWindowID) -> Bool {
        let ids = [NSNumber(value: window)] as CFArray
        let spaces = CGSCopySpacesForWindows(CGSMainConnectionID(), 7, ids)?.takeRetainedValue() as? [NSNumber]
        return (spaces?.count ?? 0) > 1
    }
}
