import Foundation
import OverSireCore

/// An in-memory tracker with one project "FAKE" and four statuses.
public final class FakeTracker: Tracker, ProjectSettingsEditing, RelationManaging, IntakeCreating, AttachmentUploading, AttachmentReading, EpicTracking, EpicUpdating, LinkManaging, LabelManaging, TimelineReading, ItemKeyResolving, @unchecked Sendable {
    public let base: FakeProvider
    public var id: ProviderID { base.id }
    public var account: AccountID { base.account }
    public var capabilities: Set<Capability> { base.capabilities }
    public var pollPolicy: PollPolicy { base.pollPolicy }
    public var keyFormat: KeyFormat { .projectDash }

    private var projectList: [ProjectSummary] = []
    private var statusList: [String: [StatusOption]] = [:]
    private var itemList: [String: [Item]] = [:]
    private var frozenList: [String: [Item]]?
    private var commentList: [String: [Comment]] = [:]
    private var settingsList: [String: ProjectSettings] = [:]
    private var patchList: [ProjectSettingsPatch] = []
    private var relationList: [String: [ItemRelation]] = [:]   // item id → relations
    private var intakeList: [String: [IntakeItem]] = [:]       // project id → pending intake items
    private var snoozedList: [String: [IntakeItem]] = [:]      // project id → snoozed intake items
    private var declinedList: [String: Item] = [:]             // work item id → the item that decline removed
    private var epicList: [String: [Epic]] = [:]             // project id → epics
    private var epicOf: [String: [EpicID]] = [:]               // item id → epic ids, the first wins
    private var updateList: [(epic: EpicID, health: EpicHealth?, markdown: String)] = []
    private var edits: [IntakeEdit] = []
    /// The `update` actions, in order.
    public var intakeEdits: [IntakeEdit] { base.lockedValue { edits } }
    private var triageList: [(intake: String, action: IntakeAction)] = []
    /// Each triage call, in order.
    public var triages: [(intake: String, action: IntakeAction)] { base.lockedValue { triageList } }
    private var writeFailures: [String: Int] = [:]               // item id → failed writes left
    private var relationReadFailures = 0
    private var relationReadCount = 0
    private var relationReadPriorityList: [CallPriority] = []
    private var intakeDetailFailure: ProviderError?
    private var intakeDetailCount = 0
    private var uploadList: [(item: ItemRef, file: AttachmentUpload)] = []
    private var uploadTimes: [Date] = []
    private var uploadFailures: [String: Int] = [:]              // file name → failures left
    private var linkList: [(item: ItemRef, url: URL, title: String)] = []
    private var timelineList: [String: [ActivityEntry]] = [:]   // item id → entries, oldest first
    private var editable: Set<ProjectSettingsField> = [.name, .description, .logo, .lead, .defaultAssignee, .visibility, .features, .labels]

    public init(account: String = "fake",
                capabilities: Set<Capability> = [.projectSettings, .projectSettingsEdit, .relations, .intake, .intakeCreate, .attachments, .attachmentsRead, .epics, .epicHealth, .priority, .links, .labels, .subItems, .timeline, .dates, .estimate, .itemKeys]) {
        base = FakeProvider(id: "fake-tracker", account: account, capabilities: capabilities)
        let ref = ProjectRef(account: base.account, id: "p1", key: "FAKE")
        projectList = [ProjectSummary(ref: ref, identifier: "FAKE", title: "Fake project", url: "https://tracker.fake/FAKE", closed: false)]
        statusList[ref.id] = [StatusOption(id: "s-todo", name: "Todo", color: "#9CA3AF", group: "unstarted"),
                              StatusOption(id: "s-doing", name: "In Progress", color: "#F59E0B", group: "started"),
                              StatusOption(id: "s-review", name: "In Review", color: "#3B82F6", group: "started"),
                              StatusOption(id: "s-done", name: "Done", color: "#22C55E", group: "completed")]
        let me = PersonRef(id: "u-me", name: "me")
        settingsList[ref.id] = ProjectSettings(
            name: "Fake project", key: "FAKE", description: "A project of the **fake** tracker.",
            logo: ProjectLogo(kind: .emoji, value: "🦊"), lead: me, defaultAssignee: me, visibility: .private,
            statuses: statusList[ref.id]!, labels: [StatusOption(id: "l-bug", name: "bug", color: "#EF4444")],
            priorities: StatusOption.priorities.map(\.id), members: [ProjectMember(person: me, role: "admin")],
            features: [.iterations: true, .modules: false, .intake: true, .pages: true, .estimates: false],
            readOnlyFeatures: [.estimates])
    }

    public var project: ProjectRef { projectList[0].ref }

    /// Adds another project of the same account, with the four Fakes statuses. The store does not watch it until a track.
    public func addProject(identifier: String, title: String) -> ProjectRef {
        base.lockedValue {
            let id = "p\(projectList.count + 1)"
            let ref = ProjectRef(account: base.account, id: id, key: identifier)
            projectList.append(ProjectSummary(ref: ref, identifier: identifier, title: title, url: "https://tracker.fake/\(identifier)", closed: false))
            statusList[id] = statusList["p1"]
            return ref
        }
    }

    public func ref(forKey key: String) async throws -> ItemRef? {
        let upper = key.uppercased()
        return try base.locked {
            for p in projectList {
                if let item = itemList[p.ref.id]?.first(where: { $0.key.uppercased() == upper }) {
                    return ItemRef(project: p.ref, id: item.id, key: item.key, url: URL(string: item.url)!)
                }
            }
            return nil
        }
    }

    public func probe() async throws -> Identity { try await base.probe() }
    public func poll(since: Cursor?) async throws -> EventPage { try await base.poll(since: since) }

    private var projectCount = 0
    /// The number of `projects()` calls.
    public var projectCalls: Int { base.lockedValue { projectCount } }

    public func projects() async throws -> [ProjectSummary] { try base.locked { projectCount += 1; return projectList } }

    public func statuses(_ p: ProjectRef) async throws -> [StatusOption] {
        try base.locked {
            guard let s = statusList[p.id] else { throw ProviderError.notFound }
            return s
        }
    }

    /// Keeps the list as it is now. `items` gives it until `thawList()`. This copies a stale Plane index.
    public func freezeList() { base.lockedValue { frozenList = itemList } }
    public func thawList() { base.lockedValue { frozenList = nil } }

    public func items(_ p: ProjectRef, since: Date?, limit: Int) async throws -> [Item] {
        try base.locked {
            let all = ((frozenList ?? itemList)[p.id] ?? []).sorted { $0.activityAt > $1.activityAt }
            return Array(all.filter { since == nil || $0.activityAt >= since! }.prefix(limit)).map(inEpics)
        }
    }

    public func detail(_ i: ItemRef) async throws -> ItemDetail {
        try base.locked {
            guard let item = itemList[i.project.id]?.first(where: { $0.id == i.id }) else { throw ProviderError.notFound }
            return ItemDetail(item: inEpics(item), comments: commentList[i.id] ?? [])
        }
    }

    public func comments(_ i: ItemRef) async throws -> [Comment] { try await detail(i).comments }

    public func create(_ d: ItemDraft, in p: ProjectRef) async throws -> ItemRef {
        try base.locked {
            guard let summary = projectList.first(where: { $0.ref.id == p.id }) else { throw ProviderError.notFound }
            let n = (itemList[p.id]?.count ?? 0) + 1
            let key = "\(summary.identifier)-\(n)"
            let url = "https://tracker.fake/\(key)"
            let now = base.now()
            var fields: [String: String] = [:]
            for (name, value) in [(Item.startField, d.startDate), (Item.dueField, d.dueDate), (Item.estimateField, d.estimate)] {
                if let value, !value.isEmpty { fields[name] = value }
            }
            let item = Item(id: "i\(n)", key: key, title: d.title, url: url, statusOptionId: d.status ?? statusList[p.id]?.first?.id,
                            fields: fields, assignees: [], labels: d.labels, author: "me", updatedBy: "me", updatedAt: now, activityAt: now,
                            commentCount: 0, lastComment: nil, mentionsMe: false, body: d.bodyMarkdown, parentId: d.parent,
                            createdAt: now)
            itemList[p.id, default: []].append(item)
            let ref = ItemRef(project: p, id: item.id, key: key, url: URL(string: url)!)
            base.emit(.item, "created", .item(ref), title: d.title)
            return ref
        }
    }

    public func update(_ i: ItemRef, _ patch: ItemPatch) async throws {
        let caps = capabilities   // read before the lock: the lock is not reentrant
        try base.locked {
            guard let at = itemList[i.project.id]?.firstIndex(where: { $0.id == i.id }) else { throw ProviderError.notFound }
            try failWrite(i.id)
            let o = itemList[i.project.id]![at]
            let now = base.now()
            if patch.startDate != nil, !caps.contains(.dates) { throw ProviderError.unsupported(.dates) }
            if patch.dueDate != nil, !caps.contains(.dates) { throw ProviderError.unsupported(.dates) }
            if patch.estimate != nil, !caps.contains(.estimate) { throw ProviderError.unsupported(.estimate) }
            var fields = o.fields
            var changes: [ItemChange] = []
            if let t = patch.title, t != o.title { changes.append(.field(name: "Title", from: o.title, to: t)) }
            for (name, value) in [(Item.startField, patch.startDate), (Item.dueField, patch.dueDate), (Item.estimateField, patch.estimate)] {
                guard let value else { continue }
                if value != (fields[name] ?? "") { changes.append(.field(name: name, from: fields[name], to: value.isEmpty ? nil : value)) }
                fields[name] = value.isEmpty ? nil : value
            }
            for c in changes {
                timelineList[i.id, default: []].append(ActivityEntry.make(projectKey: "", itemId: i.id, change: c, actor: "me", url: o.url, at: now))
            }
            itemList[i.project.id]![at] = Item(
                id: o.id, key: o.key, title: patch.title ?? o.title, url: o.url, statusOptionId: patch.status ?? o.statusOptionId,
                fields: fields, assignees: patch.assignees ?? o.assignees, labels: patch.labels ?? o.labels, author: o.author,
                updatedBy: "me", updatedAt: now, activityAt: now, commentCount: o.commentCount, lastComment: o.lastComment,
                mentionsMe: o.mentionsMe, body: patch.bodyMarkdown ?? o.body, parentId: patch.parent.map { $0.isEmpty ? nil : $0 } ?? o.parentId,
                epicId: o.epicId, otherEpicIds: o.otherEpicIds, createdAt: o.createdAt)
            base.emit(.item, "updated", .item(i), title: patch.title ?? o.title)
        }
    }

    public func comment(_ i: ItemRef, markdown: String) async throws {
        try base.locked {
            guard let at = itemList[i.project.id]?.firstIndex(where: { $0.id == i.id }) else { throw ProviderError.notFound }
            try failWrite(i.id)
            let c = Comment(id: "c\((commentList[i.id]?.count ?? 0) + 1)-\(i.id)", author: "me", createdAt: base.now(),
                            url: i.url.absoluteString, body: markdown)
            commentList[i.id, default: []].append(c)
            let o = itemList[i.project.id]![at]
            itemList[i.project.id]![at] = Item(
                id: o.id, key: o.key, title: o.title, url: o.url, statusOptionId: o.statusOptionId, fields: o.fields, assignees: o.assignees,
                labels: o.labels, author: o.author, updatedBy: o.updatedBy, updatedAt: o.updatedAt, activityAt: c.createdAt,
                commentCount: o.commentCount + 1, lastComment: c, mentionsMe: o.mentionsMe, body: o.body, parentId: o.parentId,
                epicId: o.epicId, otherEpicIds: o.otherEpicIds, createdAt: o.createdAt)
            base.emit(.comment, "created", .item(i))
        }
    }

    /// The field changes that `update` made, oldest first.
    public func timeline(_ i: ItemRef) async throws -> [ActivityEntry] {
        guard capabilities.contains(.timeline) else { throw ProviderError.unsupported(.timeline) }
        return try base.locked {
            guard itemList[i.project.id]?.contains(where: { $0.id == i.id }) == true else { throw ProviderError.notFound }
            return timelineList[i.id] ?? []
        }
    }

    // MARK: Relations

    /// Keeps each relation on both items: A blocks B ⇔ B blockedBy A.
    public func relations(of item: ItemRef) async throws -> [ItemRelation] {
        guard capabilities.contains(.relations) else { throw ProviderError.unsupported(.relations) }
        let priority = CallPriority.current
        return try base.locked {
            relationReadCount += 1
            relationReadPriorityList.append(priority)
            if relationReadFailures > 0 {
                relationReadFailures -= 1
                throw ProviderError.transport("Plane did not answer.")
            }
            return relationList[item.id] ?? []
        }
    }

    public func apply(_ patch: RelationPatch, to item: ItemRef) async throws {
        guard capabilities.contains(.relations) else { throw ProviderError.unsupported(.relations) }
        try base.locked {
            guard itemList[item.project.id]?.contains(where: { $0.id == item.id }) == true else { throw ProviderError.notFound }
            try failWrite(item.id)
            for r in patch.add where !(relationList[item.id] ?? []).contains(where: { $0.kind == r.kind && $0.item.id == r.item.id }) {
                relationList[item.id, default: []].append(r)
                relationList[r.item.id, default: []].append(ItemRelation(kind: r.kind.inverse, item: item))
            }
            for r in patch.remove {
                relationList[item.id]?.removeAll { $0.kind == r.kind && $0.item.id == r.item.id }
                relationList[r.item.id]?.removeAll { $0.kind == r.kind.inverse && $0.item.id == item.id }
            }
            base.emit(.item, "updated", .item(item))
        }
    }

    // MARK: Epics

    private func inEpics(_ item: Item) -> Item {
        var i = item
        let ids = epicOf[item.id] ?? []
        i.epicId = ids.first
        i.otherEpicIds = ids.count > 1 ? Array(ids.dropFirst()) : nil
        return i
    }

    public func epics(in p: ProjectRef) async throws -> [Epic] {
        guard capabilities.contains(.epics) else { throw ProviderError.unsupported(.epics) }
        return base.lockedValue { epicList[p.id] ?? [] }
    }

    public func createEpic(_ d: EpicDraft, in p: ProjectRef) async throws -> Epic {
        guard capabilities.contains(.epics) else { throw ProviderError.unsupported(.epics) }
        return try base.locked {
            guard projectList.contains(where: { $0.ref.id == p.id }) else { throw ProviderError.notFound }
            let n = (epicList[p.id]?.count ?? 0) + 1
            let now = base.now()
            let e = Epic(id: EpicID(rawValue: "e\(n)"), title: d.title, goal: d.goal, state: d.state, nativeState: d.state.rawValue,
                         lead: d.lead, startDate: d.startDate, targetDate: d.targetDate, url: "https://tracker.fake/epics/e\(n)",
                         project: p, createdAt: now, updatedAt: now)
            epicList[p.id, default: []].append(e)
            return e
        }
    }

    public func updateEpic(_ e: Epic, _ patch: EpicPatch) async throws -> Epic {
        guard capabilities.contains(.epics) else { throw ProviderError.unsupported(.epics) }
        return try base.locked {
            guard let at = epicList[e.project.id]?.firstIndex(where: { $0.id == e.id }) else { throw ProviderError.notFound }
            var o = epicList[e.project.id]![at]
            o.title = patch.title ?? o.title
            if let s = patch.state { (o.state, o.nativeState) = (s, s.rawValue) }
            o.goal = patch.clear.contains(.goal) ? nil : patch.goal ?? o.goal
            o.lead = patch.clear.contains(.lead) ? nil : patch.lead ?? o.lead
            o.startDate = patch.clear.contains(.startDate) ? nil : patch.startDate ?? o.startDate
            o.targetDate = patch.clear.contains(.targetDate) ? nil : patch.targetDate ?? o.targetDate
            o.updatedAt = base.now()
            epicList[e.project.id]![at] = o
            return o
        }
    }

    public func postUpdate(_ e: Epic, health: EpicHealth?, markdown: String) async throws {
        guard capabilities.contains(.epicHealth) else { throw ProviderError.unsupported(.epicHealth) }
        try base.locked {
            guard let at = epicList[e.project.id]?.firstIndex(where: { $0.id == e.id }) else { throw ProviderError.notFound }
            if let health { epicList[e.project.id]![at].health = health }
            epicList[e.project.id]![at].updatedAt = base.now()
            updateList.append((e.id, health, markdown))
        }
    }

    /// The epic updates that `postUpdate` took, oldest first.
    public var postedUpdates: [(epic: EpicID, health: EpicHealth?, markdown: String)] { base.lockedValue { updateList } }

    public func setEpic(_ epic: EpicID?, for item: ItemRef) async throws {
        guard capabilities.contains(.epics) else { throw ProviderError.unsupported(.epics) }
        try base.locked {
            guard itemList[item.project.id]?.contains(where: { $0.id == item.id }) == true else { throw ProviderError.notFound }
            if let epic, epicList[item.project.id]?.contains(where: { $0.id == epic }) != true { throw ProviderError.notFound }
            try failWrite(item.id)
            epicOf[item.id] = epic.map { [$0] }
            base.emit(.item, "updated", .item(item))
        }
    }

    /// Puts the item in the epics, to make an item that sits in more than one. The first id is `epicId`.
    public func putInEpics(_ itemId: String, _ ids: [EpicID]) { base.lockedValue { epicOf[itemId] = ids.isEmpty ? nil : ids } }

    // MARK: Intake and attachments

    public func intake(_ p: ProjectRef) async throws -> [IntakeItem] {
        guard capabilities.contains(.intake) else { throw ProviderError.unsupported(.intake) }
        return try base.locked { intakeList[p.id] ?? [] }
    }

    /// The intake items with the given statuses. Pending items have no status, as in the Plane adapter.
    public func intake(_ p: ProjectRef, statuses: Set<IntakeStatus>) async throws -> [IntakeItem] {
        guard capabilities.contains(.intake) else { throw ProviderError.unsupported(.intake) }
        return base.lockedValue {
            (statuses.contains(.pending) ? (intakeList[p.id] ?? []) : []) + (statuses.contains(.snoozed) ? (snoozedList[p.id] ?? []) : [])
        }
    }

    /// The sequence of each work item key in the project, as the Plane adapter reads it.
    public func intakeSequences(_ p: ProjectRef) async throws -> [String: Int] {
        guard capabilities.contains(.intake) else { throw ProviderError.unsupported(.intake) }
        return base.lockedValue {
            var out: [String: Int] = [:]
            for i in (intakeList[p.id] ?? []) + (snoozedList[p.id] ?? []) {
                if let n = itemList[p.id]?.first(where: { $0.id == i.workItemId }).flatMap({ Int($0.key.split(separator: "-").last ?? "") }) { out[i.workItemId] = n }
            }
            return out
        }
    }

    public func intakeDetail(_ i: IntakeItem, in p: ProjectRef) async throws -> IntakeDetail {
        try base.locked {
            intakeDetailCount += 1
            if let intakeDetailFailure { throw intakeDetailFailure }
            guard let item = itemList[p.id]?.first(where: { $0.id == i.workItemId }) else { throw ProviderError.notFound }
            return IntakeDetail(sequence: Int(item.key.split(separator: "-").last ?? ""), body: item.body ?? "", labels: item.labels)
        }
    }

    public func triage(_ i: IntakeItem, in p: ProjectRef, _ a: IntakeAction) async throws {
        try base.locked { try failWrite(i.workItemId) }
        base.lockedValue { triageList.append((i.id, a)) }
        if case .update(let e) = a {
            base.lockedValue { edits.append(e) }
            return
        }
        try base.locked {
            intakeList[p.id]?.removeAll { $0.id == i.id }
            snoozedList[p.id]?.removeAll { $0.id == i.id }
            if case .snooze(let until) = a {
                snoozedList[p.id, default: []].append(IntakeItem(
                    id: i.id, workItemId: i.workItemId, name: i.name, priority: i.priority, createdAt: i.createdAt,
                    author: i.author, source: i.source, status: .snoozed, snoozedUntil: until))
            }
            if a == .pending {
                intakeList[p.id, default: []].append(i)
                if let o = declinedList.removeValue(forKey: i.workItemId) { itemList[p.id, default: []].append(o) }
            }
            if a == .decline, let o = itemList[p.id]?.first(where: { $0.id == i.workItemId }) { declinedList[o.id] = o }
            if a == .delete || a == .decline { itemList[p.id]?.removeAll { $0.id == i.workItemId } }
        }
    }

    /// The next `times` reads of relations fail.
    public func failRelationReads(times: Int) { base.lockedValue { relationReadFailures = times } }

    /// While set, `intakeDetail` throws this error.
    public var failIntakeDetail: ProviderError? {
        get { base.lockedValue { intakeDetailFailure } }
        set { base.lockedValue { intakeDetailFailure = newValue } }
    }

    /// The calls of `intakeDetail`.
    public var intakeDetailReads: Int { base.lockedValue { intakeDetailCount } }

    /// The calls of `relations(of:)`.
    public var relationReads: Int { base.lockedValue { relationReadCount } }

    /// The `CallPriority.current` of each call of `relations(of:)`.
    public var relationReadPriorities: [CallPriority] { base.lockedValue { relationReadPriorityList } }

    /// The next `times` writes to the item fail: update, comment, relations and triage.
    public func failWrites(to itemId: String, times: Int = 1) { base.lockedValue { writeFailures[itemId] = times } }

    private func failWrite(_ id: String) throws {
        guard let n = writeFailures[id], n > 0 else { return }
        writeFailures[id] = n - 1
        throw ProviderError.vendor(code: "403", message: "Plane said 403 for this project")
    }

    /// Adds a status to the project, for example a cancelled one.
    public func addStatus(_ s: StatusOption, to p: ProjectRef? = nil) { base.lockedValue { statusList[(p ?? project).id, default: []].append(s) } }

    public func createIntake(_ d: ItemDraft, in p: ProjectRef) async throws -> (item: ItemRef, intake: IntakeItem) {
        guard capabilities.contains(.intakeCreate) else { throw ProviderError.unsupported(.intakeCreate) }
        let ref = try await create(d, in: p)
        let intake = IntakeItem(id: "n-" + ref.id, workItemId: ref.id, name: d.title, priority: d.priority,
                                createdAt: base.now(), author: "me", source: "fake")
        base.lockedValue { intakeList[p.id, default: []].append(intake) }
        return (ref, intake)
    }

    public func attach(_ f: AttachmentUpload, to i: ItemRef) async throws -> String {
        guard capabilities.contains(.attachments) else { throw ProviderError.unsupported(.attachments) }
        return try base.locked {
            if let n = uploadFailures[f.name], n > 0 {
                uploadFailures[f.name] = n - 1
                throw ProviderError.transport("upload of \(f.name) failed")
            }
            uploadList.append((i, f))
            uploadTimes.append(base.now())
            return "a\(uploadList.count)"
        }
    }

    public func attachments(of i: ItemRef) async throws -> [ItemAttachment] {
        guard capabilities.contains(.attachmentsRead) else { throw ProviderError.unsupported(.attachmentsRead) }
        return base.lockedValue {
            uploadList.indices.filter { uploadList[$0].item.id == i.id }.map { n in
                let f = uploadList[n].file
                return ItemAttachment(id: "a\(n + 1)", name: f.name, size: f.data.count, mimeType: f.mimeType, createdAt: uploadTimes[n])
            }
        }
    }

    public func attachmentURL(_ a: ItemAttachment, of i: ItemRef) async throws -> URL {
        guard capabilities.contains(.attachmentsRead) else { throw ProviderError.unsupported(.attachmentsRead) }
        guard try await attachments(of: i).contains(where: { $0.id == a.id }) else { throw ProviderError.notFound }
        return URL(string: "https://tracker.fake/files/\(a.id)")!
    }

    /// The uploads, oldest first.
    public var uploads: [(item: ItemRef, file: AttachmentUpload)] { base.lockedValue { uploadList } }

    /// The next `times` uploads of a file with this name fail.
    public func failUploads(of name: String, times: Int) { base.lockedValue { uploadFailures[name] = times } }

    // MARK: Links and labels

    public func links(_ i: ItemRef) async throws -> [URL] {
        guard capabilities.contains(.links) else { throw ProviderError.unsupported(.links) }
        return base.lockedValue { linkList.filter { $0.item.id == i.id }.map(\.url) }
    }

    public func addLink(_ i: ItemRef, url: URL, title: String) async throws {
        guard capabilities.contains(.links) else { throw ProviderError.unsupported(.links) }
        try base.locked {
            guard itemList[i.project.id]?.contains(where: { $0.id == i.id }) == true else { throw ProviderError.notFound }
            try failWrite(i.id)
            linkList.append((i, url, title))
        }
    }

    /// The links that `addLink` got, oldest first.
    public var addedLinks: [(item: ItemRef, url: URL, title: String)] { base.lockedValue { linkList } }

    public func labels(_ p: ProjectRef) async throws -> [StatusOption] {
        guard capabilities.contains(.labels) else { throw ProviderError.unsupported(.labels) }
        return try base.locked {
            guard let s = settingsList[p.id] else { throw ProviderError.notFound }
            return s.labels
        }
    }

    public func createLabel(_ name: String, color: String, in p: ProjectRef) async throws -> String {
        guard capabilities.contains(.labels) else { throw ProviderError.unsupported(.labels) }
        return try base.locked {
            guard var s = settingsList[p.id] else { throw ProviderError.notFound }
            let id = "l-\(s.labels.count + 1)"
            s.labels.append(StatusOption(id: id, name: name, color: color))
            settingsList[p.id] = s
            return id
        }
    }

    // MARK: Project settings

    public var editableSettings: Set<ProjectSettingsField> {
        get { base.lockedValue { editable } }
        set { base.lockedValue { editable = newValue } }
    }

    /// The patches that update received, oldest first.
    public var patches: [ProjectSettingsPatch] { base.lockedValue { patchList } }

    public func settings(_ p: ProjectRef) async throws -> ProjectSettings {
        try base.locked {
            guard let s = settingsList[p.id] else { throw ProviderError.notFound }
            return s
        }
    }

    public func update(_ p: ProjectRef, _ patch: ProjectSettingsPatch) async throws {
        try base.locked {
            guard var s = settingsList[p.id] else { throw ProviderError.notFound }
            guard patch.fields.isSubset(of: editable) else { throw ProviderError.unsupported(.projectSettingsEdit) }
            if patch.isEmpty { return }
            patchList.append(patch)
            func person(_ id: String?) -> PersonRef? { id.map { id in s.members.first { $0.person.id == id }?.person ?? PersonRef(id: id, name: id) } }
            if let v = patch.name { s.name = v }
            if let v = patch.description { s.description = v }
            if let v = patch.logo { s.logo = v }
            if let v = patch.lead { s.lead = person(v) }
            if let v = patch.defaultAssignee { s.defaultAssignee = person(v) }
            if let v = patch.visibility { s.visibility = v }
            for (f, on) in patch.features ?? [:] where !s.readOnlyFeatures.contains(f) { s.features[f] = on }
            for l in patch.newLabels ?? [] { s.labels.append(StatusOption(id: "l-\(s.labels.count + 1)", name: l.name, color: l.color)) }
            settingsList[p.id] = s
            if let at = projectList.firstIndex(where: { $0.ref.id == p.id }), patch.name != nil || patch.logo != nil {
                let o = projectList[at]
                projectList[at] = ProjectSummary(ref: o.ref, identifier: o.identifier, title: s.name, url: o.url, closed: o.closed, logo: s.logo)
            }
        }
    }
}
