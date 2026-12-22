import XCTest
import OverSireCore
@testable import OverSireAI
import OverSireTestKit

/// Each file in Contract/fixtures decodes, encodes again and gives the same JSON.
final class ContractTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Contract")

    // Fixture folder → Swift type. A new folder needs an entry here.
    static let types: [String: @Sendable (Data) throws -> Data] = [
        "provider-event": roundTrip(ProviderEvent.self),
        "app-call": roundTrip(AppCall.self),
        "app-call-result": roundTrip(AppCallResult.self),
        "vendor-run-args": roundTrip(VendorRunArgs.self),
        "vendor-run-output": roundTrip(VendorRunOutput.self),
        "vendor-cli-row": roundTrip(VendorCLIRow.self),
        "vendor-skill-args": roundTrip(VendorSkillArgs.self),
        "vendor-skill-output": roundTrip(VendorSkillOutput.self),
        "vendor-action-args": roundTrip(VendorActionArgs.self),
        "vendor-change": roundTrip(VendorChange.self),
        "vendor-account-row": roundTrip(VendorAccountRow.self),
        "member-call": roundTrip(MemberCall.self),
        "member-call-request": roundTrip(MemberCallRequest.self),
        "member-call-frame": roundTrip(MemberCallFrame.self),
        "open-route-frame": roundTrip(OpenRouteFrame.self),
        "app-presence": roundTrip(AppPresence.self),
        "open-request": roundTrip(OpenRequest.self),
        "open-result": roundTrip(OpenResult.self),
        "subject-ref": roundTrip(SubjectRef.self),
        "item-patch": roundTrip(ItemPatch.self),
        "change-action": roundTrip(ChangeAction.self),
        "run-action": roundTrip(RunAction.self),
        "launch-request": roundTrip(LaunchRequest.self),
        "account": roundTrip(AccountConfig.self),
        "oversire-account": roundTrip(OverSireAccount.self),
        "pair-result": roundTrip(PairResult.self),
        "cloud-login-result": roundTrip(CloudLoginResult.self),
        "whoami": roundTrip(WhoAmI.self),
        "queue-lane": roundTrip(QueueLane.self),
        "queue-trigger": roundTrip(QueueTrigger.self),
        "ignored-failure": roundTrip(IgnoredFailure.self),
        "pin": roundTrip(Pin.self),
        "snooze": roundTrip(Snooze.self),
        "note": roundTrip(Note.self),
        "agent-link": roundTrip(AgentLink.self),
        "ai-task": roundTrip(AITask.self),
        "ai-result": roundTrip(AIResult.self),
        "queue-lane-state": roundTrip(QueueLaneState.self),
        "store-op": roundTrip(StoreOp.self),
        "job": roundTrip(AIJob.self),
        "job-run": roundTrip(AIJobRun.self),
        "suggestion": roundTrip(Suggestion.self),
        "work-order": roundTrip(WorkOrder.self),
        "memory-entry": roundTrip(MemoryEntry.self),
        "usage-row": roundTrip(UsageRow.self),
        "ledger-entry": roundTrip(LedgerEntry.self),
        "billing-state": roundTrip(BillingState.self),
        "runner-message": roundTrip(RunnerMessage.self),
        "runner-state": roundTrip(RunnerState.self),
        "runner-session": roundTrip(RunnerSession.self),
        "ai-endpoint": roundTrip(AIEndpoint.self),
        "ai-route": roundTrip(AIRoute.self),
        "item-relation": roundTrip(ItemRelation.self),
        "groom-result": roundTrip(GroomResult.self),
        "relation-patch": roundTrip(RelationPatch.self),
        "item-areas": roundTrip(ItemAreas.self),
        "planner-settings": roundTrip(PlannerSettings.self),
        "area-catalog": roundTrip(AreaCatalog.self),
        "area-claim": roundTrip(AreaClaim.self),
        "area-candidates": roundTrip(AreaCandidates.self),
        "changed-paths": roundTrip(ChangedPaths.self),
        "ai-output": roundTrip(AIOutput.self),
        "agent-def": roundTrip(AgentDef.self),
        "agent-secret-set": roundTrip(AgentSecretSet.self),
        "agent-secret-list": roundTrip(AgentSecretList.self),
        "agent-secret-resolve": roundTrip(AgentSecretResolve.self),
        "agent-secret-values": roundTrip(AgentSecretValues.self),
        "hook-settings": roundTrip(HookSettings.self),
        "app-open-state": roundTrip(AppOpenState.self),
        "app-open-settings": roundTrip(AppOpenSettings.self),
        "app-open-request": roundTrip(AppOpenRequest.self),
        "session-digest": roundTrip(SessionDigest.self),
        "daemon-session": roundTrip(DaemonSession.self),
        "daemon-sessions-page": roundTrip(DaemonSessionsPage.self),
        "agent-models": roundTrip(AgentModels.self),
        "daemon-question": roundTrip(DaemonQuestion.self),
        "daemon-questions-page": roundTrip(DaemonQuestionsPage.self),
        "daemon-answer-result": roundTrip(DaemonAnswerResult.self),
        "session-ask": roundTrip(SessionAsk.self),
        "session-handover": roundTrip(SessionHandover.self),
        "daemon-runtimes-page": roundTrip(DaemonRuntimesPage.self),
        "runtime-agents-page": roundTrip(RuntimeAgentsPage.self),
        "runtime-pair": roundTrip(RuntimePair.self),
        "daemon-repos-page": roundTrip(DaemonReposPage.self),
        "daemon-workspaces-page": roundTrip(DaemonWorkspacesPage.self),
        "workspace-remove": roundTrip(WorkspaceRemove.self),
        "workspace-removal": roundTrip(WorkspaceRemoval.self),
        "workspace-files": roundTrip(WorkspaceFiles.self),
        "workspace-files-result": roundTrip(WorkspaceFilesResult.self),
        "ai-usage": roundTrip(AIUsage.self),
        "tool-spec": roundTrip(ToolSpec.self),
        "assistant-part": roundTrip(AssistantPart.self),
        "assistant-thread": roundTrip(AssistantThread.self),
        "assistant-message": roundTrip(AssistantMessage.self),
        "chat-event": roundTrip(ChatEvent.self),
        "session-ask-reply": roundTrip(SessionAskReply.self),
        "daemon-info": roundTrip(DaemonInfo.self),
        "group": roundTrip(Group.self),
        "group-invite": roundTrip(GroupInvite.self),
        "join-request": roundTrip(JoinRequest.self),
        "join-pending": roundTrip(JoinPending.self),
        "join-result": roundTrip(JoinResult.self),
        "person-detail": roundTrip(PersonDetail.self),
        "stream-client-frame": roundTrip(StreamClientFrame.self),
        "stream-daemon-frame": roundTrip(StreamDaemonFrame.self),
        "session-turn": roundTrip(SessionTurn.self),
        "session-turns-page": roundTrip(SessionTurnsPage.self),
        "lease-request": roundTrip(LeaseRequest.self),
        "lease": roundTrip(Lease.self),
        "runbook": roundTrip(Runbook.self),
        "runbook-start": roundTrip(RunbookStart.self),
        "runbook-run": roundTrip(RunbookRun.self),
        "step-done": roundTrip(StepDone.self),
        "step-patch": roundTrip(StepPatch.self),
        "conduct-run": roundTrip(ConductRun.self),
        "conduct-start": roundTrip(ConductStart.self),
        "conduct-worker-patch": roundTrip(ConductWorkerPatch.self),
        "conduct-preview": roundTrip(ConductPreview.self),
        "conduct-launched": roundTrip(ConductLaunched.self),
        "conduct-next": roundTrip(ConductNext.self),
        "conduct-report": roundTrip(ConductReport.self),
        "conduct-merge": roundTrip(ConductMerge.self),
        "conduct-finish": roundTrip(ConductFinish.self),
        "reviews-page": roundTrip(ReviewsPage.self),
        "review-detail": roundTrip(ReviewDetail.self),
        "backfill-request": roundTrip(BackfillRequest.self),
        "backfill-result": roundTrip(BackfillResult.self),
        "file-diff": roundTrip(FileDiff.self),
        "comment-draft": roundTrip(CommentDraft.self),
        "comment-edit": roundTrip(CommentEdit.self),
        "comment-reply": roundTrip(CommentReply.self),
        "viewed-mark": roundTrip(ViewedMark.self),
        "submit-review": roundTrip(SubmitReview.self),
        "review-round": roundTrip(ReviewRound.self),
        "review-ready": roundTrip(ReviewReady.self),
        "merge-request": roundTrip(MergeRequest.self),
        "merge-result": roundTrip(MergeResult.self),
        "pr-update": roundTrip(PRUpdate.self),
        "pr-update-result": roundTrip(PRUpdateResult.self),
        "project-review": roundTrip(ProjectReview.self),
        "project-links": roundTrip(ProjectLinks.self),
        "project-runbooks": roundTrip(ProjectRunbooks.self),
        "plan-doc": roundTrip(PlanDoc.self),
        "review-event": roundTrip(ReviewEvent.self),
        "event": roundTrip(Event.self),
        "event-draft": roundTrip(EventDraft.self),
        "event-page": roundTrip(Event.Page.self),
        "event-append": roundTrip(Event.Append.self),
        "event-append-result": roundTrip(Event.AppendResult.self),
        "item-links": roundTrip(ItemLinks.self),
        "event-frame": roundTrip(Event.Frame.self),
        "token-usage": roundTrip(TokenUsage.self),
        "token-usage-append": roundTrip(TokenUsageAppend.self),
        "token-usage-append-result": roundTrip(TokenUsageAppendResult.self),
        "token-usage-rows-page": roundTrip(TokenUsageRowsPage.self),
        "token-usage-page": roundTrip(TokenUsagePage.self),
        "agent-span": roundTrip(AgentSpan.self),
        "agent-span-append": roundTrip(AgentSpanAppend.self),
        "agent-span-append-result": roundTrip(AgentSpanAppendResult.self),
        "agent-span-rows-page": roundTrip(AgentSpanRowsPage.self),
        "agent-span-report": roundTrip(AgentSpanReport.self),
        "agent-span-page": roundTrip(AgentSpanPage.self),
        "agent-span-tie-request": roundTrip(AgentSpanTieRequest.self),
        "agent-span-tie-result": roundTrip(AgentSpanTieResult.self),
        "agent-untied-page": roundTrip(AgentUntiedPage.self),
        "agent-time-page": roundTrip(AgentTimePage.self),
        "mirror-doc": roundTrip(MirrorDoc.self),
        "mirror-put": roundTrip(MirrorPut.self),
        "mirror-head": roundTrip(MirrorHead.self),
        "mirror-page": roundTrip(MirrorPage.self),
        "mirror-index": roundTrip(MirrorIndex.self),
        "mirror-frame": roundTrip(MirrorFrame.self),
        "ci-runs-doc": roundTrip(MirrorRuns.self),
        "ci-jobs-doc": roundTrip(CIJobsDoc.self),
        "ci-history-doc": roundTrip(CIHistoryDoc.self),
        "ci-checks-doc": roundTrip(CIChecksDoc.self),
        "ci-state-doc": roundTrip(CIStateDoc.self),
        "ci-rollup": roundTrip(CIRollup.self),
        "ci-runs-page": roundTrip(CIRunsPage.self),
        "ci-run-answer": roundTrip(CIRunAnswer.self),
        "ci-failures-answer": roundTrip(CIFailuresAnswer.self),
        "ci-log-view": roundTrip(CILogView.self),
        "ci-workflows": roundTrip(CIWorkflows.self),
        "ci-action-request": roundTrip(CIActionRequest.self),
        "ci-action-result": roundTrip(CIActionResult.self),
        "ci-watch": roundTrip(CIWatch.self),
        "ci-explain-request": roundTrip(CIExplainRequest.self),
        "ci-explanation": roundTrip(CIExplanation.self),
        "ci-watch-request": roundTrip(CIWatchRequest.self),
        "ci-watch-answer": roundTrip(CIWatchAnswer.self),
        "ci-frame": roundTrip(CIFrame.self),
        "worktree-binding": roundTrip(WorktreeBinding.self),
        "worktree-bindings-page": roundTrip(WorktreeBindingsPage.self),
        "worktrees-page": roundTrip(WorktreesPage.self),
        "verify-run": roundTrip(VerifyRun.self),
        "verify-request": roundTrip(VerifyRequest.self),
        "verify-run-answer": roundTrip(VerifyRunAnswer.self),
        "verify-runs-page": roundTrip(VerifyRunsPage.self),
        "verify-log": roundTrip(VerifyLog.self),
        "verify-load": roundTrip(VerifyLoad.self),
        "verify-machine-settings": roundTrip(VerifyMachineSettings.self),
        "verify-placement": roundTrip(VerifyPlacement.self),
        "verify-placement-frame": roundTrip(VerifyPlacementFrame.self),
        "verify-claim": roundTrip(VerifyClaim.self),
        "verify-claim-answer": roundTrip(VerifyClaimAnswer.self),
        "verify-remote": roundTrip(VerifyRemote.self),
        "verify-repo-settings": roundTrip(VerifyRepoSettings.self),
        "verify-status": roundTrip(VerifyStatus.self),
        "verify-statuses-page": roundTrip(VerifyStatusesPage.self),
        "verify-push-check-answer": roundTrip(VerifyPushCheckAnswer.self),
        "verify-frame": roundTrip(VerifyFrame.self),
        "test-map": roundTrip(TestMap.self),
        "test-map-revision": roundTrip(TestMapRevision.self),
        "test-graph": roundTrip(TestGraph.self),
        "test-map-view": roundTrip(TestMapView.self),
        "test-maps-page": roundTrip(TestMapsPage.self),
        "test-map-history": roundTrip(TestMapHistory.self),
        "test-map-outline": roundTrip(TestMapOutline.self),
        "test-map-put": roundTrip(TestMapPut.self),
        "test-map-restore": roundTrip(TestMapRestore.self),
        "test-map-decide": roundTrip(TestMapDecide.self),
        "test-map-explain": roundTrip(TestMapExplain.self),
        "test-map-frame": roundTrip(TestMapFrame.self),
        "test-map-export": roundTrip(TestMapExport.self),
        "unit-pass": roundTrip(UnitPass.self),
        "unit-pass-query": roundTrip(UnitPassQuery.self),
        "unit-passes-page": roundTrip(UnitPassesPage.self),
        "verify-selection": roundTrip(VerifySelection.self),
        "verify-finding": roundTrip(VerifyFinding.self),
        "verify-finding-patch": roundTrip(VerifyFindingPatch.self),
        "verify-findings-page": roundTrip(VerifyFindingsPage.self),
        "verify-finding-frame": roundTrip(VerifyFindingFrame.self),
        "verify-findings-ai": roundTrip(VerifyFindingsAI.self),
        "verify-note": roundTrip(VerifyNote.self),
        "ci-stats": roundTrip(CIStats.self),
        "verify-stats": roundTrip(VerifyStats.self),
        "alert-settings": roundTrip(AlertSettings.self),
        "alert-settings-patch": roundTrip(AlertSettingsPatch.self),
        "notifier-kind": roundTrip(NotifierKind.self),
        "alert-channel": roundTrip(AlertChannel.self),
        "alert-channel-add": roundTrip(AlertChannelAdd.self),
        "alert-channel-test": roundTrip(AlertChannelTest.self),
        "alert-test-result": roundTrip(AlertTestResult.self),
        "alerts-state": roundTrip(AlertsState.self),
        "alert-history-page": roundTrip(AlertHistoryPage.self),
        "wait-report": roundTrip(WaitReport.self),
        "wait-report-answer": roundTrip(WaitReportAnswer.self),
        "alert-outcome": roundTrip(AlertOutcome.self),
        "alerts-link": roundTrip(AlertsLink.self),
        "agent-account": roundTrip(AgentAccount.self),
        "agent-accounts-page": roundTrip(AgentAccountsPage.self),
        "agent-account-ack": roundTrip(AgentAccountAck.self),
        "agent-account-ack-request": roundTrip(AgentAccountAckRequest.self),
        "agent-account-ack-result": roundTrip(AgentAccountAckResult.self),
        "agent-limit-levels": roundTrip(AgentLimitLevels.self),
        "agent-account-report": roundTrip(AgentAccountReport.self),
        "approval-settings": roundTrip(ApprovalSettings.self),
        "approval-activity": roundTrip(ApprovalActivity.self),
        "keep-going-switch": roundTrip(KeepGoingSwitch.self),
        "agent-account-def": roundTrip(AgentAccountDef.self),
        "agent-account-view": roundTrip(AgentAccountView.self),
        "agent-account-check": roundTrip(AgentAccountCheck.self),
        "agent-account-import-plan": roundTrip(AgentAccountImportPlan.self),
        "agent-account-import-result": roundTrip(AgentAccountImportResult.self),
        "agent-list": roundTrip(AgentList.self),
        "agent-test-result": roundTrip(AgentTestResult.self),
        "rate-card": roundTrip(RateCard.self),
        "account-pricing": roundTrip(AccountPricing.self),
        "usage-cost": roundTrip(UsageCost.self),
        "rate-card-view": roundTrip(RateCardView.self),
        "account-price-view": roundTrip(AccountPriceView.self),
        "agent-price-view": roundTrip(AgentPriceView.self),
        "prices-page": roundTrip(PricesPage.self),
        "artifact-row": roundTrip(ArtifactRow.self),
        "artifacts-page": roundTrip(ArtifactsPage.self),
        "artifact-detail": roundTrip(ArtifactDetail.self),
        "artifact-export": roundTrip(ArtifactExport.self),
        "artifact-share": roundTrip(ArtifactShare.self),
        "artifact-share-new": roundTrip(ArtifactShareNew.self),
        "artifact-shares-page": roundTrip(ArtifactSharesPage.self),
        "artifact-put": roundTrip(ArtifactPut.self),
        "artifact-answer": roundTrip(ArtifactAnswer.self),
        "artifact-frame": roundTrip(ArtifactFrame.self),
        "artifact-targets": roundTrip(ArtifactTargets.self),
        "artifact-link": roundTrip(ArtifactLink.self),
        "artifact-pending": roundTrip(ArtifactPending.self),
        "session-account": roundTrip(SessionAccount.self),
        "artifact-move": roundTrip(ArtifactMove.self),
        "artifact-move-result": roundTrip(ArtifactMoveResult.self),
        "artifact-pull": roundTrip(ArtifactPull.self),
        "artifact-tickets": roundTrip(ArtifactTickets.self),
        "artifact-new": roundTrip(ArtifactNew.self),
        "artifact-created": roundTrip(ArtifactCreated.self),
        "artifact-install": roundTrip(ArtifactInstall.self),
        "artifact-settings": roundTrip(ArtifactSettings.self),
        "artifact-session-page": roundTrip(ArtifactSessionPage.self),
        "artifact-session-set": roundTrip(ArtifactSessionSet.self),
        "artifact-feedback": roundTrip(ArtifactFeedback.self),
        "artifact-feedback-page": roundTrip(ArtifactFeedbackPage.self),
        "artifact-feedback-wait": roundTrip(ArtifactFeedbackWait.self),
        "queue-autopilot": roundTrip(QueueAutopilot.self),
        "queue-autopilot-item": roundTrip(QueueAutopilotItem.self),
        "queue-autopilot-global": roundTrip(QueueAutopilotGlobal.self),
        "autopilot-status": roundTrip(QueueAutopilotStatus.self),
        "autopilot-preview": roundTrip(QueueAutopilotPreview.self),
        "autopilot-overview": roundTrip(QueueAutopilotOverview.self),
        "arbor-state": roundTrip(ArborState.self),
        "arbor-settings": roundTrip(ArborSettings.self),
        "pace-settings": roundTrip(PaceSettings.self),
        "pace-page": roundTrip(PacePage.self),
        "pace-hold": roundTrip(PaceHold.self),
    ]

    // Fixture folders that hold test cases, not a wire type.
    static let caseFolders: Set<String> = ["claude-screens", "agent-account-env", "agent-command", "arbor-links"]

    // Schema file → x-oversire-schema. store.json is 2: QueueLane lost lastStarted and error.
    // jobs.json and suggestion.json are 2: the job kind and the proposal type sequence became plan.
    // daemon.json is 3: the phase limited. daemon.json was 2: the worker types went away (OVERSIRE-322). actions.json is 2: the relation kind duplicate (OVERSIRE-336).
    // app-call.json is 2: landMerges became shipMerges (OVERSIRE-789). artifact.json is 2: the Trebi target went away (OVERSIRE-964).
    // artifact.json is 3: an artifact has its own id and a list of tickets in place of one key (OVERSIRE-968).
    static let versions: [String: Int] = [
        "refs.json": 1, "provider-event.json": 1, "actions.json": 2, "ai-task.json": 1, "account.json": 1,
        "store.json": storeSchemaVersion, "jobs.json": jobsSchemaVersion, "suggestion.json": suggestionSchemaVersion, "work-order.json": workOrderSchemaVersion, "memory.json": 1,
        "billing.json": 1, "ai-endpoint.json": 1, "runner.json": 1, "session-digest.json": 1, "daemon.json": 3,
        "assistant.json": 1, "session-stream.json": 1, "groom.json": 1, "runbook.json": 1, "conduct.json": 1, "review.json": 1,
        "event.json": 1, "event-kinds.json": 1, "app-call.json": 2, "mirror.json": 1, "ci.json": 1,
        "link.json": 1,
        "verify-run.json": 1, "test-map.json": 1, "verify-finding.json": 1, "ci-stats.json": 1, "verify-stats.json": 1,
        "verify-findings-ai.json": 1, "cli-access.json": 1, "alerts.json": 1,
        "agent-account.json": 1, "approvals.json": 1, "token-usage.json": 1, "agent-span.json": 1, "agents.json": 1, "prices.json": 1,
        "artifact.json": 3, "arbor.json": 1,
        "pace.json": 1,
    ]

    static func roundTrip<T: Codable>(_: T.Type) -> @Sendable (Data) throws -> Data {
        { data in
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try enc.encode(dec.decode(T.self, from: data))
        }
    }

    func canonical(_ data: Data) throws -> Data {
        let obj = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        return try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
    }

    func testFixturesRoundTrip() throws {
        let fm = FileManager.default
        // claude-screens holds terminal screens for the parsers. agent-account-env and agent-command hold test cases.
        let folders = try fm.contentsOfDirectory(atPath: Self.root.appendingPathComponent("fixtures").path)
            .filter { !$0.hasPrefix(".") && !Self.caseFolders.contains($0) }
        XCTAssertFalse(folders.isEmpty)
        var count = 0
        for folder in folders.sorted() {
            let rt = try XCTUnwrap(Self.types[folder], "no Swift type for fixtures/\(folder)")
            let dir = Self.root.appendingPathComponent("fixtures/\(folder)")
            for name in try fm.contentsOfDirectory(atPath: dir.path).filter({ $0.hasSuffix(".json") }).sorted() {
                let data = try Data(contentsOf: dir.appendingPathComponent(name))
                let back = try rt(data)
                XCTAssertEqual(String(decoding: try canonical(back), as: UTF8.self),
                               String(decoding: try canonical(data), as: UTF8.self), "\(folder)/\(name)")
                count += 1
            }
        }
        XCTAssertGreaterThan(count, 10)
    }

    func testHookSettingsWithoutVerifyRedirect() throws {
        let dir = Self.root.appendingPathComponent("fixtures/hook-settings")
        let dec = JSONDecoder()
        let old = try dec.decode(HookSettings.self, from: Data(contentsOf: dir.appendingPathComponent("on.json")))
        XCTAssertTrue(old.ciRedirect)
        XCTAssertNil(old.verifyRedirect)
        let new = try dec.decode(HookSettings.self, from: Data(contentsOf: dir.appendingPathComponent("verify.json")))
        XCTAssertEqual(new.verifyRedirect, false)
    }

    func testMemberCallCLI() throws {
        let dir = Self.root.appendingPathComponent("fixtures/member-call")
        let dec = JSONDecoder()
        let withCLI = try dec.decode(MemberCall.self, from: Data(contentsOf: dir.appendingPathComponent("cli-agent.json")))
        XCTAssertEqual(withCLI.cli?.agent, "claude s1")
        let click = try dec.decode(MemberCall.self, from: Data(contentsOf: dir.appendingPathComponent("status.json")))
        XCTAssertNil(click.cli)
    }

    func testSchemaFilesCarryTheVersion() throws {
        let dir = Self.root.appendingPathComponent("schema")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }
        XCTAssertEqual(Set(names), Set(Self.versions.keys))
        for name in names {
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent(name))) as? [String: Any])
            XCTAssertEqual(obj["$schema"] as? String, "https://json-schema.org/draft/2020-12/schema", name)
            XCTAssertEqual(obj["x-oversire-schema"] as? Int, Self.versions[name], name)
        }
    }

    func testEventsCarryTheSchemaNumber() throws {
        let dir = Self.root.appendingPathComponent("fixtures/provider-event")
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where name.hasSuffix(".json") {
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent(name))) as? [String: Any])
            XCTAssertEqual(obj["schema"] as? Int, 1, name)
        }
    }

    func testDedupeKeyMatchesTheFixtures() throws {
        let dir = Self.root.appendingPathComponent("fixtures/suggestion")
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where name.hasSuffix(".json") {
            let s = try dec.decode(Suggestion.self, from: Data(contentsOf: dir.appendingPathComponent(name)))
            guard s.kind != .memoryUpkeep, s.kind != .digest else { continue }   // these keys name a topic, not a version
            XCTAssertEqual(s.dedupeKey, Suggestion.dedupeKey(subject: s.subject, kind: s.kind, version: s.subjectVersion), name)
        }
    }

    func testV1SequenceIsUnknown() throws {
        let url = Self.root.appendingPathComponent("fixtures/suggestion/v1-sequence.json")
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let s = try dec.decode(Suggestion.self, from: Data(contentsOf: url))
        guard case .unknown(let type, _)? = s.proposal else { return XCTFail("v1 sequence must decode as unknown") }
        XCTAssertEqual(type, "sequence")
    }

    /// The fixture of a Plan session of many items decodes, and its key matches the key pattern of the contract (OVERSIRE-1087).
    func testPlanManyKeyMatchesTheContractPattern() throws {
        let data = try Data(contentsOf: Self.root.appendingPathComponent("fixtures/launch-request/plan-many.json"))
        let key = try XCTUnwrap(JSONDecoder().decode(LaunchRequest.self, from: data).key)
        XCTAssertEqual(key, "plan:CAR-165+CAR-166+CAR-167+CAR-168")
        for (file, type) in [("actions.json", "LaunchRequest"), ("daemon.json", "DaemonSession")] {
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.root.appendingPathComponent("schema/\(file)"))) as? [String: Any])
            let defs = try XCTUnwrap(obj["$defs"] as? [String: Any])
            let props = try XCTUnwrap((defs[type] as? [String: Any])?["properties"] as? [String: Any])
            let pattern = try XCTUnwrap((props["key"] as? [String: Any])?["pattern"] as? String, file)
            let re = try NSRegularExpression(pattern: "^(?:" + pattern + ")$")
            XCTAssertNotNil(re.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)), file)
        }
    }

    func testPlanFixtureLines() throws {
        let url = Self.root.appendingPathComponent("fixtures/suggestion/plan.json")
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard case .plan(let d)? = try dec.decode(Suggestion.self, from: Data(contentsOf: url)).proposal else { return XCTFail("no plan") }
        XCTAssertEqual(d.lines.count, 4)
        XCTAssertNil(d.order[0].after)
        let kept = d.dropping([1, 3])
        XCTAssertEqual(kept.order.count, 1)
        XCTAssertEqual(kept.relations.count, 1)
        XCTAssertTrue(kept.areas.isEmpty)
    }

    func testPromptFilesAreInTheApp() throws {
        let dir = Self.root.appendingPathComponent("prompts")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".md") && $0 != "README.md" }
        XCTAssertEqual(Set(names.map { String($0.dropLast(3)) }), Set(PromptFiles.all.keys),
                       "run scripts/gen-prompts.sh")
        for name in names {
            let kind = String(name.dropLast(3))
            let text = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
            XCTAssertEqual(PromptFiles.all[kind], text, "\(name) changed: run scripts/gen-prompts.sh")
            let t = try PromptTemplate(parsing: text)
            XCTAssertEqual(t.taskKind.rawValue, kind, name)
            // Each name in the templates is in the inputs list, and the other way round.
            let used = Set(text.matches(of: /\{\{(?:#if )?([A-Za-z]+)(?:\|trim)?\}\}/).map { String($0.1) })
            XCTAssertEqual(used, Set(t.inputs), name)
        }
        XCTAssertTrue(PromptFiles.all["draft"]!.contains("at most \(DraftSuggestion.maxTitle) characters"))
    }

    func testItemSummaryPromptAndFixtureAreGone() {
        XCTAssertNil(PromptFiles.all["itemSummary"])
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: Self.root.appendingPathComponent("prompts/itemSummary.md").path))
        XCTAssertFalse(fm.fileExists(atPath: Self.root.appendingPathComponent("fixtures/ai-output/item-summary.json").path))
    }

    /// scripts/digest.py gives the digest of each transcript in fixtures/session-digest.
    func testDigestScriptMatchesTheFixtures() throws {
        let dir = Self.root.appendingPathComponent("fixtures/session-digest")
        let script = Self.root.deletingLastPathComponent().appendingPathComponent("scripts/digest.py")
        let cases = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("claude").path).filter { $0.hasSuffix(".jsonl") }
        XCTAssertGreaterThanOrEqual(cases.count, 5)
        for name in cases.sorted() {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["python3", "-I", script.path, dir.appendingPathComponent("claude/\(name)").path]
            let out = Pipe()
            p.standardOutput = out
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            try XCTSkipIf(p.terminationStatus == 127, "no python3")
            let want = try Data(contentsOf: dir.appendingPathComponent(name.replacingOccurrences(of: ".jsonl", with: ".json")))
            XCTAssertEqual(String(decoding: try canonical(data), as: UTF8.self), String(decoding: try canonical(want), as: UTF8.self), name)
        }
    }

    /// Each kind of event-kinds.json has the fixture event/<kind>.json, and each fixture has a kind of the catalog.
    func testEventCatalogMatchesTheFixtures() throws {
        let catalog = try EventCatalog.load(contract: Self.root)
        let dir = Self.root.appendingPathComponent("fixtures/event")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }
        let special: Set<String> = ["parent-unknown.json", "private-prompt.json", "provider-human.json", "system-reopen.json", "epic.updated-health-poll.json", "epic.closed-auto.json", "settings.changed-verify.json", "verify.toolchain.installed-settings.json", "wait.started-turn-end.json", "agent.changed-cli.json", "account.changed-imported.json", "secret.resolved-account.json", "session.started-defined-account.json", "price.changed-account.json", "price.changed-removed.json", "account.changed-vendor.json", "account.removed-vendor.json", "account.changed-cloud.json", "settings.changed-cloud.json", "artifact.saved-draft.json", "artifact.saved-snapshot.json", "hooks.repaired-added.json", "project.settings_changed-runbooks.json", "runbook.changed-fixed.json", "autopilot.turned_on-agent.json", "autopilot.turned_off-scope-done.json", "autopilot.resumed-pause-ended.json", "autopilot.resumed_all-pause-ended.json", "queue.added-batch.json", "plan.started-together.json", "settings.changed-arbor.json", "artifact.session.linked-cleared.json", "artifact.session.linked-wait.json", "pace.parked-stopped.json", "artifact.comment.added-point.json"]
        XCTAssertEqual(Set(names).subtracting(special), Set(catalog.kinds.keys.map { "\($0).json" }), "one fixture for each kind")
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        for name in names {
            let e = try dec.decode(Event.self, from: Data(contentsOf: dir.appendingPathComponent(name)))
            XCTAssertEqual(catalog.problems(e.draft), [], name)
            if !special.contains(name) { XCTAssertEqual("\(e.kind.rawValue).json", name) }
        }
        XCTAssertFalse(catalog.problems(EventDraft(id: "x:1", at: Date(), kind: "made.up", actorType: .human, actor: "a", via: "cli", summary: "")).isEmpty)
    }

    /// OVERSIRE-1080: a runbook change and its fix. Each one follows the catalog.
    func testRunbookChangedFixtures() throws {
        let catalog = try EventCatalog.load(contract: Self.root)
        let dir = Self.root.appendingPathComponent("fixtures/event")
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let cases: [(name: String, action: String, actor: ActorType, summary: String, fields: [String]?, fix: String?)] = [
            ("runbook.changed", "saved", .human, "Runbook ship saved: steps", ["steps"], nil),
            ("runbook.changed-fixed", "fixed", .agent, "Runbook ship fixed: Use claude-sonnet (steps)", ["steps"], "Use claude-sonnet"),
        ]
        for c in cases {
            let e = try dec.decode(Event.self, from: Data(contentsOf: dir.appendingPathComponent(c.name + ".json")))
            XCTAssertEqual(e.kind, .runbookChanged, c.name)
            XCTAssertEqual(catalog.problems(e.draft), [], c.name)
            XCTAssertEqual(e.draft.actorType, c.actor, c.name)
            XCTAssertEqual(e.draft.summary, c.summary, c.name)
            XCTAssertEqual(e.draft.payload?["runbook"]?.string, "ship", c.name)
            XCTAssertEqual(e.draft.payload?["action"]?.string, c.action, c.name)
            XCTAssertEqual(e.draft.payload?["fields"]?.array?.compactMap(\.string), c.fields, c.name)
            XCTAssertEqual(e.draft.payload?["fix"]?.string, c.fix, c.name)
        }
    }

    /// OVERSIRE-1091: a lane with pins, and the row of a pin. The old fixtures of a lane have no `pins` key.
    func testQueuePinnedFixtures() throws {
        let catalog = try EventCatalog.load(contract: Self.root)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let dir = Self.root.appendingPathComponent("fixtures")
        let lane = try dec.decode(QueueLane.self, from: Data(contentsOf: dir.appendingPathComponent("queue-lane/pinned.json")))
        XCTAssertEqual(lane.pins, ["TOWERTAIL-5", "TOWERTAIL-3"], "the first pin names an item that is no entry")
        XCTAssertEqual(lane.entries.map(\.key), ["TOWERTAIL-3"])
        for name in ["empty.json", "runbook-entry.json", "two-entries.json"] {
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("queue-lane/\(name)"))) as? [String: Any]
            XCTAssertNil(json?["pins"], name)
        }
        let e = try dec.decode(Event.self, from: Data(contentsOf: dir.appendingPathComponent("event/queue.pinned.json")))
        XCTAssertEqual(e.kind, .queuePinned)
        XCTAssertEqual(catalog.problems(e.draft), [])
        XCTAssertEqual(e.draft.payload?["on"], .bool(true))
        XCTAssertEqual(e.project, "oversire")
        XCTAssertEqual(e.draft.actorType, .human)
        let kinds = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.root.appendingPathComponent("schema/event-kinds.json"))) as? [String: Any])
        let entry = try XCTUnwrap((kinds["kinds"] as? [[String: Any]])?.first { $0["kind"] as? String == "queue.pinned" })
        XCTAssertEqual(entry["domain"] as? String, "human")
        XCTAssertEqual((entry["actorTypes"] as? [String])?.sorted(), ["agent", "human"])
        XCTAssertEqual((entry["payload"] as? [String: Any])?["required"] as? [String], ["on"])
    }

    /// OVERSIRE-1089: a row for each item that `queue.add` puts in a lane, alone or in a batch.
    func testQueueAddedFixtures() throws {
        let catalog = try EventCatalog.load(contract: Self.root)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let dir = Self.root.appendingPathComponent("fixtures/event")
        let one = try dec.decode(Event.self, from: Data(contentsOf: dir.appendingPathComponent("queue.added.json")))
        XCTAssertEqual(one.kind, .queueAdded)
        XCTAssertEqual(catalog.problems(one.draft), [])
        XCTAssertEqual(one.draft.payload, ["lane": .string("OVERSIRE"), "position": .int(1), "batch": .int(1)])
        XCTAssertEqual(one.draft.actorType, .human)
        let batch = try dec.decode(Event.self, from: Data(contentsOf: dir.appendingPathComponent("queue.added-batch.json")))
        XCTAssertEqual(batch.kind, .queueAdded)
        XCTAssertEqual(catalog.problems(batch.draft), [])
        XCTAssertEqual(batch.draft.payload, ["lane": .string("OVERSIRE"), "runbook": .string("ship"), "position": .int(1), "batch": .int(4)])
        XCTAssertEqual(batch.draft.actorType, .human)
        let kinds = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.root.appendingPathComponent("schema/event-kinds.json"))) as? [String: Any])
        let entry = try XCTUnwrap((kinds["kinds"] as? [[String: Any]])?.first { $0["kind"] as? String == "queue.added" })
        XCTAssertEqual(entry["domain"] as? String, "human")
        XCTAssertEqual((entry["actorTypes"] as? [String])?.sorted(), ["agent", "human"])
        let payload = try XCTUnwrap(entry["payload"] as? [String: Any])
        XCTAssertEqual(payload["additionalProperties"] as? Bool, false)
        XCTAssertEqual(payload["required"] as? [String], ["lane", "position", "batch"])
        XCTAssertEqual((payload["properties"] as? [String: Any])?.keys.sorted(), ["batch", "lane", "position", "runbook"])
        // A row with a field that is not in the catalog fails.
        let bad = EventDraft(id: "app:mba:OVERSIRE-1:add:1", at: Date(), kind: .queueAdded, item: "OVERSIRE-1", project: "oversire", actorType: .human, actor: "a",
                             via: "app@mba", summary: "Added OVERSIRE-1 to the queue of OVERSIRE", payload: ["lane": .string("OVERSIRE"), "batch": .int(1), "keys": .int(1)])
        XCTAssertEqual(catalog.problems(bad), ["queue.added: payload fields [\"keys\"]", "queue.added: payload needs [\"position\"]"])
    }

    /// OVERSIRE-1148: a park and a wake by the pace. The second park goes to Needs you.
    func testPaceParkFixtures() throws {
        let catalog = try EventCatalog.load(contract: Self.root)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let dir = Self.root.appendingPathComponent("fixtures/event")
        func read(_ name: String) throws -> Event { try dec.decode(Event.self, from: Data(contentsOf: dir.appendingPathComponent(name))) }
        let parked = try read("pace.parked.json")
        XCTAssertEqual(parked.kind, .paceParked)
        XCTAssertEqual(catalog.problems(parked.draft), [])
        XCTAssertEqual(parked.draft.payload?["resume"], .string("planned"))
        XCTAssertEqual(parked.draft.payload?["kind"], .string("session"))
        let stopped = try read("pace.parked-stopped.json")
        XCTAssertEqual(stopped.kind, .paceParked)
        XCTAssertEqual(catalog.problems(stopped.draft), [])
        XCTAssertEqual(stopped.draft.payload?["resume"], .string("stopped"))
        XCTAssertEqual(stopped.draft.payload?["kind"], .string("subagent"))
        XCTAssertEqual(stopped.draft.payload?["noWork"], .int(3))
        let woke = try read("pace.woke.json")
        XCTAssertEqual(woke.kind, .paceWoke)
        XCTAssertEqual(catalog.problems(woke.draft), [])
        XCTAssertEqual(woke.draft.payload?["how"], .string("send"))
        XCTAssertEqual(woke.draft.payload?["continues"], .int(1))
        let kinds = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.root.appendingPathComponent("schema/event-kinds.json"))) as? [String: Any])
        let entries = try XCTUnwrap(kinds["kinds"] as? [[String: Any]])
        for kind in ["pace.parked", "pace.woke"] {
            let entry = try XCTUnwrap(entries.first { $0["kind"] as? String == kind }, kind)
            XCTAssertEqual(entry["domain"] as? String, "system", kind)
            XCTAssertEqual(entry["actorTypes"] as? [String], ["system"], kind)
            XCTAssertEqual(entry["private"] as? Bool, false, kind)
            let payload = try XCTUnwrap(entry["payload"] as? [String: Any], kind)
            XCTAssertEqual(payload["additionalProperties"] as? Bool, false, kind)
        }
        // A field that is not in the catalog fails.
        let bad = EventDraft(id: "pace:s1:woke:1", at: Date(), kind: .paceWoke, item: "OVERSIRE-1", actorType: .system, actor: "pace", via: "daemon",
                             summary: "Woke OVERSIRE-1", payload: ["account": .string("claude-x"), "how": .string("send"), "text": .string("continue")])
        XCTAssertEqual(catalog.problems(bad), ["pace.woke: payload fields [\"text\"]"])
        let escalated = try XCTUnwrap(entries.first { $0["kind"] as? String == "worker.escalated" })
        let reasons = try XCTUnwrap((escalated["payload"] as? [String: Any])?["properties"] as? [String: Any])
        XCTAssertEqual((reasons["reason"] as? [String: Any])?["enum"] as? [String], ["overseer", "fallback", "budget", "pace"])
    }

    /// OVERSIRE-1116: the label of a snapshot version, the unchanged put, and the save event that carries the label.
    func testArtifactLabelFixtures() throws {
        let catalog = try EventCatalog.load(contract: Self.root)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let dir = Self.root.appendingPathComponent("fixtures")
        func read(_ name: String) throws -> Data { try Data(contentsOf: dir.appendingPathComponent(name)) }
        let snapshot = try dec.decode(ArtifactDetail.self, from: read("artifact-detail/snapshot.json"))
        XCTAssertEqual(snapshot.versions.map(\.label), ["snapshot", nil, nil])
        XCTAssertEqual(snapshot.artifact.live, snapshot.artifact.local, "live is the stable link")
        let plain = try dec.decode(ArtifactDetail.self, from: read("artifact-detail/three-versions.json"))
        XCTAssertTrue(plain.versions.allSatisfy { $0.label == nil }, "a daemon before the label gives none")
        let unchanged = try dec.decode(ArtifactAnswer.self, from: read("artifact-answer/unchanged.json"))
        XCTAssertEqual(unchanged.unchanged, true)
        XCTAssertEqual(unchanged.version, unchanged.artifact.latest, "no version was made")
        let done = try dec.decode(ArtifactAnswer.self, from: read("artifact-answer/done.json"))
        XCTAssertNil(done.unchanged)
        let e = try dec.decode(Event.self, from: read("event/artifact.saved-snapshot.json"))
        XCTAssertEqual(e.kind, .artifactSaved)
        XCTAssertEqual(catalog.problems(e.draft), [])
        XCTAssertEqual(e.draft.actorType, .human)
        XCTAssertEqual(e.draft.payload?["from"], .string("draft"))
        XCTAssertEqual(e.draft.payload?["label"], .string("snapshot"))
        XCTAssertEqual(e.draft.summary, "Saved ui-preview v5 of ACME-142 (snapshot)")
    }

    func testAlertRequestKeepsAnUnknownValue() throws {
        let r = try JSONDecoder().decode(AlertRequest.self, from: Data(#""later""#.utf8))
        XCTAssertEqual(r.rawValue, "later")
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(r), as: UTF8.self), #""later""#)
    }

    func testAlertSettingsDefaults() throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(AlertSettings.defaults)
        let want = try Data(contentsOf: Self.root.appendingPathComponent("fixtures/alert-settings/defaults.json"))
        XCTAssertEqual(String(decoding: try canonical(data), as: UTF8.self), String(decoding: try canonical(want), as: UTF8.self))
    }

    func testApprovalSettingsDefaults() throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(ApprovalSettings.defaults)
        let want = try Data(contentsOf: Self.root.appendingPathComponent("fixtures/approval-settings/defaults.json"))
        XCTAssertEqual(String(decoding: try canonical(data), as: UTF8.self), String(decoding: try canonical(want), as: UTF8.self))
    }

    func testKeepGoingReasonKeepsAnUnknownValue() throws {
        let p = try JSONDecoder().decode(KeepGoingPlan.self, from: Data(#"{"state":"skipped","reason":"later"}"#.utf8))
        XCTAssertEqual(p.reason?.rawValue, "later")
        XCTAssertEqual(String(decoding: try canonical(try JSONEncoder().encode(p)), as: UTF8.self),
                       String(decoding: try canonical(Data(#"{"state":"skipped","reason":"later"}"#.utf8)), as: UTF8.self))
    }

    func testPaceSettingsDefaults() throws {
        let data = try JSONEncoder().encode(PaceSettings.defaults)
        let want = try Data(contentsOf: Self.root.appendingPathComponent("fixtures/pace-settings/defaults.json"))
        XCTAssertEqual(String(decoding: try canonical(data), as: UTF8.self), String(decoding: try canonical(want), as: UTF8.self))
    }

    func testAgentLimitLevelsDefaults() throws {
        let data = try JSONEncoder().encode(AgentLimitLevels.defaults)
        let want = try Data(contentsOf: Self.root.appendingPathComponent("fixtures/agent-limit-levels/defaults.json"))
        XCTAssertEqual(String(decoding: try canonical(data), as: UTF8.self), String(decoding: try canonical(want), as: UTF8.self))
    }

    func testAgentLimitWindowRef() throws {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let a = try dec.decode(AgentAccount.self, from: Data(contentsOf: Self.root.appendingPathComponent("fixtures/agent-account/claude-max-warn.json")))
        XCTAssertEqual(a.limits?.windows.map(\.ref), ["five_hour", "weekly", "weekly/opus"])
    }

    func testAgentLimitLevelOrder() {
        XCTAssertEqual(AgentLimitLevel.allCases.sorted { $0.rank < $1.rank }, [.unknown, .ok, .warn, .high, .reached])
    }

    func testAgentLoginKeepsAnUnknownValue() throws {
        let l = try JSONDecoder().decode(AgentLogin.self, from: Data(#""sso""#.utf8))
        XCTAssertEqual(l.rawValue, "sso")
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(l), as: UTF8.self), #""sso""#)
    }

    func testDeviceKindKeepsAnUnknownValue() throws {
        let k = try JSONDecoder().decode(DeviceKind.self, from: Data(#""watch""#.utf8))
        XCTAssertEqual(k.rawValue, "watch")
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(k), as: UTF8.self), #""watch""#)
    }

    func testDaemonSessionAccount() throws {
        let dir = Self.root.appendingPathComponent("fixtures/daemon-session")
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let with = try dec.decode(DaemonSession.self, from: Data(contentsOf: dir.appendingPathComponent("with-account.json")))
        XCTAssertEqual(with.account, "claude-7c1e9a40b25d3f8e3f2a")
        let without = try dec.decode(DaemonSession.self, from: Data(contentsOf: dir.appendingPathComponent("cli-done.json")))
        XCTAssertNil(without.account)
    }

    func testCIStatsFixturesDecode() throws {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let dir = Self.root.appendingPathComponent("fixtures")
        let week = try dec.decode(CIStats.self, from: Data(contentsOf: dir.appendingPathComponent("ci-stats/seven-days.json")))
        XCTAssertEqual(week.days, 7)
        XCTAssertEqual(week.current.runs, 323)
        XCTAssertEqual(week.daily.count, 7)
        XCTAssertEqual(week.runnerWait.topRepo, "trebi-ai/trebi")
        let empty = try dec.decode(CIStats.self, from: Data(contentsOf: dir.appendingPathComponent("ci-stats/empty.json")))
        XCTAssertEqual(empty.org, "oversire")
        XCTAssertNil(empty.rerunTop)
        let load = try dec.decode(VerifyStats.self, from: Data(contentsOf: dir.appendingPathComponent("verify-stats/seven-days.json")))
        XCTAssertEqual(load.byHour.count, 24)
        XCTAssertEqual(load.counts.requests, 412)
        XCTAssertEqual(load.waits.memoryPressure, .normal)
    }

    func testVerifyFindingsAIFixturesDecode() throws {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let dir = Self.root.appendingPathComponent("fixtures")
        let ai = try dec.decode(VerifyFindingsAI.self, from: Data(contentsOf: dir.appendingPathComponent("verify-findings-ai/week.json")))
        XCTAssertEqual(ai.week, "2026-W50")
        XCTAssertEqual(ai.findings.map(\.rank), [1, 2])
        XCTAssertEqual(ai.findings.first?.fixShape, .timeout)
        XCTAssertNil(ai.findings.last?.fixShape)
        XCTAssertEqual(ai.note?.period.until, ISO8601DateFormatter().date(from: "2026-12-07T00:00:00Z"))
        let note = try dec.decode(VerifyNote.self, from: Data(contentsOf: dir.appendingPathComponent("verify-note/week.json")))
        XCTAssertEqual(note.lines.count, 2)
        let f = try dec.decode(VerifyFinding.self, from: Data(contentsOf: dir.appendingPathComponent("verify-finding/ranked-in-progress.json")))
        XCTAssertEqual(f.state, .inProgress)
        XCTAssertEqual(f.session, "s_91c2")
        XCTAssertEqual(f.steps?.count, 2)
        XCTAssertEqual(VerifyFindingsAI.week(of: ISO8601DateFormatter().date(from: "2026-12-07T09:05:00Z")!), "2026-W50")
    }

    func testVerifyStallOnlyWhileRunning() throws {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let url = Self.root.appendingPathComponent("fixtures/verify-run/stalled.json")
        var run = try dec.decode(VerifyRun.self, from: Data(contentsOf: url))
        XCTAssertTrue(run.isStalled)
        XCTAssertEqual(run.stall?.screenLocked, true)
        XCTAssertEqual(run.stall?.since, ISO8601DateFormatter().date(from: "2026-12-03T10:05:01Z"))
        run.state = .passed
        XCTAssertFalse(run.isStalled)
    }
}
