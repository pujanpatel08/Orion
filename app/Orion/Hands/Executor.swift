import Foundation
import Observation

/// Runs the brain's action requests. It decides the tier again from its own policy table and the
/// owner's words, takes the higher of the two tiers, asks the owner when needed, runs the action
/// through a runner, and writes the audit line. Requests run one at a time. Nothing with a side effect
/// runs unless its "requested" line was saved first.
@Observable
final class Executor {
    struct LastAction: Equatable { let tool: String; let tier: String; let outcome: String; var at = Date() }

    /// The brain knows this text (`NO_LOG` in agent.py) and puts it in plain words.
    static let noLog = "the action log can't be written"
    static let unlogged = "Heads up: I couldn't record that in my action log."

    private(set) var lastAction: LastAction?

    @ObservationIgnored private let brain: any BrainRPC
    @ObservationIgnored private let runners: [any ActionRunner]
    @ObservationIgnored private let confirm: ConfirmationCenter
    @ObservationIgnored private let audit: AuditLog
    @ObservationIgnored private let undo: UndoJournal
    @ObservationIgnored private let activeTurn: () -> (text: String, origin: ChatStore.TurnOrigin)?
    @ObservationIgnored private let paused: () -> Bool
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let fileInfo: (String) -> FileFacts
    /// Is this request's turn still the one on screen? Asked again after a card is answered.
    @ObservationIgnored private let isCurrent: (ActionRequest) -> Bool
    /// Tells the owner directly (the line, and whether to say it aloud), so it can't get lost when the model fails or the turn is cancelled.
    @ObservationIgnored private let warn: (String, Bool) -> Void
    /// One warning per turn, however many of its actions went unrecorded.
    @ObservationIgnored private var warnedRequest: String?

    /// Turns (brain request ids) where a tainting read returned something.
    @ObservationIgnored private var taintedRequests: Set<String> = []
    @ObservationIgnored private var cancelled: Set<String> = []
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var queue: [CheckedContinuation<Void, Never>] = []

    init(brain: any BrainRPC, runners: [any ActionRunner], confirm: ConfirmationCenter, audit: AuditLog, undo: UndoJournal,
         activeTurn: @escaping () -> (text: String, origin: ChatStore.TurnOrigin)?, paused: @escaping () -> Bool,
         now: @escaping () -> Date = Date.init, fileInfo: @escaping (String) -> FileFacts = ActionPolicy.realFileInfo,
         isCurrent: @escaping (ActionRequest) -> Bool = { _ in true }, warn: @escaping (String, Bool) -> Void = { _, _ in }) {
        self.brain = brain
        self.runners = runners
        self.confirm = confirm
        self.audit = audit
        self.undo = undo
        self.activeTurn = activeTurn
        self.paused = paused
        self.now = now
        self.fileInfo = fileInfo
        self.isCurrent = isCurrent
        self.warn = warn
    }

    func cancel(callId: String) {
        cancelled.insert(callId)
        confirm.cancel(callId: callId)
    }

    func handle(_ req: ActionRequest) async {
        await acquire()
        defer { release() }
        if cancelled.remove(req.callId) != nil {
            log(req, "refused", tier: req.tier, outcome: "cancelled")
            return
        }
        let turn = activeTurn()
        let origin = turn?.origin ?? .typed
        let recorded = log(req, "requested", tier: req.tier, outcome: "")
        if paused() {
            await finish(req, ok: false, error: "paused", event: "refused", tier: req.tier)
            return
        }
        let owner = turn?.text ?? ""
        let readOutside = taintedRequests.contains(req.requestId)
            && !ActionPolicy.isNamedFolder(tool: req.tool, args: req.args, ownerText: owner, fileInfo: fileInfo)
        let (appTier, reason) = ActionPolicy.decide(
            tool: req.tool, args: req.args, ownerText: owner,
            tainted: req.tainted || readOutside, now: now(), fileInfo: fileInfo)
        let tier = ActionPolicy.effective(brain: req, app: appTier)
        if tier == .never {
            await finish(req, ok: false, error: "not allowed", event: "refused", tier: tier, reason: reason)
            return
        }
        if !recorded && ActionPolicy.needsRecord(tool: req.tool, args: req.args) {
            await finish(req, ok: false, error: Self.noLog, event: "refused", tier: tier, reason: reason)
            return
        }
        if tier == .confirm {
            let answer = await confirm.ask(req, origin: origin)
            // The card took the place of an earlier warning from this turn: put it back.
            if warnedRequest == req.requestId { warn(Self.unlogged, false) }
            switch answer {
            case .confirmed:
                // The owner may have moved to another conversation while the card was up.
                if !isCurrent(req) {
                    await finish(req, ok: false, error: "cancelled", event: "declined", tier: tier, reason: reason)
                    return
                }
            case .declined: await finish(req, ok: false, error: "declined", event: "declined", tier: tier, reason: reason); return
            case .timedOut: await finish(req, ok: false, error: "no answer", event: "declined", tier: tier, reason: reason); return
            case .cancelled: await finish(req, ok: false, error: "cancelled", event: "declined", tier: tier, reason: reason); return
            }
        }
        if cancelled.remove(req.callId) != nil {
            await finish(req, ok: false, error: "cancelled", event: "declined", tier: tier, reason: reason)
            return
        }
        if req.tool == "undo_last" {
            let hadRecord = !undo.records.isEmpty
            if let done = await undo.popAndInvert(using: runners) {
                await finish(req, ok: true, result: .object(["undone": .string(done)]), event: "ran", tier: tier, reason: reason, actedFor: origin)
            } else {
                await finish(req, ok: false, error: "nothing to undo", event: "failed", tier: tier, reason: reason, actedFor: hadRecord ? origin : nil)
            }
            return
        }
        guard let runner = runners.first(where: { $0.tools.contains(req.tool) }) else {
            await finish(req, ok: false, error: "unavailable", event: "failed", tier: tier, reason: reason)
            return
        }
        do {
            let out = try await runner.run(req)
            if let u = out.undo { undo.push(u) }
            if ActionPolicy.taints(tool: req.tool, args: req.args) && out.result.hasContent {
                taintedRequests.insert(req.requestId)
            }
            await finish(req, ok: true, result: out.result, undoId: out.undo?.id, event: "ran", tier: tier, reason: reason, actedFor: origin)
        } catch let f as ActionFailure {
            // Failure text can carry outside text (file names, app names the system listed).
            if ActionPolicy.taints(tool: req.tool, args: req.args) || f.details?.hasContent == true {
                taintedRequests.insert(req.requestId)
            }
            await finish(req, ok: false, result: f.details, error: f.message, event: "failed", tier: tier, reason: reason, actedFor: origin)
        } catch {
            await finish(req, ok: false, error: "failed", event: "failed", tier: tier, reason: reason, actedFor: origin)
        }
    }

    // MARK: - Internals

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { queue.append($0) }
    }

    private func release() {
        if queue.isEmpty { busy = false } else { queue.removeFirst().resume() }
    }

    private func tierName(_ t: ActionTier) -> String { ["auto", "confirm", "never"][t.rawValue] }

    /// Whether the line was saved.
    @discardableResult
    private func log(_ req: ActionRequest, _ event: String, tier: ActionTier, reason: String? = nil, outcome: String) -> Bool {
        let origin = activeTurn()?.origin ?? .typed
        do {
            try audit.append(AuditEvent(callId: req.callId, event: event, tool: req.tool, args: req.args,
                                        origin: origin.rawValue, tier: tierName(tier),
                                        reason: reason ?? req.reason, outcome: outcome))
            return true
        } catch {
            return false
        }
    }

    /// `actedFor`: a runner was started for a turn of this origin, so a line that can't be saved is something the owner has to hear about.
    private func finish(_ req: ActionRequest, ok: Bool, result: JSONValue? = nil, error: String? = nil, undoId: String? = nil,
                        event: String, tier: ActionTier, reason: String? = nil, actedFor: ChatStore.TurnOrigin? = nil) async {
        let saved = log(req, event, tier: tier, reason: reason, outcome: ok ? "ok" : (error ?? "failed"))
        if let origin = actedFor, !saved, warnedRequest != req.requestId {
            warnedRequest = req.requestId
            warn(Self.unlogged, origin == .pushToTalk || origin == .wake)
        }
        lastAction = LastAction(tool: req.tool, tier: tierName(tier), outcome: event)
        let params = ActionResultParams(callId: req.callId, ok: ok, result: result, error: error, undoId: undoId)
        _ = try? await brain.call("action.result", params, as: OkResult.self)
    }
}
