# Chat Window and Push-to-Talk Voice Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give Orion a native chat window with past conversations, restyle the popup into bubbles that share the window's conversation, and add push-to-talk with spoken replies.

**Architecture:** The brain gains four session RPCs so the app can list, open, start and continue conversations. In the app, one observable `ChatStore` (replacing `PopupModel`) holds the open conversation; the popup and a new `ChatWindow` both render it with shared bubble views. Voice lives in `app/Orion/Voice/` behind small protocols (`SpeechToText`, `TextToSpeech`, `AudioInput`, `AudioOutput`) so a `VoiceController` state machine is unit-tested with fakes and only thin FluidAudio adapters touch models.

**Tech Stack:** Python 3 brain (FastAPI WebSocket JSON-RPC, SQLite), Swift 6 / SwiftUI / AppKit, KeyboardShortcuts 3.1.0, FluidAudio 0.18.7 (Parakeet Ultra ASR, Phonon 31m TTS), AVAudioEngine.

**Spec:** `docs/superpowers/specs/2026-12-20-chat-and-voice-design.md` (parent: `docs/superpowers/specs/2026-12-18-orion-design.md`).

## Global Constraints

- Only Orion.app touches the mic; the brain only ever receives transcribed text.
- No audio, transcript or conversation leaves the Mac; nothing personal goes in the repo (tests use made-up text).
- The mic is open only while the owner holds the hotkey or the mic button.
- Voice must not slow typed chat or change the popup's hotkey, Esc and click-away behaviour.
- FluidAudio pinned `exact: "0.18.7"`, product `FluidAudio`. ASR: `AsrModelVersion.ultra`. TTS: `PocketTtsSmallManager(model: .phonon31m)`.
- Voice models live under `~/Library/Application Support/Orion/voice/` (ASR via `AsrModels.downloadAndLoad(to: <voice>/asr, version: .ultra)`, Phonon via `initialize(directory: <voice>/tts)`), downloaded once and warmed at launch.
- Trim Phonon's leading silence: drop samples before the first one whose magnitude exceeds 0.02 (M0: 128-178 ms of silence).
- ASR input is 16 kHz mono Float32; Phonon output is 24 kHz mono Float32.
- At the start of an utterance, "Ryan", "Hey Ryan" and "Okay/Ok Ryan" mean "Orion".
- Hold the popup hotkey more than 300 ms to talk; a shorter tap toggles the popup as today.
- `stop()` on speech must silence it within 200 ms.
- Conversation title = the first user message, trimmed, cut to 60 characters. No LLM titles.
- Menubar item name: "Open Chat". Replies are spoken by default only for turns started by voice.
- The persona prompt, style filter and `rules_v1.md` / `examples_v1.json` do not change.
- Swift: default MainActor isolation, small files, synchronized folder groups (new files are picked up automatically). App build/test: `xcodebuild -project app/Orion.xcodeproj -scheme Orion -destination 'platform=macOS' -derivedDataPath build/dd.noindex -allowProvisioningUpdates -onlyUsePackageVersionsFromResolvedFile [build|test]`. Brain tests: `cd brain && uv run pytest -q -p no:warnings`.
- Signing must not change (bundle ID, Personal Team identity, `/Applications/Orion.app`).
- After any live test with the Debug build, quit it and run `lsregister -u build/dd.noindex/Build/Products/Debug/Orion.app`, then make sure `/Applications/Orion.app` is running, so the owner sees one Orion.

## Review Focus

1. **Switching conversations while a reply streams** (sidebar click or "New chat" mid-reply): the running reply is cancelled first, its partial text stays in the old conversation, and the new one never shows its deltas. Test in Task 3.
2. **Sending to a conversation the brain no longer has** (unknown `session_id`): the brain answers -32602 "That conversation is gone."; the app shows it as an error turn and the next send starts fresh. Tests in Tasks 2 and 3.
3. **Hotkey held with the mic denied or models still downloading**: no recording starts, the popup shows the one-line note, and releasing the key does not also toggle the popup. Test in Task 10.
4. **Silence, or a hold with nothing said** (empty transcript): nothing is sent and the popup shows "Didn't catch that." Test in Task 10.
5. **Pressing the hotkey or mic while Orion is speaking**: speech stops before listening starts, and the old reply's remaining sentences are not spoken. Test in Task 10.

---

## Part A: Brain session RPCs

### Task 1: SessionStore list, get and new

**Files:**
- Modify: `brain/src/orion_brain/sessions.py`
- Test: `brain/tests/test_sessions.py`

**Interfaces:**
- Produces (in `sessions.py`):
  - `TITLE_CHARS = 60`
  - `@dataclass(frozen=True) class SessionInfo: id: str; started_at: str; last_activity_at: str; title: str`
  - `@dataclass(frozen=True) class StoredMsg: role: str; content: str; created_at: str`
  - `SessionStore.list(self, limit: int) -> list[SessionInfo]`: newest `last_activity_at` first (ties by rowid desc), only sessions with at least one user message; title = first user message by id, `.strip()`, first 60 chars.
  - `SessionStore.get(self, session_id: str) -> list[StoredMsg] | None`: all messages by id; `None` if the session does not exist.
  - `SessionStore.new(self) -> str`: inserts a session stamped `iso(now)` for both times and returns its id; `current()` returns it while it is under 900 s idle.
  - `SessionStore.exists(self, session_id: str) -> bool`
  - `SessionStore.touch(self, session_id: str) -> None`: sets `last_activity_at = iso(now)`, so a reopened conversation becomes the current one.

- [ ] **Step 1: Write the failing tests** (use the existing `clock` and `store` fixtures)

```python
def test_list_newest_first_with_titles(store, clock):
    long = "  plan the trip to Lisbon in March " + "x" * 80
    a = store.current(); store.add(a, "user", long)
    clock[0] = T0 + timedelta(seconds=901)
    b = store.current(); store.add(b, "user", "is 91 prime"); store.add(b, "assistant", "No.")
    out = store.list(10)
    assert [s.id for s in out] == [b, a]
    assert out[0].title == "is 91 prime"
    assert out[1].title == long.strip()[:60] and len(out[1].title) == 60

def test_list_skips_empty_and_respects_limit(store, clock):
    store.new()
    for i in range(3):
        clock[0] = T0 + timedelta(seconds=1000 * (i + 1))
        store.add(store.current(), "user", f"q{i}")
    assert [s.title for s in store.list(2)] == ["q2", "q1"]

def test_get_returns_messages_or_none(store):
    sid = store.current(); store.add(sid, "user", "hi"); store.add(sid, "assistant", "Hey.")
    msgs = store.get(sid)
    assert [(m.role, m.content) for m in msgs] == [("user", "hi"), ("assistant", "Hey.")]
    assert msgs[0].created_at == "2026-12-16T19:30:00.000+00:00"
    assert store.get("nope") is None

def test_new_becomes_current(store):
    old = store.current(); store.add(old, "user", "hi")
    fresh = store.new()
    assert fresh != old and store.current() == fresh

def test_touch_makes_an_old_session_current(store, clock):
    a = store.current(); store.add(a, "user", "first")
    clock[0] = T0 + timedelta(seconds=60)
    b = store.new(); store.add(b, "user", "second")
    clock[0] = T0 + timedelta(seconds=120)
    store.touch(a)
    assert store.current() == a and store.exists(a) and not store.exists("nope")
```

- [ ] **Step 2: Run them to see them fail**

Run: `cd brain && uv run pytest tests/test_sessions.py -q -p no:warnings`
Expected: FAIL with `AttributeError: 'SessionStore' object has no attribute 'list'`.

- [ ] **Step 3: Implement the five methods and two dataclasses in `sessions.py`.** Title via SQL subquery (`select content from messages where session_id = s.id and role = 'user' order by id limit 1`), trimmed and cut in Python. No schema change.

- [ ] **Step 4: Run the brain suite.** Expected: all pass (250 before, plus 5).

- [ ] **Step 5: Commit** `git add brain/src/orion_brain/sessions.py brain/tests/test_sessions.py && git commit -m "brain: list, open and start conversations in the session store"`

### Task 2: Session RPCs and `chat.send` with `session_id`

**Files:**
- Modify: `brain/src/orion_brain/brain.py` (handler table, three handlers), `brain/src/orion_brain/chat.py` (`send`, `_run`)
- Test: `brain/tests/test_chat.py`, `brain/tests/test_brain_startup.py`

**Interfaces:**
- Consumes: Task 1's `SessionStore.list/get/new/exists/touch`.
- Produces (wire, snake_case):
  - `chat.sessions.list {limit?: int = 50, 1..200}` → `{"sessions": [{"id","started_at","last_activity_at","title"}]}` (wrapped in an object so every result is a dict).
  - `chat.session.get {id: str}` → `{"id", "messages": [{"role","content","created_at"}]}`; unknown id → -32602 `"That conversation is gone."`
  - `chat.session.new {}` → `{"id"}`.
  - `chat.send {text, session_id?: str}` → `{"request_id"}`. With `session_id`, `_run` uses that session's history, adds to it and calls `touch`. An unknown id → -32602 `"That conversation is gone."`, raised from `send` before the reply starts.
  - `chat.py` constant `GONE_MESSAGE = "That conversation is gone."`

- [ ] **Step 1: Write the failing tests**

In `test_chat.py` (use the `svc` fixture; give the `run` helper an optional `session_id` that goes into the params):

```python
async def test_send_continues_the_given_session(svc):
    service, rec, conn = svc(FakeOllama(replies=[["March is mild."]]))
    store = service._sessions
    old = store.current(); store.add(old, "user", "plan Lisbon"); store.add(old, "assistant", "Sure.")
    other = store.new()
    await run(service, "what about weather", session_id=old)
    rows = conn.execute("select session_id, role from messages order by id").fetchall()
    assert [(r[0], r[1]) for r in rows[-2:]] == [(old, "user"), (old, "assistant")]
    assert store.current() == old and other != old

async def test_send_to_unknown_session_is_rejected(svc):
    service, rec, conn = svc(FakeOllama(replies=[["x"]]))
    with pytest.raises(RpcError) as e:
        await service.send({"text": "hi", "session_id": "gone"})
    assert e.value.code == INVALID_PARAMS and "That conversation is gone." in str(e.value.args)
```

In `test_brain_startup.py` (drive through `brain.dispatcher.handle` like the existing tests):

```python
async def test_session_rpcs_round_trip(tmp_path):
    brain = make_brain(tmp_path, FakeOllama(down=True))
    async def rpc(i, method, params=None):
        msg = {"jsonrpc": "2.0", "id": i, "method": method, **({"params": params} if params is not None else {})}
        r, _ = await brain.dispatcher.handle(json.dumps(msg))
        return json.loads(r)
    sid = (await rpc(1, "chat.session.new"))["result"]["id"]
    brain.sessions.add(sid, "user", "is 91 prime")
    top = (await rpc(2, "chat.sessions.list", {"limit": 5}))["result"]["sessions"][0]
    assert top["id"] == sid and top["title"] == "is 91 prime" and set(top) == {"id", "started_at", "last_activity_at", "title"}
    got = (await rpc(3, "chat.session.get", {"id": sid}))["result"]
    assert got["id"] == sid and got["messages"][0]["content"] == "is 91 prime"
    gone = await rpc(4, "chat.session.get", {"id": "nope"})
    assert gone["error"] == {"code": -32602, "message": "That conversation is gone."}
    assert (await rpc(5, "chat.sessions.list", {"limit": 0}))["error"]["code"] == -32602
    await brain.shutdown()
```

- [ ] **Step 2: Run them to see them fail**

Run: `cd brain && uv run pytest tests/test_chat.py tests/test_brain_startup.py -q -p no:warnings`
Expected: FAIL (method not found; `session_id` ignored).

- [ ] **Step 3: Implement.** Handlers in `brain.py` use pydantic params models (`_ListParams(limit: int = Field(50, ge=1, le=200))`, `_GetParams(id: str)`) with the existing `ValidationError → RpcError(INVALID_PARAMS, "Invalid params")` pattern, registered as `"chat.sessions.list"`, `"chat.session.get"`, `"chat.session.new"`. In `ChatService.send`: read `params.get("session_id")`; a value that is neither `None` nor `str` → `"Invalid params"`; an id that `exists()` rejects → `RpcError(INVALID_PARAMS, GONE_MESSAGE)`; pass it to `_run(rid, text, session_id)`, which uses `session_id or self._sessions.current()` and calls `touch` when an id was given.

- [ ] **Step 4: Run the brain suite.** Expected: all pass.

- [ ] **Step 5: Commit** `git add -A brain && git commit -m "brain: session RPCs; chat.send can continue a chosen conversation"`

---

## Part B: Shared chat state, popup restyle, chat window

### Task 3: ChatStore replaces PopupModel

**Files:**
- Create: `app/Orion/Chat/ChatStore.swift`
- Move: `app/Orion/Popup/ChatController.swift` → `app/Orion/Chat/ChatController.swift`
- Delete: `app/Orion/Popup/PopupModel.swift`
- Modify: `app/Orion/Brain/RPCTypes.swift`, `app/Orion/AppDelegate.swift`, `app/Orion/Popup/PopupView.swift`, `app/Orion/Popup/Hotkey.swift`, `app/Orion/DebugProbe.swift` (rename `PopupModel` → `ChatStore`, `model:` → `store:`)
- Test: rename `app/OrionTests/PopupModelTests.swift` → `ChatStoreTests.swift`; extend `ChatControllerTests.swift` and `RPCTypesTests.swift`

**Interfaces:**
- Produces (RPCTypes, all `nonisolated` Codable; camelCase via the existing snake_case coders):
  - `ChatSendParams { text: String; sessionId: String? }` — encodes no `session_id` key when nil (custom `encode(to:)` with `encodeIfPresent`).
  - `SessionsListParams { limit: Int }` → `SessionsListResult { sessions: [ConversationSummary] }`
  - `ConversationSummary: Identifiable, Equatable { id, startedAt, lastActivityAt, title: String }`
  - `SessionGetParams { id: String }` → `SessionGetResult { id: String; messages: [StoredMessage] }`; `StoredMessage { role, content, createdAt: String }`
  - `SessionNewResult { id: String }`
- Produces (`ChatStore`, `@Observable final class`): everything `PopupModel` had (same `Turn`, `Role`, `TurnState`, `sessionIdle`, `lostMessage`, `input`, `focusTick`, `turns`, `activeRequestId`, `lastActivity`, `beginUserTurn`, `attachRequest`, `apply`, `showError`, `markCancelled`, `connectionLost`, `prepareForShow`), plus:
  - `private(set) var sessionId: String?` — nil means "the brain's current conversation".
  - `var conversations: [ConversationSummary] = []`
  - `enum TurnOrigin { case typed, voice }` and `private(set) var origin: TurnOrigin = .typed` (set by `beginUserTurn(_:at:origin:)`, default `.typed`).
  - `func load(_ id: String, messages: [StoredMessage])`: replaces `turns` with `.done` turns (role `"user"` → `.user`, anything else `.assistant`), sets `sessionId`.
  - `func startNew(id: String)`: clears `turns`, sets `sessionId = id`.
  - `func forgetSession()`: `sessionId = nil`.
  - `prepareForShow` after 15 idle minutes also sets `sessionId = nil`.
- Produces (`ChatController`, now `init(brain: any BrainRPC, store: ChatStore, now: @escaping () -> Date = Date.init)`; property `store`):
  - `func submit(origin: ChatStore.TurnOrigin = .typed) async` — sends `ChatSendParams(text:, sessionId: store.sessionId)`; on `BrainClientError.rpc(_, "That conversation is gone.")` it also calls `store.forgetSession()`.
  - `stop() async`, `handle(_:)` unchanged.
  - `func refreshConversations() async` — `chat.sessions.list` limit 50 → `store.conversations`; on error the list is left as it was.
  - `func open(_ id: String) async` — `cancelActive()` first, then `chat.session.get` → `store.load`; on error `store.showError`.
  - `func newConversation() async` — `cancelActive()` first, then `chat.session.new` → `store.startNew`.

- [ ] **Step 1: Rename the tests and write the new failing ones** (in `ChatControllerTests`, with `FakeBrain`):

```swift
@Test func submitSendsTheOpenConversation() async {
    let brain = FakeBrain(); brain.replies["chat.send"] = .success(#"{"request_id":"r1"}"#)
    let store = ChatStore(); store.startNew(id: "s9"); store.input = "hi"
    await ChatController(brain: brain, store: store).submit()
    #expect(brain.calls.last?.params == #"{"session_id":"s9","text":"hi"}"#)
}
@Test func openingAnotherConversationCancelsTheRunningReply() async {
    let brain = FakeBrain()
    brain.replies["chat.send"] = .success(#"{"request_id":"r1"}"#)
    brain.replies["chat.cancel"] = .success(#"{"ok":true}"#)
    brain.replies["chat.session.get"] = .success(#"{"id":"old","messages":[{"role":"user","content":"plan Lisbon","created_at":"2026-12-16T19:30:00.000+00:00"}]}"#)
    let store = ChatStore(); let chat = ChatController(brain: brain, store: store)
    store.input = "hi"; await chat.submit()
    await chat.open("old")
    #expect(brain.calls.map(\.method) == ["chat.send", "chat.cancel", "chat.session.get"])
    #expect(store.sessionId == "old" && store.turns.map(\.text) == ["plan Lisbon"])
    chat.handle(.chatDelta(requestId: "r1", text: "late"))
    #expect(store.turns.map(\.text) == ["plan Lisbon"])
}
@Test func goneConversationStartsFreshNextTime() async {
    let brain = FakeBrain(); brain.replies["chat.send"] = .failure(.rpc(code: -32602, message: "That conversation is gone."))
    let store = ChatStore(); store.startNew(id: "gone"); store.input = "hi"
    await ChatController(brain: brain, store: store).submit()
    #expect(store.sessionId == nil && store.turns.last?.state == .error)
}
@Test func newConversationClearsTurns() async {
    let brain = FakeBrain(); brain.replies["chat.session.new"] = .success(#"{"id":"n1"}"#)
    let store = ChatStore(); store.beginUserTurn("old", at: .now)
    await ChatController(brain: brain, store: store).newConversation()
    #expect(store.turns.isEmpty && store.sessionId == "n1")
}
```

In `ChatStoreTests` add `idleClearsTheChosenConversation` (`startNew(id: "s1")`, then `prepareForShow(now: t0 + 900)` after a turn at `t0` → `sessionId == nil`). In `RPCTypesTests` add `chatSendOmitsNilSessionId` (encodes `{"text":"hi"}`) and `sessionsListDecodes` (snake_case JSON → `ConversationSummary` with `lastActivityAt`).

- [ ] **Step 2: Run the app tests to see them fail.** Expected: compile errors (`ChatStore` not found).

- [ ] **Step 3: Implement.** Move PopupModel's code into `ChatStore` unchanged, add the members above, update the controller and every caller.

- [ ] **Step 4: Run the app tests.** Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 5: Commit** `git add -A app/Orion app/OrionTests && git commit -m "app: one ChatStore shared by popup and window; open and start conversations"`

### Task 4: Contract test for the session RPCs

**Files:**
- Test: `app/OrionTests/BrainContractTests.swift`

**Interfaces:**
- Consumes: Task 2's wire shapes and Task 3's Swift types.

- [ ] **Step 1: Write the test** `sessionsRoundTripWithTheRealBrain` inside the existing `.serialized` suite, using its brain-launch helper: `chat.session.new` → id; `chat.send` with that `sessionId` and text "what time is it in tokyo" (clock path, works with Ollama down) → wait for `chatDone`; `chat.sessions.list` (limit 5) → the first summary has that id and title "what time is it in tokyo"; `chat.session.get` → roles `["user","assistant"]`; `chat.session.get` with id "nope" → throws `BrainClientError.rpc(code: -32602, message: "That conversation is gone.")`.
- [ ] **Step 2: Run the app tests.** Expected: `** TEST SUCCEEDED **`, contract tests run (not skipped).
- [ ] **Step 3: Commit** `git commit -am "app: contract test for the session RPCs"`

### Task 5: Bubbles and the restyled popup

**Files:**
- Create: `app/Orion/Chat/MessageBubble.swift`, `app/Orion/Chat/TranscriptView.swift`, `app/Orion/Chat/ComposerBar.swift`
- Modify: `app/Orion/Popup/PopupView.swift`, `app/Orion/Popup/Hotkey.swift`, `app/Orion/AppDelegate.swift`

**Interfaces:**
- Consumes: Task 3's `ChatStore`, `ChatController`.
- Produces:
  - `struct MessageBubble: View { let turn: ChatStore.Turn }` — owner: right-aligned, `Color.accentColor` fill, white text; Orion: left-aligned, `.quaternary` fill; corner radius 16; max width 80% of the row; text selectable; "(stopped)" suffix and secondary text for `.cancelled` / `.error` as today; three animated dots while an assistant turn is `.streaming` with empty text.
  - `struct TranscriptView: View { let store: ChatStore; let status: String? }` — `ScrollView` + `LazyVStack(spacing: 8)` of bubbles, `.defaultScrollAnchor(.bottom)`, status line on top when non-nil.
  - `struct ComposerBar: View { @Bindable var store: ChatStore; let chat: ChatController; let voice: VoiceController?; let compact: Bool }` — `TextField(axis: .vertical)` growing 1-6 lines; Return sends, Shift-Return adds a line; Stop button while `activeRequestId != nil`; a mic button only when `voice` is non-nil (Task 10 passes it; until then nil). Declare `VoiceController` as an empty placeholder class in `app/Orion/Voice/VoiceController.swift` in this task so the parameter type exists; Task 10 fills it in.
  - `PopupPresenter.init(store:controller:status:openWindow: @escaping () -> Void)`.
- Popup layout: width 560, `.thickMaterial`, same panel, hotkey, Esc and click-away. Composer row on top (compact) with an "open in window" button (`arrow.up.left.and.arrow.down.right`, help "Open in chat window") that hides the popup and calls `openWindow`; bubble transcript below; max total height 480. Until Task 6, `openWindow` is `{}`.

- [ ] **Step 1: Build and run the app tests** (layout has no unit tests; behaviour is unchanged). Expected: `** TEST SUCCEEDED **`.
- [ ] **Step 2: Live check** with the Debug build and `scripts/orion-probe.swift`: `show`; `ask is 91 prime`; wait; `dump` → user and assistant turns `done`, `popupVisible` true; `hide`. Quit and unregister the Debug build.
- [ ] **Step 3: Commit** `git add -A app/Orion && git commit -m "app: bubble transcript and restyled popup"`

### Task 6: The chat window

**Files:**
- Create: `app/Orion/Chat/ChatWindow.swift`, `app/Orion/Chat/ChatView.swift`, `app/Orion/Chat/ConversationList.swift`
- Modify: `app/Orion/MenuContent.swift` ("Open Chat" item right after "Ask Orion…"), `app/Orion/OrionApp.swift`, `app/Orion/AppDelegate.swift` (own the `ChatWindow`; pass `openWindow: { chatWindow.show() }` to the popup; `applicationShouldHandleReopen` with no visible windows opens the chat window instead of the popup), `app/Orion/DebugProbe.swift`
- Test: `app/OrionTests/ConversationListTests.swift`

**Interfaces:**
- Consumes: Task 3's `ChatController.refreshConversations/open/newConversation`; Task 5's views.
- Produces:
  - `final class ChatWindow { init(store: ChatStore, chat: ChatController); func show(); func close(); var isOpen: Bool }` — style `[.titled, .closable, .resizable, .miniaturizable]`, title "Orion", default size 820×600, min 560×400, frame autosave name "OrionChat". `show()` follows the existing window pattern (`NSApp.activate()`, reuse, `makeKeyAndOrderFront`, `DockPresence.shared.update()`) and starts `chat.refreshConversations()`.
  - `ChatView`: `NavigationSplitView`. Sidebar `ConversationList`: sections by `lastActivityAt`, rows show titles, selection bound to `store.sessionId` (selecting calls `chat.open(id)`), toolbar "New chat" button (`square.and.pencil`) calls `chat.newConversation()`, empty text "No conversations yet". Detail: `TranscriptView` + `ComposerBar(compact: false)`. After each `chatDone` while the window is open, refresh the list.
  - `ConversationList.sections(_ items: [ConversationSummary], now: Date, calendar: Calendar) -> [(title: String, items: [ConversationSummary])]` (static, pure): "Today", "Yesterday", "Previous 7 days", "Older"; empty sections dropped; `lastActivityAt` parsed with `ISO8601DateFormatter` (`.withInternetDateTime, .withFractionalSeconds`).
  - Probe commands `chat show`, `chat close`, `chat new`, `chat open <index>` (index into `store.conversations`); dump fields `chatOpen`, `sessionId`, `conversations` (titles).

NOTE (after Task 3 review): `store.sessionId` is nil while the brain uses its own current conversation (at launch, after idle), so nothing would be selected. Fix: add `ChatStore.adopt(_ id: String)` (sets `sessionId` only, keeps turns), and in `refreshConversations`, when `store.sessionId == nil` and `store.turns` is not empty, adopt `conversations.first?.id` (the brain's current one is the newest). Test it (`refreshAdoptsTheCurrentConversation`). The sidebar selection is a custom `Binding` whose setter calls `chat.open(id)` (`sessionId` is `private(set)`).

- [ ] **Step 1: Write the failing test** `groupsByDay`: four summaries stamped now, −1 day, −3 days and −30 days (UTC calendar) → section titles `["Today", "Yesterday", "Previous 7 days", "Older"]`, one item each; a list with only "now" items → `["Today"]`.
- [ ] **Step 2: Run it to see it fail.** Expected: compile error.
- [ ] **Step 3: Implement the window, views and probe commands.**
- [ ] **Step 4: Run the app tests.** Expected: `** TEST SUCCEEDED **`.
- [ ] **Step 5: Live check** with the Debug build: `chat show` → `chatOpen` true and `inDock` true; `ask is 91 prime`, wait → the same turns appear in the dump while the window is open; `chat new` → `turns` empty, new `sessionId`; `chat open 0` → the "is 91 prime" turns are back; `chat close` → `inDock` false. Quit and unregister the Debug build.
- [ ] **Step 6: Commit** `git add -A app/Orion app/OrionTests && git commit -m "app: chat window with past conversations"`

---

## Part C: Push-to-talk voice

### Task 7: FluidAudio and the voice models

**Files:**
- Modify: `app/Orion.xcodeproj/project.pbxproj` (package `https://github.com/FluidInference/FluidAudio`, exact 0.18.7, product `FluidAudio`, Orion target only), `app/Orion.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`, `app/Orion/OrionPaths.swift` (add `voiceDir` = `<appSupport>/voice`), `app/Orion/AppDelegate.swift`
- Create: `app/Orion/Voice/VoiceProtocols.swift`, `app/Orion/Voice/VoiceModels.swift`, `app/Orion/Voice/FluidSpeech.swift`
- Test: `app/OrionTests/VoiceModelsTests.swift`

**Interfaces:**
- Produces (`VoiceProtocols.swift`):
  - `protocol SpeechToText: AnyObject { func transcribe(_ samples16k: [Float]) async throws -> String }`
  - `protocol TextToSpeech: AnyObject { func synthesize(_ sentence: String, voice: String) async throws -> [Float] }` (24 kHz, leading silence trimmed)
  - `protocol VoiceLoader { func load(dir: URL, progress: @escaping (Double) -> Void) async throws -> (any SpeechToText, any TextToSpeech) }`
  - `enum VoiceReadiness: Equatable { case notLoaded, loading(Double), ready, failed(String) }`
  - `func trimLeadingSilence(_ s: [Float], threshold: Float = 0.02) -> [Float]` (free, pure, `nonisolated`)
- Produces (`VoiceModels`, `@Observable final class`): `init(dir: URL, loader: any VoiceLoader)`, `private(set) var readiness: VoiceReadiness`, `func warm() async` (idempotent: concurrent or repeated calls load once; progress 0…1), `private(set) var stt: (any SpeechToText)?`, `private(set) var tts: (any TextToSpeech)?`.
- Produces (`FluidSpeech.swift`): `FluidLoader: VoiceLoader` (ASR: `AsrModels.downloadAndLoad(to: dir/"asr", version: .ultra)` then `AsrManager().loadModels`; TTS: `PocketTtsSmallManager(model: .phonon31m).initialize(directory: dir/"tts")`), `FluidSTT` (fresh `TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)` per call), `FluidTTS` (`synthesizeSamples(text:voice:)` then `trimLeadingSilence`).
- `AppDelegate` starts `voiceModels.warm()` in a utility-priority task after the brain first connects, so it doesn't delay the first typed reply.
- If SwiftPM also fetches FluidAudio's NemoTextProcessing binary target (a release asset from FluidInference's own GitHub, the same publisher as the approved models), accept it.

- [ ] **Step 1: Write the failing tests:** `trimDropsLeadingSilence` (`[0, 0.001, -0.01, 0.5, 0.0, 0.3]` → `[0.5, 0.0, 0.3]`; all-silent input → `[]`; a loud first sample is kept); `warmReportsReadyWithAFakeLoader` (fake loader reports 0.5 then returns fakes → `readiness == .ready`, `stt != nil`, `tts != nil`); `warmFailureIsReported` (loader throws → `.failed` with a non-empty message); `warmTwiceLoadsOnce` (two concurrent `warm()` calls → loader called once).
- [ ] **Step 2: Run them to see them fail.** Expected: compile errors.
- [ ] **Step 3: Add the package and implement.** Resolve the package once without `-onlyUsePackageVersionsFromResolvedFile`, then use the normal command.
- [ ] **Step 4: Run the app tests.** Expected: `** TEST SUCCEEDED **` (no test loads real models).
- [ ] **Step 5: Commit** `git add -A app && git commit -m "app: FluidAudio voice models, warmed at launch"`

### Task 8: Mic capture and transcript clean-up

**Files:**
- Create: `app/Orion/Voice/MicCapture.swift`, `app/Orion/Voice/TranscriptCleanup.swift`
- Test: `app/OrionTests/TranscriptCleanupTests.swift`

**Interfaces:**
- Produces:
  - `enum MicPermission { case granted, denied, undetermined }`
  - `protocol AudioInput: AnyObject { var permission: MicPermission { get }; func requestPermission() async -> Bool; func start() throws; func stop() -> [Float] }`
  - `final class MicCapture: AudioInput` — `AVAudioEngine` input tap; `setVoiceProcessingEnabled(true)` on the input node at `start()` and false after `stop()`; converts to 16 kHz mono Float32; `stop()` stops the engine and returns all samples. Permission via `AVCaptureDevice.authorizationStatus(for: .audio)` / `requestAccess(for: .audio)`.
  - `enum TranscriptCleanup { static func clean(_ s: String) -> String; static func resampleTo16k(_ samples: [Float], from rate: Double) -> [Float] }` — `clean` trims; at the start only, a leading `(hey|okay|ok)?` followed by the word `ryan` (case-insensitive) keeps the greeting as typed and replaces the name with "Orion"; returns "" when there are no letters or digits. `resampleTo16k` is linear interpolation.

- [ ] **Step 1: Write the failing tests:** `"Hey Ryan, pause the music."` → `"Hey Orion, pause the music."`; `"ok ryan set a timer"` → `"ok Orion set a timer"`; `"Ryan, what's next"` → `"Orion, what's next"`; `"call Ryan later"` unchanged; `"Ryanair flights"` unchanged; `"  ...  "` → `""`; `resampleTo16k` of 48 000 samples at 48 000 Hz returns 16 000 samples.
- [ ] **Step 2: Run them to see them fail.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the app tests.** Expected: `** TEST SUCCEEDED **`.
- [ ] **Step 5: Commit** `git add -A app && git commit -m "app: mic capture and Orion-for-Ryan transcript fix"`

### Task 9: Speaker

**Files:**
- Create: `app/Orion/Voice/Speaker.swift`, `app/Orion/Voice/AudioPlayer.swift`
- Test: `app/OrionTests/SpeakerTests.swift`

**Interfaces:**
- Consumes: `TextToSpeech` (Task 7).
- Produces:
  - `protocol AudioOutput: AnyObject { func play(_ samples24k: [Float]) async; func stopNow() }`; real `AudioPlayer: AudioOutput` uses `AVAudioEngine` + `AVAudioPlayerNode` with a 24 kHz mono Float32 format; `stopNow()` stops the node at once.
  - `@Observable final class Speaker { init(tts: any TextToSpeech, output: any AudioOutput); var voice: String; private(set) var isSpeaking: Bool; func enqueue(_ sentence: String); func stop() }` — speaks sentences strictly in order, synthesising the next while the current plays; `stop()` clears the queue, calls `stopNow()`, and discards any synthesis still in flight (a generation counter).

- [ ] **Step 1: Write the failing tests** with a fake TTS (returns 240 samples of 0.1, records sentences) and a fake output (records plays; `play` suspends until the test releases it): `speaksInOrder` (enqueue "One.", "Two."; release both → TTS saw `["One.", "Two."]`, two plays); `stopDropsTheRest` (enqueue three, `stop()` during the first play → `stopNow` called once, no second play after release, `isSpeaking == false`); `enqueueAfterStopSpeaksAgain`.
- [ ] **Step 2: Run them to see them fail.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the app tests.** Expected: `** TEST SUCCEEDED **`.
- [ ] **Step 5: Commit** `git add -A app && git commit -m "app: Speaker queues sentences and stops at once"`

### Task 10: Push-to-talk

**Files:**
- Modify: `app/Orion/Voice/VoiceController.swift` (fill in the Task 5 placeholder), `app/Orion/Popup/Hotkey.swift` (key-down/key-up), `app/Orion/Chat/ComposerBar.swift` (mic button), `app/Orion/Chat/ChatController.swift` (speak replies), `app/Orion/AppDelegate.swift`, `app/Orion/DebugProbe.swift`
- Create: `app/Orion/Voice/HoldDetector.swift`, `app/Orion/Voice/SpeechPolicy.swift`
- Test: `app/OrionTests/VoiceControllerTests.swift`, `app/OrionTests/HoldDetectorTests.swift`

**Interfaces:**
- Consumes: `AudioInput`, `TranscriptCleanup.clean` (Task 8); `VoiceModels` (Task 7); `Speaker` (Task 9); `ChatStore`, `ChatController.submit(origin:)` (Task 3).
- Produces:
  - `enum VoiceState: Equatable { case idle, listening, transcribing, unavailable }`
  - `@Observable final class VoiceController { init(mic: any AudioInput, models: VoiceModels, speaker: Speaker, store: ChatStore, chat: ChatController); private(set) var state: VoiceState; private(set) var note: String?; func begin() async; func end() async }`
    - `begin()`: clears `note`; calls `speaker.stop()` first; models not `.ready` → `note = "Getting the voice ready…"` (plus `" N%"` while `.loading`), stays `.idle`; permission `.undetermined` → `requestPermission()`; denied → `note = "Orion can't hear you. Allow the microphone in System Settings."`, `state = .unavailable`; otherwise `mic.start()`, `state = .listening`.
    - `end()`: only from `.listening`: `samples = mic.stop()`, `state = .transcribing`, `text = TranscriptCleanup.clean(try await stt.transcribe(samples))`; empty or a thrown error → `note = "Didn't catch that."`, nothing sent; otherwise `store.input = text` and `await chat.submit(origin: .voice)`; finally `state = .idle`.
  - `struct HoldDetector { static let threshold: Duration = .milliseconds(300); mutating func keyDown(at: ContinuousClock.Instant); func isHold(at: ContinuousClock.Instant) -> Bool; mutating func keyUp(at: ContinuousClock.Instant) -> Bool }` (`keyUp` returns true when the press lasted more than the threshold).
  - Hotkey: `KeyboardShortcuts.onKeyDown(for: .togglePopup)` records the press and starts a 300 ms task that, if the key is still down, shows the popup (no chime) and calls `voice.begin()`. `onKeyUp`: if listening began → `voice.end()` (popup stays open); otherwise toggle as today. While a note is showing (denied, not ready), key-up never also toggles the popup.
  - Mic button in `ComposerBar`: press-and-hold calls `begin()` / `end()` (a `DragGesture(minimumDistance: 0)`); a red pulsing ring while `.listening`, a spinner while `.transcribing`; `note` shows under the composer, with an "Open Settings" button (`x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone`) when `.unavailable`.
  - `enum SpeakReplies: String { case voiceTurns, always, never }`, stored in `UserDefaults` key `speakReplies`, default `.voiceTurns`. `enum SpeechPolicy { static func shouldSpeak(origin: ChatStore.TurnOrigin, setting: SpeakReplies) -> Bool }`. `ChatController` gets an optional `speaker: Speaker?` and `speakSetting: () -> SpeakReplies`; each `chatDelta` for the active request is enqueued when `shouldSpeak` is true; `submit` and `stop` call `speaker?.stop()` first.
  - DEBUG only: env var `ORION_FAKE_MIC_WAV` (path to a 16 kHz mono WAV) makes `AppDelegate` use a file-backed `AudioInput`; probe commands `voice begin`, `voice end`; dump fields `voiceState`, `voiceNote`, `speaking`.

NOTE (after Tasks 5-8 review): pass the `VoiceController` to both `ChatWindow(store:chat:voice:)` and `PopupView` (via `PopupPresenter`) so the mic button shows in both; keep ComposerBar's Shift-Return handling. If `mic.start()` throws, set `note = "Orion can't use the microphone right now."` and stay `.idle`. `VoiceModels.readiness` is `private(set)`: for `notReadyModelsShowProgress` use a fake loader that reports 0.4 then waits, and yield before checking. Add `voiceState`, `voiceNote`, `speaking` next to the existing `voiceReadiness` dump field. `swift scripts/orion-probe.swift` can hang in the interpreter; compile it once with `swiftc` into the scratchpad if so.

- [ ] **Step 1: Write the failing tests** (fake mic, fake STT, fake TTS and output, `FakeBrain`):
  - `holdThenReleaseSendsTheTranscriptAsAVoiceTurn`: STT returns "Hey Ryan, is 91 prime" → last `chat.send` params `{"text":"Hey Orion, is 91 prime"}`, `store.origin == .voice`, mic started once and stopped once, `state == .idle`.
  - `emptyTranscriptSendsNothing`: STT returns "  " → no `chat.send` call, `note == "Didn't catch that."`.
  - `deniedMicShowsTheNoteAndNeverRecords`: permission `.denied` → `state == .unavailable`, mic `start` never called; `end()` sends nothing.
  - `notReadyModelsShowProgress`: readiness `.loading(0.4)` → `note == "Getting the voice ready… 40%"`, mic never started.
  - `beginStopsSpeechFirst`: speaker mid-sentence → after `begin()` the fake output recorded `stopNow` before the mic's `start`.
  - `typedTurnsAreNotSpokenByDefault` and `voiceTurnsAreSpoken`: with `.voiceTurns`, deltas reach the fake TTS only for the voice turn; `alwaysSpeaksTypedTurns` with `.always`.
  - `HoldDetectorTests`: key-up 299 ms after key-down → tap (`false`); 301 ms → hold (`true`).
- [ ] **Step 2: Run them to see them fail.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the app tests.** Expected: `** TEST SUCCEEDED **`.
- [ ] **Step 5: Live check** with the Debug build launched with `ORION_FAKE_MIC_WAV` pointing at a WAV made in the scratchpad with `say -o <scratchpad>/q.wav --data-format=LEF32@16000 "is ninety one prime"`: `voice begin`, `voice end`, wait → a user turn about 91 being prime and a reply; `voiceState` back to `idle`. Quit and unregister the Debug build.
- [ ] **Step 6: Commit** `git add -A app && git commit -m "app: push-to-talk from the hotkey and the mic button"`

### Task 11: Voice settings

**Files:**
- Create: `app/Orion/Settings/VoiceSettingsSection.swift`, `app/Orion/Voice/VoiceChoice.swift`
- Modify: `app/Orion/Settings/SettingsView.swift`, `app/Orion/AppDelegate.swift` (pass the speaker and voice models to Settings)
- Test: `app/OrionTests/VoiceSettingsTests.swift`

**Interfaces:**
- Consumes: `Speaker.voice` (Task 9), `SpeakReplies` (Task 10), `VoiceModels.readiness` (Task 7).
- Produces:
  - `enum VoiceChoice { static let all: [(id: String, name: String)] = [("en_gb_Hugh","Hugh"), ("en_gb_Edwin","Edwin"), ("en_gb_Alfie","Alfie")]; static func current(_ d: UserDefaults) -> String }` — `UserDefaults` key `voice`; default and fallback for unknown values `"en_gb_Hugh"`.
  - A "Voice" section in Settings: each voice as a radio choice with a play button that speaks "Hi, I'm Orion. This is how I sound." in that voice; a "Speak replies" picker: "When I talk to Orion" (`.voiceTurns`), "Always", "Never"; a readiness line: "Voice ready", "Getting the voice ready… N%", or the failure text. Choosing a voice sets `Speaker.voice`.

- [ ] **Step 1: Write the failing tests:** `defaultVoiceIsHugh` (fresh suite defaults → `"en_gb_Hugh"`), `unknownStoredVoiceFallsBackToHugh`, `speakRepliesDefaultsToVoiceTurns`.
- [ ] **Step 2: Run them to see them fail.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the app tests.** Expected: `** TEST SUCCEEDED **`.
- [ ] **Step 5: Commit** `git add -A app && git commit -m "app: voice settings with three voices to choose from"`

### Task 12: Install and the owner's checks

**Files:**
- Modify: `CLAUDE.md`, `README.md` (status lines)

- [ ] **Step 1: Full suites.** Brain → all pass; app → `** TEST SUCCEEDED **` with the contract tests run, not skipped.
- [ ] **Step 2: Install** with `BUILD_NUMBER=<next> scripts/install.sh` → 9 PASS; `lsregister -f /Applications/Orion.app`; Orion running; only `/Applications/Orion.app` registered.
- [ ] **Step 3: Owner checks**, asked once as one list because they need eyes and ears: the popup and window look right; holding Cmd+Option+O and saying "Hey Orion, what time is it in Tokyo" gets a spoken answer; pressing the hotkey mid-answer stops the voice; choose a voice in Settings. The first mic use shows macOS's microphone prompt, which the owner allows.
- [ ] **Step 4: Update the status lines and commit** `git commit -am "Chat window and push-to-talk voice done"`
