import ServiceManagement
import XCTest

@testable import OverSireShim

@MainActor
final class UpdateTests: XCTestCase {
    private func ownDefaults() throws -> UserDefaults {
        let suite = "shim-test-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    private actor Downloads {
        private(set) var urls: [URL] = []
        func add(_ url: URL) { urls.append(url) }
    }

    /// A dev build and an old release never download. A newer one does, and a bad zip is no update.
    func testCheck() async throws {
        let cases: [(current: String, tag: String, downloads: [String], text: String)] = [
            ("1.3.0-dev", "v2.0.0", [], "This is a dev build. It does not update."),
            ("2.0.1", "v2.0.0", [], "OverSire 2.0.1 is up to date."),
            ("2.0.0", "v2.0.0", [], "OverSire 2.0.0 is up to date."),
            ("1.9.0", "v2.0.0", ["https://github.com/oversire/oversire/releases/download/v2.0.0/OverSire.zip"],
             "The update failed: unzip failed"),
        ]
        for c in cases {
            let downloads = Downloads()
            let dir = try scratch()
            let updater = Updater(current: c.current, appURL: dir.appendingPathComponent("OverSire.app"),
                                  defaults: try ownDefaults(), latest: { c.tag }, download: { url, _ in
                await downloads.add(url)
                let zip = dir.appendingPathComponent("z.zip")
                try Data("not a zip".utf8).write(to: zip)
                return zip
            })
            let text = await updater.check()
            XCTAssertEqual(String(text.prefix(c.text.count)), c.text, c.current)
            let urls = await downloads.urls.map(\.absoluteString)
            XCTAssertEqual(urls, c.downloads, c.current)
            XCTAssertEqual(updater.state, .idle, c.current)
        }
    }

    func testSecondCheckWaits() async throws {
        let calls = Downloads()
        let updater = Updater(current: "2.0.0", appURL: try scratch(), defaults: try ownDefaults(), latest: {
            await calls.add(URL(fileURLWithPath: "/"))
            return "v2.0.0"
        })
        let checks = (0..<2).map { _ in Task { await updater.check() } }
        for check in checks {
            let text = await check.value
            XCTAssertEqual(text, "OverSire 2.0.0 is up to date.")
        }
        let count = await calls.urls.count
        XCTAssertEqual(count, 1)
    }

    func testTag() {
        let base = "https://github.com/oversire/oversire/releases"
        let cases: [(String?, String?)] = [
            ("\(base)/tag/v2.1.0", "v2.1.0"),
            (base, nil),
            ("\(base)/tag/v2.1.0/../x", nil),
            ("https://github.com/evil/oversire/releases/tag/v2.1.0", nil),
            ("https://evil.example/oversire/oversire/releases/tag/v2.1.0", nil),
            ("", nil),
            (nil, nil),
        ]
        for (location, want) in cases { XCTAssertEqual(Updater.tag(location), want, location ?? "nil") }
    }

    /// The start after an install tells one time that the old version is back.
    func testFailedInstall() throws {
        let cases: [(updatedTo: String?, current: String, texts: [String])] = [
            ("2.1.0", "2.0.0", ["OverSire 2.1.0 did not install. The old version is back."]),
            ("2.1.0", "2.1.0", []),
            (nil, "2.0.0", []),
        ]
        for c in cases {
            let defaults = try ownDefaults()
            defaults.set(c.updatedTo, forKey: "updatedTo")
            var texts: [String] = []
            for _ in 0..<2 {
                let updater = Updater(current: c.current, appURL: try scratch(), defaults: defaults, latest: { "v2.0.0" })
                updater.failed = { texts.append($0) }
                updater.start()
            }
            XCTAssertEqual(texts, c.texts, c.current)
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
            let defaults = try ownDefaults()
            let service = Service()
            let loginItem = LoginItem(service: service, bundle: URL(fileURLWithPath: c.bundle))
            loginItem.registerFirstTime(appConfig: config, defaults: defaults)
            _ = try loginItem.set(false)
            loginItem.registerFirstTime(appConfig: config, defaults: defaults)
            XCTAssertEqual(service.registers, c.registers, c.name)
        }
    }
}
