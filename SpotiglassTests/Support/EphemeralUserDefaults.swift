import Foundation
import XCTest

/// Throwaway `UserDefaults` whose settings file lives in the temporary directory.
///
/// A suite with a plain name is saved as `~/Library/Preferences/<name>.plist`, and
/// `removePersistentDomain(forName:)` only empties that file: every test left one behind, until
/// `cfprefsd` ran out of file handles and no app on the Mac could read its settings (#635). A
/// suite named by an absolute path is saved at that path instead, so nothing reaches
/// `~/Library/Preferences` and `remove()` can delete the file.
struct EphemeralDefaultsSuite {
    /// The suite's name: the path of its file, without `.plist`.
    let name: String
    let defaults: UserDefaults
    private let directory: URL

    /// Holds every suite this test run makes.
    private static let runDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SpotiglassTestDefaults-\(UUID().uuidString)", isDirectory: true)

    init() {
        directory = Self.runDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        name = directory.appendingPathComponent("defaults", isDirectory: false).path
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            fatalError("Could not create \(directory.path): \(error)")
        }
        guard let defaults = UserDefaults(suiteName: name) else {
            fatalError("Could not create UserDefaults suite \(name)")
        }
        self.defaults = defaults
    }

    func removeAllValues() {
        defaults.removePersistentDomain(forName: name)
    }

    /// Deletes the settings and their file.
    func remove() {
        removeAllValues()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Deletes what is left of this run's suites, once its last test is done: the store hosted
    /// views share, and the suites a view still wrote to after its test had ended, for which macOS
    /// makes the file and its folder again.
    static func removeAllOfThisRun() {
        try? FileManager.default.removeItem(at: runDirectory)
    }
}

extension XCTestCase {
    /// `UserDefaults` for the current test, deleted from disk when it finishes. For a test that
    /// also needs the suite's name, use `makeEphemeralDefaultsSuite()`.
    func makeEphemeralDefaults() -> UserDefaults {
        makeEphemeralDefaultsSuite().defaults
    }

    func makeEphemeralDefaultsSuite() -> EphemeralDefaultsSuite {
        let suite = EphemeralDefaultsSuite()
        addTeardownBlock { suite.remove() }
        return suite
    }
}
