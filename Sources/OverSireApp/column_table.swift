import Cocoa

/// A vertical list of lines whose cells share column widths. A column is a share of the width.
/// The widths are set in `layout`: a multiplier constraint made the page narrow (see AgentsSection).
class ColumnTable: NSStackView {
    static let inset: CGFloat = 8
    static let gap: CGFloat = 10

    let shares: [CGFloat]
    let gap: CGFloat
    let inset: CGFloat
    private var groups: [[NSLayoutConstraint]] = []

    init(shares: [CGFloat], gap: CGFloat = ColumnTable.gap, inset: CGFloat = ColumnTable.inset) {
        self.shares = shares
        self.gap = gap
        self.inset = inset
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init(coder: NSCoder) { fatalError() }

    /// The header line: the titles, with a rule under it.
    func head(_ titles: [String], right: Set<Int> = []) {
        let cells: [NSView] = titles.enumerated().map { i, t in
            let f = NSTextField.text(t, size: 11, weight: .semibold, color: Palette.mut)
            if right.contains(i) { f.alignment = .right }
            return f
        }
        let line = NSStackView(h: cells, spacing: gap)
        line.edgeInsets = NSEdgeInsets(top: 0, left: inset, bottom: 4, right: inset)
        add(line, cells: cells)
    }

    /// A line view with its cells, and a rule under it. A `Row` gives its own cells through `stack`.
    func add(_ view: NSView, cells: [NSView]) {
        addFull(view)
        for c in cells { c.translatesAutoresizingMaskIntoConstraints = false }
        groups.append(cells.map { c in
            let w = c.widthAnchor.constraint(equalToConstant: 40)
            w.priority = .init(700)
            w.isActive = true
            return w
        })
        let rule = Box(fill: Palette.line, border: nil, radius: 0)
        rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        addFull(rule)
    }

    override func layout() {
        let inner = max(0, bounds.width - 2 * inset - gap * CGFloat(max(0, shares.count - 1)))
        for g in groups {
            for (c, s) in zip(g, shares) {
                let w = (inner * s).rounded(.down)
                if c.constant != w { c.constant = w }
            }
        }
        super.layout()
    }
}
