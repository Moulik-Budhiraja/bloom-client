import Foundation

/// The settings a test makes for itself. Several copies of the app run the tests at once, and each keeps its own.
class UserDefaults: Foundation.UserDefaults {
    private static let copy = ProcessInfo.processInfo.environment["TEST_COPY"].map { ".copy" + $0 } ?? ""

    override init?(suiteName name: String?) { super.init(suiteName: name.map { $0 + Self.copy }) }
    override func removePersistentDomain(forName name: String) { super.removePersistentDomain(forName: name + Self.copy) }
    override func persistentDomain(forName name: String) -> [String: Any]? { super.persistentDomain(forName: name + Self.copy) }
}
