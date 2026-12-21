import Cocoa
import OverSireCore

/// The page that holds the Plan tab.
protocol PlanHost: AnyObject {
    var data: AppData { get }
    func go(_ r: Route)
    /// The toolbar state changed: build again.
    func planChanged()
    func show(plan segment: PlanView.Segment, focus key: String?, epic: EpicID?)
}

/// A segment view that adds its own controls to the toolbar of the Plan tab.
protocol PlanToolbarProviding: AnyObject {
    func toolbarViews() -> [NSView]
}

enum PlanColor {
    /// Okabe-Ito yellow for the critical path. The light value is darker, for contrast on white.
    static let critical = NSColor(name: nil) { a in
        Palette.isDark(a) ? NSColor(srgbRed: 0xF0 / 255.0, green: 0xE4 / 255.0, blue: 0x42 / 255.0, alpha: 1)
                          : NSColor(srgbRed: 0x8A / 255.0, green: 0x7E / 255.0, blue: 0x00 / 255.0, alpha: 1)
    }
}

/// The Plan tab: the toolbar and one segment. Map, Timeline and Queue come in their own files and change only `segmentView(for:)`.
final class PlanView: NSStackView {
    enum Segment: String, CaseIterable {
        case summary, map, timeline, queue

        var title: String {
            switch self {
            case .summary: return "Summary"
            case .map: return "Map"
            case .timeline: return "Timeline"
            case .queue: return "Queue"
            }
        }
    }

    private weak var host: PlanHost?
    let controls: PlanControls
    private(set) var model: PlanModel
    /// The vertical hugging of the stack as it was made. The Map segment lowers it, the others get it back.
    private var baseHugging: NSLayoutConstraint.Priority = .defaultLow

    init(_ model: PlanModel, controls: PlanControls, host: PlanHost) {
        self.model = model
        self.controls = controls
        self.host = host
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 14
        translatesAutoresizingMaskIntoConstraints = false
        baseHugging = huggingPriority(for: .vertical)
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ model: PlanModel) {
        self.model = model
        rebuild()
    }

    private func rebuild() {
        clear()
        // The Map takes the free height of the page, so the canvas is as tall as the window.
        setHuggingPriority(controls.segment == .map ? .init(1) : baseHugging, for: .vertical)
        // The segment comes first, so the toolbar can add the controls of the segment.
        let segment = segmentView(for: controls.segment)
        addFull(toolbar(extra: (segment as? PlanToolbarProviding)?.toolbarViews() ?? []))
        addFull(segment)
    }

    func segmentView(for segment: Segment) -> NSView {
        guard let host else { return NSView() }
        switch segment {
        case .summary: return PlanSummaryView(model, controls: controls, host: host)
        case .map: return PlanMapPane(model, controls: controls, host: host)
        case .timeline: return PlanGanttSegment(model, controls: controls, host: host)
        case .queue: return PlanQueuePane(model, controls: controls, host: host)
        }
    }

    /// `extra` holds the controls of the Map segment. The Timeline keeps its own controls here.
    private func toolbar(extra: [NSView]) -> NSView {
        let c = controls
        // The Queue segment shows the count of Up next.
        let upNext = PlanQueuePane.upNextCount(model, host: host)
        let segments = Segmented(Segment.allCases.map { $0 == .queue ? PlanQueueModel.segmentLabel(upNext) : $0.title },
                                 selected: Segment.allCases.firstIndex(of: c.segment) ?? 0, label: "Plan view") { [weak self] i in
            self?.host?.show(plan: Segment.allCases[i], focus: nil, epic: nil)
        }
        if let i = Segment.allCases.firstIndex(of: .queue) { segments.setToolTip(PlanQueueModel.segmentTip(upNext), forSegment: i) }
        var views: [NSView] = [segments]
        // Only the Timeline has epics to filter, a critical path to hide and a planned epic to fold.
        if c.segment == .timeline {
            views.append(Segmented(["All epics", "Active and linked"], selected: c.mode == .all ? 0 : 1, label: "Epics to show") { [weak self] i in
                c.mode = i == 0 ? .all : .activeAndLinked
                self?.host?.planChanged()
            })
            views.append(ToggleChip("◆ Critical path", on: c.critical) { [weak self] in
                c.critical.toggle()
                self?.host?.planChanged()
            })
            let planned = Set(model.graph.epics.filter { $0.state != .active }.map(\.id))
            let fold = ActionButton(c.folded.isEmpty ? "Fold planned" : "Unfold all", style: .ghost) { [weak self] in
                c.folded = c.folded.isEmpty ? planned : []
                self?.host?.planChanged()
            }
            views.append(fold)
        }
        if c.segment == .map { views += extra }
        if c.segment == .timeline {
            views.append(Segmented(["Days", "Weeks"], selected: c.zoom == .days ? 0 : 1, label: "Zoom") { [weak self] i in
                c.zoom = i == 0 ? .days : .weeks
                self?.host?.planChanged()
            })
        }
        views.append(Spacer())
        let p = model.progress
        if p.loaded < p.total {
            let t = NSTextField.text("Relations \(p.loaded) of \(p.total)" + (p.failed > 0 ? " · \(p.failed) failed" : ""), size: 12,
                                     color: p.failed > 0 ? Palette.warn : Palette.dim)
            t.toolTip = "OverSire loads the relations of each open epic item. The plan changes when they arrive."
            views.append(t)
        }
        let n = model.openEpics, open = model.openCount
        views.append(NSTextField.text("\(n) epic\(n == 1 ? "" : "s") · \(open) open item\(open == 1 ? "" : "s")", size: 12, color: Palette.dim))
        let bar = NSStackView(h: views, spacing: 12)
        bar.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        // The controls of a segment go in a second row. One row does not hold them in the window of the default size.
        guard !extra.isEmpty else { return bar }
        let tools = NSStackView(h: extra + [Spacer()], spacing: 12)
        let rows = NSStackView(v: [bar, tools], spacing: 8)
        NSLayoutConstraint.activate([bar.widthAnchor.constraint(equalTo: rows.widthAnchor), tools.widthAnchor.constraint(equalTo: rows.widthAnchor)])
        return rows
    }
}
