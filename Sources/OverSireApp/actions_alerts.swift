import Foundation
import OverSireCore
import OverSireAssistant

// The cloud alert actions (OVERSIRE-839): `oversire alerts`. Each one calls the cloud through CloudAlerts.
// The webhook URL comes in the call args (the JSON of the daemon socket), never in argv.
struct AlertActions {
    let link: ActionLink
    var alerts: @MainActor @Sendable () -> CloudAlerts = { CloudAlerts.shared }

    var specs: [ActionSpec] { [show, history, set, channelAdd, channelTest, channelRemove] }

    /// The refusal for no cloud or a plan with no alerts. Nil: the alerts apply.
    @MainActor static func gate(_ a: CloudAlerts) -> ActionResult? {
        switch a.access {
        case .ok: return nil
        case .plan(let p): return .notAllowed("Cloud alerts are in the paid plans. Your plan: \(CloudAlerts.planName(p)).")
        case .noCloud: return .notAllowed(a.error ?? CloudAlerts.noCloudText)
        }
    }

    private static let requests = "permission, question, plan, turnQuestion or verifyQueue."

    private var show: ActionSpec {
        let alerts = alerts
        return ActionSpec(id: "alerts.show", title: "Cloud alerts", help: "Reads the cloud alert settings, the channels with masked URLs, the reporter and a status line.",
                          kind: .read) { _ in
            await MainActor.run { () -> CloudAlerts in alerts() }.load()
            return await MainActor.run {
                let a = alerts()
                if let e = a.error, a.state == nil { return .failed(e) }
                if a.access == .noCloud { return Self.gate(a)! }
                guard let s = a.state else { return .failed("The cloud sent no alert state.") }
                var o = JSONValue(encoding: s)?.object ?? [:]
                let line = a.statusLine(now: a.now())
                o["statusLine"] = .string(line)
                if let e = a.error { o["error"] = .string(e) }
                let summary = a.access == .ok ? "Cloud alerts \(s.settings.enabled ? "on" : "off"): \(line)" : Self.gate(a)!.summary
                return .ok(summary: summary, data: .object(o))
            }
        }
    }

    private var history: ActionSpec {
        let alerts = alerts
        return ActionSpec(id: "alerts.history", title: "Cloud alert history", help: "Reads the alerts of the last days (1 to 7, default 7), newest first, with the reason for each alert that did not go out.",
                          kind: .read, input: ActionSpec.args(["days": ("integer", "1 to 7. Default 7.")])) { a in
            let days = a.int("days") ?? 7
            guard (1...7).contains(days) else { return .notAllowed("Give 1 to 7 days.") }
            let c = await MainActor.run { alerts() }
            await c.load()
            return await MainActor.run {
                if let g = Self.gate(c) { return g }
                let from = c.now().addingTimeInterval(-Double(days) * 86400)
                let rows = c.history.filter { $0.startedAt >= from }
                let page = AlertHistoryPage(from: from, rows: rows)
                return .ok(summary: rows.count == 1 ? "1 alert in \(days) days." : "\(rows.count) alerts in \(days) days.", data: JSONValue(encoding: page))
            }
        }
    }

    private var set: ActionSpec {
        let alerts = alerts
        return ActionSpec(id: "alerts.set", title: "Change the cloud alerts",
                          help: "Changes the cloud alert settings. Give only the fields to change. requests: " + Self.requests,
                          kind: .settings, input: ActionSpec.args([
                              "enabled": ("boolean", "Send the alerts."),
                              "delayMin": ("integer", "The minutes that a request waits before the alert: 1 to 1440."),
                              "requests": ("array", "The kinds of request: " + Self.requests),
                              "includeText": ("boolean", "Put the question text or the command in the alert."),
                          ])) { a in
            var p = AlertSettingsPatch(enabled: a.bool("enabled"), includeText: a.bool("includeText"))
            if let d = a.int("delayMin") {
                guard (1...1440).contains(d) else { return .notAllowed("Give a delay of 1 to 1440 minutes.") }
                p.delayMin = d
            }
            if let list = a["requests"]?.array {
                let names = list.compactMap(\.string)
                let known = Set(CloudAlerts.requests.map(\.0.rawValue))
                if let bad = names.first(where: { !known.contains($0) }) { return .notAllowed("Unknown request \(bad). Use " + Self.requests) }
                p.requests = names.map(AlertRequest.init(rawValue:))
            }
            guard p != AlertSettingsPatch() else { return .notAllowed("Give a field to change: enabled, delayMin, requests or includeText.") }
            let c = await MainActor.run { alerts() }
            await c.load()
            if let g = await MainActor.run(body: { Self.gate(c) }) { return g }
            let actor = a.caller.actor
            switch await c.set(p, from: await MainActor.run { EVENTS.machine() }, actor: actor) {
            case .success(let s):
                let line = await MainActor.run { c.statusLine(now: c.now()) }
                return .ok(summary: "Cloud alerts saved: \(s.settings.enabled ? "on" : "off"), after \(s.settings.delayMin) min.", data: JSONValue(encoding: s).map {
                    var o = $0.object ?? [:]
                    o["statusLine"] = .string(line)
                    return .object(o)
                })
            case .failure(let m): return .failed(m.text)
            }
        }
    }

    private var channelAdd: ActionSpec {
        let alerts = alerts
        return ActionSpec(id: "alerts.channelAdd", title: "Add an alert channel",
                          help: "Adds a channel, for example a Discord webhook. The cloud seals the URL. The first channel also turns the alerts on.",
                          kind: .settings, input: ActionSpec.args([
                              "kind": ("string", "The kind of channel, for example discord."),
                              "name": ("string", "The name of the channel, for example #agent-alerts."),
                              "url": ("string", "The webhook URL. It is a secret: send it in the args, never in a command line."),
                          ], required: ["kind", "name", "url"])) { a in
            guard let kind = a.string("kind"), !kind.isEmpty else { return .notAllowed("Give the kind, for example discord.") }
            guard let name = a.string("name")?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return .notAllowed("Give the name of the channel.") }
            guard let url = a.string("url")?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else { return .notAllowed("Give the webhook URL.") }
            let c = await MainActor.run { alerts() }
            await c.load()
            if let g = await MainActor.run(body: { Self.gate(c) }) { return g }
            switch await c.add(kind: kind, name: name, url: url, actor: a.caller.actor) {
            case .success(let ch): return .ok(summary: "Channel \(ch.name) added.", data: JSONValue(encoding: ch))
            case .failure(let m): return .failed(m.text)
            }
        }
    }

    private var channelTest: ActionSpec {
        let alerts = alerts
        return ActionSpec(id: "alerts.channelTest", title: "Test an alert channel",
                          help: "Sends a test message to a channel (id), or to a URL before the add (kind and url). The cloud does not keep the URL.",
                          kind: .outward, input: ActionSpec.args([
                              "id": ("string", "The channel id."),
                              "kind": ("string", "The kind of channel, with url."),
                              "url": ("string", "The webhook URL, with kind. It is a secret."),
                          ])) { a in
            let id = a.string("id"), kind = a.string("kind"), url = a.string("url")?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard id?.isEmpty == false || (kind?.isEmpty == false && url?.isEmpty == false) else { return .notAllowed("Give the channel id, or the kind and the url.") }
            let c = await MainActor.run { alerts() }
            await c.load()
            if let g = await MainActor.run(body: { Self.gate(c) }) { return g }
            let r: AlertTestResult
            if let id, !id.isEmpty { r = await c.test(id, actor: a.caller.actor) } else { r = await c.testURL(kind: kind!, url: url!, actor: a.caller.actor) }
            return r.ok ? .ok(summary: r.message, data: JSONValue(encoding: r)) : .failed(r.message)
        }
    }

    private var channelRemove: ActionSpec {
        let alerts = alerts
        return ActionSpec(id: "alerts.channelRemove", title: "Remove an alert channel", help: "Removes a channel. The cloud deletes its sealed URL.",
                          kind: .settings, input: ActionSpec.args(["id": ("string", "The channel id.")], required: ["id"])) { a in
            guard let id = a.string("id"), !id.isEmpty else { return .notAllowed("Give the channel id.") }
            let c = await MainActor.run { alerts() }
            await c.load()
            if let g = await MainActor.run(body: { Self.gate(c) }) { return g }
            switch await c.remove(id, actor: a.caller.actor) {
            case .success: return .ok(summary: "Channel \(id) removed.")
            case .failure(let m): return .failed(m.text)
            }
        }
    }
}
