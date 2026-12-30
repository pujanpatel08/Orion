"""Questions the owner's Obsidian dashboard answers: "what's due today", "what are my agents doing", "ask my dashboard ...".

Rules on the owner's own words pick these; the model has no part in it. The question goes to a private file socket and
the reply is read out as it is. That reply can hold other people's words, so it is never shown to the model, stored,
sent to an online voice, or taken as a command or a yes."""
from __future__ import annotations

import asyncio
import json
import os
import re
import stat
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

import httpx

from .router import _DAY_WORD, _SPLIT, Fast, _clean, route

SOCKET = Path.home() / "Library/Application Support/Command Center/ask.sock"
SLOW_S = 1.5
GIVE_UP_S = 90.0
RETRY_S = 1.0
MAX_QUESTION = 500
MAX_REPLY_BYTES = 64_000
FOLLOW_UP_S = 300  # a follow-up comes right after the answer, not later in the day


# --- which questions ----------------------------------------------------------------------------

@dataclass(frozen=True)
class Ask:
    question: str
    own: bool = False  # Orion's own calendar or email can answer it too


@dataclass(frozen=True)
class Last:
    """The dashboard answered the message before this one. Only the owner's question is kept, never the answer."""
    question: str
    own: bool
    at: datetime
    waiting: bool = False  # something in Obsidian needs a click


_TO_DASHBOARD = re.compile(r"ask (?:(?:my|the) )?(?:obsidian(?:'s)?(?: dashboard)?|dashboard|command cent(?:er|re))\b[\s,:.]*(?:(?:to|and)\b\s*)?(?P<q>.*)", re.I | re.S)
_TAIL = r"(?: .{1,60})?"
_NEXT = r"(?:next|first|last|other|morning|afternoon|evening)"
_CLASS = r"(?:class(?:es)?|lectures?|labs?|recitations?|seminars?)"
_WORK = r"(?:assignments?|homework|deadlines?|problem sets?|psets?|midterms?|finals?(?! (?:answer|score|offer|draft|version)\b)|tests?(?! (?:results?|suite|coverage|failures?|run)\b)|exams?|quiz(?:zes)?)"
_OVER = r"(?:past due|overdue|due)(?! (?:to|out|diligence|process|dates?|for (?:a|an|release))\b)"
_LINEAR = (r"(?:linear (?:issues?|projects?|tickets?|tasks?|board|backlog|cycles?|updates?|status|roadmap|initiatives?|workspace)\b|"
           r"\b(?:in|on|from) linear(?= (?:today|this|right|now|that|for|yet|assigned|at)\b|$)|my linear\b(?! (?:algebra|regression|model|equation|function)))")
_AGENT = r"(?:(?:my |the )?(?:ai |coding )?(?:sub)?agents|my agent|(?:my |the )(?:ai |coding )agent|claude(?: code)?|codex|hermes|grok(?: build| bot)?|chatgpt)"
_AGENT_VERB = r"(?:doing|working|running|up to|finish(?:ed|ing)?|done|do|complet(?:ed?|ing)|busy|stuck|waiting|idle|active|been|going|get done|report(?:ed)?|say|need)"
_ASKS = r"(?:what|which|when|where|who|how|is|are|am|do|does|did|has|have|any|anything|show|list|read|tell|give|check)(?:'s|s|'re)?\b"
_HELP = r"(?!.*\b(?:how (?:do|to|can|should|would|could)|tips?|advice|best way|help|study(?:ing)?|prepare|explain|solve|teach|write|wear|eat|pass|fail|excuse|nervous|feel|good luck|files?|folders?|documents?)\b)"

_OTHER = [re.compile(p, re.I) for p in (
    # what's due
    rf"(?:what(?:'s|s| is| are)?|which|is|are|do i have|have i got|is there|are there|anything|something|any|how many|how much|show me (?:what's|everything)|tell me what's|list (?:what's|everything))"
    rf"(?: [\w']+){{0,5}}? {_OVER}{_TAIL}",
    rf"when(?:'s|s| is| are) (?:my|the) .{{1,60}} {_OVER}{_TAIL}",
    rf"(?:what(?:'s|s| is)|when(?:'s| is)) the due date (?:of|for|on) my .{{1,60}}",
    r"(?:am i|what am i) (?:behind|falling behind|late)(?: on)?(?: .{1,40})?",
    # assignments and exams: about the owner's own, not how to do one
    rf"{_HELP}(?=.*\b(?:i|my|we|our)\b){_ASKS}.*\b{_WORK}\b{_TAIL}",
    rf"my (?:[\w'&-]+ ){{0,3}}?{_WORK}(?: {_DAY_WORD.pattern})?",
    rf"(?:what|which|any|how many|are there any|is there any) {_WORK}(?: (?:left|due|today|tonight|tomorrow|this|next|on|coming up|(?:are|is) (?:due|left|coming|open|overdue|today|tonight|tomorrow|this|next|on))\b.*)?",
    rf"(?:when|what day|what time)(?:'s|s| is| are) the (?:next |final )?{_WORK}(?: (?:due|today|tomorrow|this|next|on)\b.*)?",
    # classes
    rf"(?:what|when|where)(?:'s|s| is| are| does| do| time(?:'s| is| does| do)?| room(?:'s| is))? (?:my (?:[\w'&-]+ ){{0,4}}?|(?:the|today's|tomorrow's) (?:{_NEXT} )?){_CLASS}(?: (?:is|are|start|begin|end|at|on|in|today|tonight|tomorrow|this|next)\b.*)?",
    rf"(?:what|which|how many) (?:[\w'&-]+ )?(?:{_CLASS}|courses) (?:do i have|have i got|am i (?:taking|in)|are (?:there|on)|is (?:next|first)){_TAIL}",
    rf"(?:when|where|what time) do i have (?:my )?(?:[\w'&-]+ ){{0,3}}?{_CLASS}(?: {_DAY_WORD.pattern})?",
    rf"(?:do i have|have i got|is there|are there)(?! to\b)(?: an?| any| my)?(?: (?!python|java|swift|css|base)[\w'&-]+){{0,3}} {_CLASS}(?: (?:today|tonight|tomorrow|now|right now|later|on|at|this|next|before|after)\b.*)?",
    rf"(?:(?:what(?:'s|s| is| are)|show(?: me)?|read(?: me)?|check|tell me) )?my (?:class(?:es)? schedule|class timetable|{_CLASS}|courses)(?: {_DAY_WORD.pattern})?",
    # Linear issues and projects
    rf"(?!how (?:do|to|can)\b)(?:{_ASKS}|the (?:status|progress|state) of\b).*(?<!non )(?<!non-){_LINEAR}{_TAIL}",
    rf"(?:my )?{_LINEAR}",
    r"(?:(?:what|which|how many)(?: are)?|show(?: me)?|list|read(?: me)?|any|check|do i have(?: any)?) (?:my |the )?(?:(?:open|urgent|high priority|top|active|unfinished|assigned|blocked|current) )*(?:linear )?issues"
    r"(?: (?:do i have|have i|did i|assigned|today|this week|left|open|on my|for (?:today|this week|(?:my|the) .*project)|in (?:progress|review|linear|my)|are (?:open|left|assigned|due|in (?:progress|review|linear|my|the backlog)|blocked|urgent|mine|still|ready))\b.*)?",
    r"(?:what(?:'s|s| is)|anything|is anything) (?:still )?(?:in progress|in review|blocked)(?: (?:right now|now|today|in linear|for me|(?:in|on|for) (?:my|the) .*project)\b.*)?",
    rf"how(?:'s|s| is| are) (?:my|the) (?:[\w'&-]+ ){{0,4}}projects?(?: [\w'&-]+)? (?:going|doing|coming(?: along)?|looking){_TAIL}",
    r"(?:(?:what(?:'s|s| is)|check|give me|tell me) )?(?:the )?(?:status|progress) (?:of|on|for) (?:(?:my|the|all my) (?:[\w'&-]+ ){0,4}projects?|(?:(?:issue|ticket) (?:[a-z]{2,6}[- ]?)?|puj[- ]?)\d{1,5})",
    r"what(?:'s|s| is) (?:left|next|open)(?: to do)? (?:on|for|in) (?:my |the )?(?:[\w'&-]+ ){1,4}project",
    # the next task
    r"(?:what(?:'s|s| is|) )?(?:my|the) (?:next|top|most (?:important|urgent)|highest priority) (?:task|issue|to-?do|priority|thing to (?:do|work on))(?: (?:for|in|on|today|right now|now|this)\b.*)?",
    r"what(?:'s|s| is) (?:next|up next) (?:for me|on my (?:list|plate|to[- ]?do list)|to do)(?: today)?",
    r"what am i (?:supposed|meant) to (?:do|work on)(?: next)?",
    r"what (?:should|do|can) i (?:need to |have to )?(?:do|work on|tackle|start(?: on)?|focus on) next",
    # the AI agents
    rf"(?!what (?:do|does) (?:claude|codex|hermes|grok|chatgpt|(?:ai |coding )?agents)\b.* do\b)(?:what(?:'s|s| is| are|'re| did| has| have| do| does)?|how(?:'s|s| is| are)|is|are|did|has|have|does|do) (?:all (?:of )?)?{_AGENT} (?:(?:still|currently|all|now|just|already|right now) )*{_AGENT_VERB}\b{_TAIL}",
    rf"(?:how many|which|(?:(?:are|do|did|have|is) )?any)(?: of)? (?:my |the )?(?:ai |coding )?agents (?:are|have|need|is|{_AGENT_VERB})\b{_TAIL}",
    r"(?:(?:ai|coding) )?agents? (?:status|progress|activity)",
    r"(?:(?:what(?:'s|s| is)|show(?: me)?|check(?: on)?|give me|tell me|list|how are) )?(?:(?:the )?(?:status|progress) of )?(?:my (?:ai |coding )?agents|the (?:ai|coding) agents)(?:'s?)?(?: (?:status|tasks?|progress|activity|sessions?|today|right now|now))*",
)]
_MAIL = re.compile(r"(?:how many|what|which|who|do i have|have i got|are there|is there|any|show me|read(?: me)?|check|list|what(?:'s| are)|tell me about)\b(?: [\w']+){0,4}? "
                   r"(?:(?:unread|new)(?: [\w']+)? (?:e-?mails?|mail)|(?:e-?mails?|mail)(?: [\w']+){0,3} unread)(?: (?:do i have|have i|from|about|today|this|in|are|is|did|yet|since)\b.*)?"
                   r"|how many (?:e-?mails|messages in my inbox) (?:do i have|have i got|did i get)(?: (?:today|this|in|from|since)\b.*)?|did i get (?:any|some) (?:new )?(?:e-?mails?|mail)(?: (?:today|this|from|about|yet|since)\b.*)?|what(?:'s| is) new in my (?:e-?mail|inbox|mail)", re.I)
_CALENDAR = re.compile(r"(?:(?:when|what|where|who)(?:'s|s| is| are| time(?:'s| is)?)? my (?:next|first|last) (?:meeting|event|appointment|call)\b" + _TAIL
                       + r"|(?:when|what time|where)(?:'s|s| is| are) (?:my|the) (?:[\w'&-]+ ){0,4}(?:meeting|appointment|interview)(?: with .{1,40})?(?: (?:today|tomorrow|on|this|next)\b.*)?"
                       r"|how (?:many|busy)(?: (?:meetings|events|appointments|calls))?(?: do i have| am i| is my (?:day|week|schedule|calendar))" + _TAIL
                       + r"|(?:what(?:'s|s| is| do i have)|do i have anything|anything|is there anything|is anything) (?:on|in) (?:my |the )(?:calendar|schedule|agenda)" + _TAIL + ")", re.I)
_CALENDAR_TOO = re.compile(rf"(?:what|how) does my (?:day|week|weekend|morning|afternoon|evening|schedule|calendar) look(?: like)?{_TAIL}|when am i (?:free|busy|available)(?: {_DAY_WORD.pattern})?"
                           rf"|any (?:meetings|events|appointments|calls)(?: {_DAY_WORD.pattern})?|(?:read|show|check|tell)(?: me)? my (?:calendar|schedule|agenda)(?: .{{0,10}}{_DAY_WORD.pattern})?", re.I)
_REMINDERS = re.compile(r"\bremind(?:ers?|ed)?\b", re.I)  # these are Orion's own
# A second request in the same breath stays where it is handled now.
_COMMAND = re.compile(r"(?:please )?(?:open|launch|quit|close|play|pause|resume|stop|set|turn|mute|text|message|call|e-?mail|send|reply|remind|add|create|make|put|move|take|write|start|run|search|google|"
                      r"minimi[sz]e|hide|lock|click|type|scroll|summari[sz]e|explain|delete|remove|cancel|tell (?!me\b)\w+|help)\b", re.I)


def _plain(text: str) -> str:
    """The question as the dashboard's own rules expect it: "whats due" is "what's due"."""
    return re.sub(r"\b(what|when|where|who|how)s\b", r"\1's", _clean(text).replace("’", "'"), flags=re.I)


def explicit(text: str) -> str | None:
    """What follows "ask my dashboard" or "ask Obsidian"; empty when nothing does."""
    m = _TO_DASHBOARD.fullmatch(_plain(text))
    return m.group("q").strip() if m else None


def _own(fast: Fast | None) -> bool:
    """Orion has a rule of its own for this question."""
    return fast is not None and fast.after is None and fast.tool in ("list_events", "list_mail")


def _topic(t: str, now: datetime) -> bool | None:
    """Whether Orion can answer `t` itself when it is one of the dashboard's topics, or None when it is not."""
    if _REMINDERS.search(t):
        return None
    if any(rx.fullmatch(t) for rx in _OTHER):
        return False
    if _own(route(t, now)) or _MAIL.fullmatch(t) or _CALENDAR.fullmatch(t) or _CALENDAR_TOO.fullmatch(t):
        return True
    return None


def ask(text: str, now: datetime) -> Ask | None:
    """The question for the dashboard, by rule. The whole sentence has to be one of its topics."""
    t = _plain(text)
    if not t or len(t) > 200:
        return None
    parts = [_clean(p) for p in _SPLIT.split(t) if p.strip()]
    if any(_COMMAND.match(p) or ((f := route(p, now)) is not None and not _own(f)) for p in parts[1:]):
        return None
    own = _topic(t, now)
    if own is None and len(parts) > 1:  # "what's on my calendar and what's due today"
        topics = [_topic(p, now) for p in parts]
        own = None if None in topics else all(topics)
    return None if own is None else Ask(t, own)


_DAYS = (r"(?:(?:for |on |this |next |the |later )*(?:day after tomorrow|day after|today|tonight|tomorrow|yesterday|week|weekend|month|morning|afternoon|evening|"
         r"(?:mon|tues|wednes|thurs|fri|satur|sun)day|(?:january|february|march|april|may|june|july|august|september|october|november|december) \d{1,2}(?:st|nd|rd|th)?)(?: (?:morning|afternoon|evening|night))?)")
_DAY = re.compile(_DAYS, re.I)
_DAY_IN = re.compile(rf"(?<![\w']){_DAYS}(?![\w'])", re.I)
_AND_WHAT = re.compile(r"(?:(?:and|so|but|okay|ok|then)[\s,]+)*(?:(?P<about>(?:what|how) about|what of)\s+)?(?P<rest>.+)", re.I | re.S)
_AGAIN = re.compile(r"(?:(?:say|read|repeat) (?:that|it|them|those)(?: (?:again|back|one more time))?|(?:repeat|again|one more time|come again)|what (?:was that|did you say)|what were they(?: again)?)", re.I)
_THOSE = r"(?:it|that|this|those|these|they|them|(?:the |that |this )?(?:first|second|third|last|next|other|latest) ?(?:one|ones|thing|assignment|class|meeting|event|email|issue|task|agent)?|(?:that|this) (?:one|assignment|class|meeting|event|e-?mail|issue|task|agent|project|exam))"
_MORE = re.compile("|".join((
    r"(?:anything|what|who|which ones?|is there anything|is that) (?:else|all|it)(?: (?:for|on|is|due|do i have)\b.{0,40})?",
    r"(?:tell me |give me |any )?more(?: details?| info| information)?(?: (?:about|on) .{1,60})?|go on|keep going|details",
    rf"(?:when|where|who|what time|what day|how long|which (?:class|course|project))(?:'s|s| is| are| does| do| was| will) {_THOSE}(?: (?:due|from|with|for|about|at|in|on|start|end|be|take|until|happening|again)\b.{{0,40}})?",
    rf"(?:is|are|was|were|does|do) {_THOSE} (?:due|from|with|for|about|at|in|on|start|end|done|finished|urgent|important|graded|late|overdue|online|today|tomorrow|this|next)\b.{{0,40}}",
    r"(?:which|what)(?: one| ones)?(?:'s| is| are| should i) (?:(?:the )?(?:first|next|last|most urgent|most important|soonest|due first|biggest|longest)|(?:do|start|start with|work on)(?: first| next)?)(?: .{0,30})?",
    r"what's (?:after|before) (?:that|it)|is (?:that|this) (?:everything|the only one)|who (?:sent|made|assigned|wrote) (?:it|that|them)",
    r"(?:why|how come)(?: (?:is|are) (?:it|that|they|those)(?: .{1,40})?)?|who from|since when|until when|for which class",
)), re.I)
# "What about the weather?" is a new question, for Orion.
_ELSEWHERE = re.compile(r"\b(?:weather|forecast|rain|snow|temperature|news|headlines|music|songs?|playlists?|volume|brightness|battery|timers?|alarms?|remind\w*|lights?|spotify|youtube|joke|you|your|yourself|we|us|(?:clos|open|play|paus|turn|quitt|sett)ing)\b|^(?:some|an?)\b", re.I)


def follow_up(text: str, last: Last | None, now: datetime) -> Ask | None:
    """"What about tomorrow?" right after an answer. The dashboard doesn't always remember what it was asked, so the
    owner's earlier question goes along, with the new day put in its place when that is all that changed."""
    if last is None or not 0 <= (now - last.at).total_seconds() <= FOLLOW_UP_S:
        return None
    t = _plain(text)
    if not t or len(t) > 120:
        return None
    if _AGAIN.fullmatch(t):
        return Ask(last.question, last.own)
    m = _AND_WHAT.fullmatch(t)
    rest = m.group("rest").strip()
    if _DAY.fullmatch(rest):
        days = list(_DAY_IN.finditer(last.question))
        if not days:
            return Ask(f"{last.question} {rest}", last.own)
        if len(days) == 1 and not re.search(r"\bday after$", rest, re.I):
            d = days[0]
            return Ask(last.question[:d.start()] + rest + last.question[d.end():], last.own)
    elif not (_MORE.fullmatch(rest) or (m.group("about") and len(rest.split()) <= 10)) or _ELSEWHERE.search(rest):
        return None
    elif _COMMAND.match(rest) or (route(rest, now) is not None and not _own(route(rest, now))):
        return None
    # Its own rule for follow-ups looks at the start, so the new words come first.
    return Ask(f"{t}? The question before that was: {last.question}"[:MAX_QUESTION])


# --- the socket ---------------------------------------------------------------------------------

@dataclass(frozen=True)
class Answer:
    state: str  # "ok", "closed", "busy", "late" or "failed"
    text: str = ""
    needs_click: bool = False


class Dashboard:
    def __init__(self, path: Path = SOCKET, *, slow_after: float = SLOW_S, give_up: float = GIVE_UP_S, retry: float = RETRY_S) -> None:
        self._path = path
        self.slow_after = slow_after
        self._give_up = give_up
        self._retry = retry
        self.asking = False  # a question is waiting for its answer

    def _open(self) -> bool:
        """A socket this account owns. Another account's could put words in Orion's mouth."""
        try:
            st = os.lstat(self._path)
        except OSError:
            return False
        return stat.S_ISSOCK(st.st_mode) and st.st_uid == os.getuid()

    async def ask(self, question: str) -> Answer:
        """One question. Cancelling this drops the connection. After that the dashboard can still be busy with the old
        question for a while, so "busy" is waited out within the same time limit."""
        busy = False
        self.asking = True
        try:
            async with asyncio.timeout(self._give_up):
                while True:
                    busy = False
                    got = await self._once(question)
                    if got.state != "busy":
                        return got
                    busy = True
                    await asyncio.sleep(self._retry)
        except TimeoutError:
            return Answer("busy" if busy else "late")
        finally:
            self.asking = False

    async def _once(self, question: str) -> Answer:
        if not self._open():
            return Answer("closed")
        try:
            async with httpx.AsyncClient(transport=httpx.AsyncHTTPTransport(uds=str(self._path)), timeout=None, trust_env=False) as http:
                async with http.stream("POST", "http://localhost/ask", json={"question": question}) as r:
                    if r.status_code == 429:
                        return Answer("busy")
                    if r.status_code != 200:
                        return Answer("failed")
                    body = b""
                    async for piece in r.aiter_bytes():
                        body += piece
                        if len(body) > MAX_REPLY_BYTES:
                            return Answer("failed")
        except httpx.TransportError:
            return Answer("closed")  # nothing listens, or Obsidian quit before it answered
        try:
            data = json.loads(body)
        except ValueError:
            return Answer("failed")
        text = data.get("text") if isinstance(data, dict) else None
        if not isinstance(text, str) or not text.strip():
            return Answer("failed")
        # Half an emoji, left by a cut in the plugin, would make the app drop the whole message.
        text = text.encode("utf-8", "ignore").decode()
        return Answer("ok", text, data.get("needsClick") is True)
