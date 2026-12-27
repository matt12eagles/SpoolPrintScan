import Foundation

/// Parts of the app that can be left out of a release.
enum Features {
    /// Searching Thingiverse in the app, with its sign-in. Turned off, the app opens Thingiverse in Safari and takes the files downloaded there.
    static let thingiverseSearch: Bool = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["NO_THINGIVERSE_SEARCH"] != nil { return false }
        #endif
        return true
    }()
}
