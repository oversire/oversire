import ServiceManagement
import XCTest

@testable import OverSireShim

@MainActor
final class UpdateTests: XCTestCase {
    private actor Downloads {
        private(set) var urls: [URL] = []
        func add(_ url: URL) { urls.append(url) }
    }

    /// A dev build and an old release never download. A newer one does, and a bad zip is no update.
    func testCheck() async throws {
        let cases: [(current: String, tag: String, downloads: Int, text: String?)] = [
            ("1.3.0-dev", "v2.0.0", 0, "This is a dev build. It does not update."),
            ("2.0.1", "v2.0.0", 0, "OverSire 2.0.1 is up to date."),
            ("2.0.0", "v2.0.0", 0, "OverSire 2.0.0 is up to date."),
            ("1.9.0", "v2.0.0", 1, "The update failed: unzip failed"),
        ]
        for c in cases {
            let downloads = Downloads()
            let dir = try scratch()
            let suite = "shim-test-\(UUID().uuidString)"
            addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
            let release = Updater.Release(tag: c.tag, assets: [.init(name: "OverSire.zip", url: URL(string: "https://example.invalid/z")!)])
            let updater = Updater(current: c.current, appURL: dir.appendingPathComponent("OverSire.app"),
                                  defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), latest: { release }, download: { url, _ in
                await downloads.add(url)
                let zip = dir.appendingPathComponent("z.zip")
                try Data("not a zip".utf8).write(to: zip)
                return zip
            })
            let text = await updater.check()
            XCTAssertEqual(text.map { String($0.prefix(c.text?.count ?? 0)) }, c.text, c.current)
            let count = await downloads.urls.count
            XCTAssertEqual(count, c.downloads, c.current)
            XCTAssertEqual(updater.state, .idle, c.current)
        }
    }

    private final class Service: LoginItemService {
        var status = SMAppService.Status.notRegistered
        var registers = 0
        func register() {
            registers += 1
            status = .enabled
        }
        func unregister() { status = .notRegistered }
    }

    /// A new Mac registers one time. A Mac that ran the app keeps its setting.
    func testLoginItem() throws {
        let cases: [(name: String, ranTheApp: Bool, bundle: String, registers: Int)] = [
            ("a new Mac", false, "/Applications/OverSire.app", 1),
            ("a Mac of the app", true, "/Applications/OverSire.app", 0),
            ("not in Applications", false, "/private/tmp/OverSire.app", 0),
        ]
        for c in cases {
            let dir = try scratch()
            let config = dir.appendingPathComponent("config.json")
            if c.ranTheApp { try Data("{}".utf8).write(to: config) }
            let suite = "shim-test-\(UUID().uuidString)"
            addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let service = Service()
            let loginItem = LoginItem(service: service, bundle: URL(fileURLWithPath: c.bundle))
            loginItem.registerFirstTime(appConfig: config, defaults: defaults)
            _ = try loginItem.set(false)
            loginItem.registerFirstTime(appConfig: config, defaults: defaults)
            XCTAssertEqual(service.registers, c.registers, c.name)
        }
    }
}
