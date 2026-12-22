"""The agent loop: Qwen with tools, policy, and the action bridge. T0 (router) comes in Task 4."""
from __future__ import annotations

import asyncio
import json
import logging
import re
from collections.abc import AsyncIterator, Callable
from dataclasses import dataclass, field
from datetime import datetime
from zoneinfo import ZoneInfo

from .dates import fix
from .gate import ModelGate
from .ollama import Delta, OllamaClient, OllamaError, ToolCall, ToolCalls
from .persona.stream_filter import SentenceFilter
from .prompt import CORRECTIVE_NOTE, PrefixHolder, build_messages
from .router import ONE_TIME_ONLY, Fast, confirmed, route, wants_repeat
from .rpc import Notify
from .sessions import SessionStore
from .tools.bridge import ActionBridge
from .tools.policy import decide
from .tools.registry import REGISTRY, Tier
from .tools.summaries import done_reply, summary

log = logging.getLogger("orion_brain.agent")

CHAT_TEMPERATURE = 0.7
CHAT_NUM_PREDICT = 400
MAX_ROUNDS = 4
MAX_CALLS = 6
ON_IT = "On it."
# More than one thing asked: the model gets another round after the first action.
_COMPOUND = re.compile(r"\b(?:and|then|also|plus|after)\b|[,;&]", re.I)
LIMIT_REPLY = "I stopped after six steps."
FALLBACK_REPLY = "I lost my train of thought there. Try me again?"


@dataclass
class TurnCtx:
    rid: str
    sid: str
    text: str
    origin: str
    history: list
    prefix: PrefixHolder
    local: datetime
    tz: str
    client: OllamaClient
    gate: ModelGate
    sessions: SessionStore
    bridge: ActionBridge
    notify: Notify
    tools: list[dict] | None
    first_token_timeout: float
    emitted: list[str] = field(default_factory=list)


@dataclass
class _State:
    tool_msgs: list[dict] = field(default_factory=list)
    actions_done: list[str] = field(default_factory=list)
    calls: int = 0
    rounds: int = 0
    result_text: list[str] = field(default_factory=list)
    limit_hit: bool = False


async def _stream(ctx: TurnCtx, messages: list[dict]) -> AsyncIterator[Delta | ToolCalls]:
    stream = ctx.client.stream_chat(
        messages, tools=ctx.tools, temperature=CHAT_TEMPERATURE, num_predict=CHAT_NUM_PREDICT
    ).__aiter__()
    first = True
    try:
        while True:
            try:
                if first:
                    item = await asyncio.wait_for(stream.__anext__(), ctx.first_token_timeout)
                else:
                    item = await stream.__anext__()
            except StopAsyncIteration:
                return
            except TimeoutError as e:
                raise OllamaError("first token timeout") from e
            first = False
            if isinstance(item, (Delta, ToolCalls)):
                yield item
    finally:
        await stream.aclose()


async def _emit(ctx: TurnCtx, sentences: list[str]) -> None:
    for s in sentences:
        piece = s if not ctx.emitted else " " + s
        ctx.emitted.append(piece)
        await ctx.notify("chat.delta", {"request_id": ctx.rid, "text": piece})


def _nonempty(value: object) -> bool:
    if isinstance(value, dict):
        return any(_nonempty(v) for v in value.values())
    if isinstance(value, (list, tuple)):
        return any(_nonempty(v) for v in value)
    return bool(value)


# Error texts the app sends for its own refusals and misses; anything else may carry outside text.
# The app's settings hints (media, Reminders, Calendar): Orion's own text, said as they are.
PERMISSION_HINTS = {
    *(f"Orion isn't allowed to control {a}. Allow it in Privacy & Security → Automation." for a in ("Spotify", "Music", "Google Chrome", "Safari")),
    *(f"Orion isn't allowed to use {a}. Allow it in Privacy & Security → {a}." for a in ("Reminders", "Calendar")),
}
FIXED_ERRORS = {None, "", "not allowed", "declined", "no answer", "cancelled", "paused", "unavailable",
                "failed", "nothing to undo", "no such app", "no such file", "no such timer", "no such tab", "no browser is open", "the browser didn't answer", "too many timers",
                "Spotify isn't available", "Music isn't available", "the player didn't answer",
                "clipboard is private", "range is at most 31 days", *PERMISSION_HINTS}


async def _run_call(ctx: TurnCtx, st: _State, call: ToolCall, *, announce: bool = True,
                    owner: str | None = None, exact: bool = False) -> dict:
    """Policy, then the app. Returns the content of the tool message. `owner` is the owner's own earlier
    request when this turn is only a "yes" to it. `exact`: a rule built the call from this turn's own
    words with no model involved, so outside text the session read cannot have shaped it (owner's call,
    2026-12-22: such commands don't ask after a song or calendar lookup)."""
    tainted = ctx.sessions.is_tainted(ctx.sid) and not exact
    d = decide(call.name, call.arguments, owner or ctx.text, tainted, ctx.local)
    if d.tier >= Tier.NEVER or d.args is None:
        log.info("tool call refused: %s", call.name if call.name in REGISTRY else "unknown")
        return {"ok": False, "error": "not allowed"}
    spec = REGISTRY[call.name]
    summ = summary(call.name, d.args)
    if announce and st.calls == 0 and ctx.origin != "typed" and not ctx.emitted:
        await _emit(ctx, [ON_IT])
    st.calls += 1
    res = await ctx.bridge.run(
        ctx.rid, call.name, d.args.model_dump(mode="json"), d, summ,
        tainted=tainted,
    )
    ok = bool(res.get("ok"))
    if ok:
        st.actions_done.append(summ)
    err = res.get("error")
    ctx.sessions.add(ctx.sid, "action", f"[action] {summ}: " + ("ok" if ok else f"failed ({err or 'error'})"),
                     request_id=ctx.rid)
    out: dict = {"ok": ok}
    if not ok:
        details = res.get("result")
        if err in FIXED_ERRORS and not _nonempty(details):
            out["error"] = err or "failed"
            return out
        # Failure text that is not one of ours (names the system listed, runner output) is outside
        # text: the session is tainted and the model sees it only as untrusted data.
        ctx.sessions.taint(ctx.sid)
        out["error"] = "failed"
        out["untrusted_data"] = {"error": err, "details": details}
        return out
    result = res.get("result")
    if result is not None:
        taints = spec.taints or (call.name == "media" and d.args.action == "now_playing")  # type: ignore[attr-defined]
        if taints and _nonempty(result):
            ctx.sessions.taint(ctx.sid)
            out["untrusted_data"] = result
        else:
            out["result"] = result
        st.result_text.append(json.dumps(result, default=str))
    return out


def _tool_call_message(calls: tuple[ToolCall, ...]) -> dict:
    return {"role": "assistant", "content": "",
            "tool_calls": [{"function": {"name": c.name, "arguments": c.arguments}} for c in calls]}


def _left(seconds: int) -> str:
    n = max(1, int(seconds))
    if n < 60:
        return f"{n} second{'' if n == 1 else 's'}"
    if n < 3600:
        m = round(n / 60)
        return f"{m} minute{'' if m == 1 else 's'}"
    h, m = divmod(round(n / 60), 60)
    out = f"{h} hour{'' if h == 1 else 's'}"
    return out + (f" {m} minute{'' if m == 1 else 's'}" if m else "")


def _fast_reply(fast: Fast, ok: bool, result: object) -> str:
    if not ok:
        return fast.reply_fail
    res = result if isinstance(result, dict) else {}
    if fast.tool == "quit_app" and res.get("message"):
        return f"I asked {fast.args['name']} to quit, but it may be waiting for you to save."
    if fast.tool == "undo_last":
        return f"Undone: {res['undone']}." if res.get("undone") else "Nothing to undo."
    if fast.tool == "media" and fast.args.get("action") == "now_playing":
        track, artist = str(res.get("track") or "").strip(), str(res.get("artist") or "").strip()
        if not track:
            return "Nothing's playing."
        return f"{track} by {artist}." if artist else f"{track}."
    if fast.tool == "list_timers":
        timers = res.get("timers") or []
        if not timers:
            return "No timers running."
        t = timers[0] if isinstance(timers[0], dict) else {}
        label = str(t.get("label") or "Timer")
        text = f"{label}: {_left(t.get('remaining_seconds') or 1)} left."
        return text if len(timers) == 1 else f"{text} {len(timers) - 1} more running."
    return fast.reply_ok


async def _try_fast(ctx: TurnCtx) -> bool:
    """T0: a rule-matched command skips the model. Same policy, same bridge, a fixed reply."""
    now = ctx.local.astimezone(ZoneInfo(ctx.tz))
    if wants_repeat(ctx.text):
        await _finish_fast(ctx, [ONE_TIME_ONLY])
        return True
    fast, owner = route(ctx.text, now), ctx.text
    if fast is None:
        yes = confirmed(ctx.text, ctx.history, now)
        if yes is None:
            return False
        fast, owner = yes
    exact = owner is ctx.text
    st = _State()
    said: list[str] = []
    while True:
        d = decide(fast.tool, fast.args, owner, ctx.sessions.is_tainted(ctx.sid) and not exact, ctx.local)
        if d.tier >= Tier.NEVER or d.args is None:
            log.info("T0 command refused: %s", fast.tool)
            name = fast.args.get("name")
            reply = f"I won't quit {name}." if fast.tool == "quit_app" and name else "I can't do that."
            break
        out = await _run_call(ctx, st, ToolCall(fast.tool, fast.args), announce=False, owner=owner, exact=exact)
        ok = bool(out.get("ok"))
        hint = out.get("error") if out.get("error") in PERMISSION_HINTS else None
        reply = hint or _fast_reply(fast, ok, out.get("result", out.get("untrusted_data")))
        if not ok or fast.after is None:
            break
        if not (fast.tool == "open_app" and fast.after.tool == "open_url"):
            said.append(reply)  # "Opening Chrome. Opening YouTube." says one thing twice
        fast = fast.after
    await _finish_fast(ctx, [*said, reply])
    return True


async def _finish_fast(ctx: TurnCtx, replies: list[str]) -> None:
    await _emit(ctx, replies)
    await ctx.notify("chat.done", {"request_id": ctx.rid, "dropped_sentences": 0})
    ctx.sessions.add(ctx.sid, "assistant", "".join(ctx.emitted), request_id=ctx.rid, source="clock")


def _done_replies(ctx: TurnCtx, calls: tuple[ToolCall, ...], results: list[dict]) -> list[str] | None:
    """Fixed replies when every call simply worked, which saves the model call that would only say so.
    None when the model is still needed: a read, a failure, or a request with more than one part."""
    if _COMPOUND.search(ctx.text) or ctx.emitted not in ([], [ON_IT]):
        return None
    out = []
    for c, r in zip(calls, results, strict=True):
        args = REGISTRY[c.name].args.model_validate(c.arguments) if r.get("ok") else None
        reply = done_reply(c.name, args, ctx.local.astimezone(ZoneInfo(ctx.tz))) if args is not None else None
        if reply is None or (isinstance(r.get("result"), dict) and r["result"].get("message")):
            return None
        out.append(reply)
    return out


async def run_turn(ctx: TurnCtx) -> None:
    rid, sid = ctx.rid, ctx.sid
    if await _try_fast(ctx):
        return
    st = _State()
    base = "\n".join([ctx.prefix.card, *(m.content for m in ctx.history), ctx.text])
    dropped = 0
    async with ctx.gate.chat():
        for note in (None, CORRECTIVE_NOTE):
            while True:
                flt = SentenceFilter("\n".join([base, *st.result_text]), st.actions_done)
                messages = build_messages(ctx.prefix.text, ctx.history, ctx.text, ctx.local, ctx.tz,
                                          corrective_note=note, tool_messages=st.tool_msgs, tools=bool(ctx.tools))
                calls: tuple[ToolCall, ...] = ()
                async for item in _stream(ctx, messages):
                    if isinstance(item, Delta):
                        await _emit(ctx, flt.feed(item.text))
                    else:
                        calls = item.calls
                await _emit(ctx, flt.finish())
                dropped += flt.dropped
                if not calls or not ctx.tools:
                    break
                if st.rounds >= MAX_ROUNDS or st.calls >= MAX_CALLS:
                    # the budget is spent and the model still wants to act; the last round's
                    # results already got their reply attempt, so stop here
                    st.limit_hit = True
                    break
                st.rounds += 1
                if len(calls) > MAX_CALLS - st.calls:
                    calls = calls[: MAX_CALLS - st.calls]
                    st.limit_hit = True  # some of the asked-for calls will not run
                # The owner's own words decide the date, not the model's arithmetic.
                here = ctx.local.astimezone(ZoneInfo(ctx.tz))
                calls = tuple(ToolCall(c.name, fix(c.name, c.arguments, ctx.text, here)) for c in calls)
                results = []
                for c in calls:
                    results.append(await _run_call(ctx, st, c))
                st.tool_msgs.append(_tool_call_message(calls))
                st.tool_msgs += [{"role": "tool", "tool_name": c.name, "content": json.dumps(r, default=str)}
                                 for c, r in zip(calls, results, strict=True)]
                if st.limit_hit:
                    break
                if done := _done_replies(ctx, calls, results):
                    await _emit(ctx, done)
                    break
            # no corrective re-run once an action went to the app: the re-run could repeat it
            if ctx.emitted or st.limit_hit or st.calls:
                break
    source = "llm"
    if st.limit_hit:
        await _emit(ctx, [LIMIT_REPLY])
    elif not ctx.emitted:
        source = "fallback"
        await _emit(ctx, ["Done." if st.actions_done else FALLBACK_REPLY])
    await ctx.notify("chat.done", {"request_id": rid, "dropped_sentences": dropped})
    ctx.sessions.add(sid, "assistant", "".join(ctx.emitted), request_id=rid, source=source, dropped=dropped)
