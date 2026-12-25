import XCTest

@testable import OverSireShim

final class PressTests: XCTestCase {
    private func linked(_ home: FakeHome) async throws -> HomeLink {
        home.ready(FakeHome.local)
        let link = try homeLink(home)
        await link.start()
        _ = await events(link) { $0.isLight }
        return link
    }

    func testPress() async throws {
        let home = FakeHome()
        let link = try await linked(home)
        home.on(FakeHome.local, "/v1/notices/q:1/press", "", status: 204, method: "POST")
        let call = NoticeCall(method: "POST", path: "/v1/notices/q:1/press", body: ["button": "reply"])
        try await link.press(call, field: "text", text: "yes")
        let request = try XCTUnwrap(home.requests.last)
        XCTAssertEqual(request.url?.absoluteString, FakeHome.local + "/v1/notices/q:1/press")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try JSONDecoder().decode([String: String].self, from: try XCTUnwrap(request.httpBody))
        XCTAssertEqual(body, ["button": "reply", "text": "yes"])
    }

    func testRefusedPress() async throws {
        let home = FakeHome()
        let link = try await linked(home)
        let cases = [
            ("POST", "http://evil.example/v1/notices/1/press"), ("POST", "//evil.example/v1/x"), ("POST", "/api/notices/1/press"),
            ("POST", "/v1/../admin"), ("POST", "/v1/%2e%2e/admin"), ("POST", "/v1//notices"), ("POST", "/v1/notices?x=1"),
            ("POST", "/v1/notices#x"), ("POST", #"/v1\notices"#), ("GET", "/v1/notices/1/press"), ("DELETE", "/v1/notices/1/press"),
        ]
        let before = home.requests.count
        for (method, path) in cases {
            do {
                try await link.press(NoticeCall(method: method, path: path), field: nil, text: nil)
                XCTFail("\(method) \(path) passed")
            } catch {}
        }
        XCTAssertEqual(home.requests.filter { $0.httpMethod != "GET" }.count, 0, "\(home.requests.dropFirst(before))")
    }

    func testDaemonText() async throws {
        let home = FakeHome()
        let link = try await linked(home)
        home.on(FakeHome.local, "/v1/notices/1/press", #"{"error":"This notice is closed."}"#, status: 409, method: "POST")
        do {
            try await link.press(NoticeCall(method: "POST", path: "/v1/notices/1/press"), field: nil, text: nil)
            XCTFail("the press passed")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This notice is closed.")
        }
    }

    /// The session follows no redirect, so a call never leaves the home.
    func testRedirect() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Redirecting.self]
        let request = URLRequest(url: URL(string: "http://home.invalid/v1/whoami")!)
        let (_, response) = try await URLSessionTransport(configuration).send(request)
        XCTAssertEqual(response.statusCode, 307)
        XCTAssertEqual(response.url?.host, "home.invalid")
    }
}

/// Answers each load of home.invalid with a redirect to another host.
private final class Redirecting: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let moved = url.host == "home.invalid"
        let response = HTTPURLResponse(url: url, statusCode: moved ? 307 : 200, httpVersion: nil, headerFields: nil)!
        if moved {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: "http://other.invalid/")!), redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
