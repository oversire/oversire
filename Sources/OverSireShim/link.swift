import Foundation

// The home and the places of its pages. The shim and the iPhone and iPad app use this file.

struct Home: Equatable, Sendable {
    var machine: String
    var api: URL
    var token: String?
    var pages: URL
}

/// Where a URL opens.
enum Place: Equatable { case page(URL), browser, refuse }

extension Home {
    /// The origin of a typed address. Nil for a text that names no home.
    static func base(address: String) -> URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") {
            // An IPv6 address with no brackets has two colons or more.
            let authority = text.prefix { $0 != "/" }
            if !authority.hasPrefix("["), authority.filter({ $0 == ":" }).count > 1 { text = "[\(authority)]" }
            text = "http://\(text)"
        }
        guard var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              parts.host?.isEmpty == false else { return nil }
        (parts.scheme, parts.port) = (scheme, parts.port ?? (scheme == "https" ? 7443 : 7690))
        (parts.user, parts.password, parts.path, parts.query, parts.fragment) = (nil, nil, "", nil, nil)
        return parts.url
    }

    /// Only the `/ui/` pages of the home are pages of OverSire. A scheme that is not known never opens.
    func place(_ url: URL) -> Place {
        func origin(_ url: URL) -> [String?] {
            let scheme = url.scheme?.lowercased()
            return [scheme, url.host?.lowercased(), "\(url.port ?? (scheme == "https" ? 443 : 80))"]
        }
        let path = url.standardized.path
        if origin(url) == origin(pages), path == "/ui" || path.hasPrefix("/ui/") { return .page(url) }
        switch url.scheme?.lowercased() {
        case "oversire", "cateye": return page(link: url).map(Place.page) ?? .refuse
        case "http", "https", "mailto": return .browser
        default: return .refuse
        }
    }

    /// A page that the shim itself names.
    func ui(_ path: String) -> URL { URL(string: "\(pages.absoluteString)/ui/\(path)")! }

    /// The page of a saved path. Nil for each text that `place` does not call a page.
    func page(saved path: String) -> URL? {
        guard path.hasPrefix("/"), let url = URL(string: pages.absoluteString + path), case .page = place(url) else { return nil }
        return url
    }

    /// The page of a route. Nil for a text that is not a route (link.json), so no text leaves `/ui/`.
    func page(route: String, focus: String? = nil) -> URL? {
        var path = route
        let focus = focus.flatMap { $0.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._\-]{0,99}/) == nil ? nil : $0 }
        // For settings, the row is a part of the path.
        if let focus, path.lowercased().hasPrefix("settings") { path += "/\(focus)" }
        guard path.count <= 256, path.wholeMatch(of: /[A-Za-z]+(\/[A-Za-z0-9_][A-Za-z0-9._:\-]{0,99}){0,4}/) != nil else { return nil }
        guard let focus, !path.lowercased().hasPrefix("settings") else { return ui(path) }
        return ui("\(path)?focus=\(focus)")
    }

    /// The page of an `oversire://` or `cateye://` link. The web knows the old path names.
    func page(link: URL) -> URL? {
        guard let scheme = link.scheme?.lowercased(), ["oversire", "cateye"].contains(scheme) else { return nil }
        let parts = link.absoluteString.dropFirst(scheme.count + 1).split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let path = (parts.first?.prefix { $0 != "?" }.split(separator: "/").joined(separator: "/")).flatMap(\.removingPercentEncoding)
        guard let path else { return nil }
        if path.isEmpty { return ui("") }
        return page(route: path, focus: parts.count > 1 ? String(parts[1]).removingPercentEncoding : nil)
    }
}
