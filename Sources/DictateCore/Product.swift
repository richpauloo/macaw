import Foundation

/// Identity of this build. `bundleIdentifier` must match the Info.plist written by scripts/build.sh.
public enum Product {
    public static let name = "Macaw"
    public static let version = "5.1.0"
    public static let bundleIdentifier = "com.github.richpauloo.macaw"
}
