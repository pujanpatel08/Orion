"""Exit signals: stdin EOF, or the parent process exiting (kqueue NOTE_EXIT)."""
from __future__ import annotations

import asyncio
import contextlib
import errno
import os
import select
import sys
import threading


def _watch_stdin(loop: asyncio.AbstractEventLoop, event: asyncio.Event) -> None:
    try:
        while sys.stdin.buffer.read(4096):
            pass
    except (OSError, ValueError):
        pass
    with contextlib.suppress(RuntimeError):
        loop.call_soon_threadsafe(event.set)


def _watch_parent(loop: asyncio.AbstractEventLoop, event: asyncio.Event, ppid: int) -> None:
    try:
        kq = select.kqueue()
        ev = select.kevent(ppid, filter=select.KQ_FILTER_PROC, flags=select.KQ_EV_ADD | select.KQ_EV_ONESHOT,
                           fflags=select.KQ_NOTE_EXIT)
        kq.control([ev], 0, 0)
        kq.control(None, 1, None)
    except OSError as e:
        if e.errno != errno.ESRCH:
            return  # kqueue unavailable; stdin EOF is the primary signal
        # ESRCH: the parent is already gone, so fall through and signal exit.
    with contextlib.suppress(RuntimeError):
        loop.call_soon_threadsafe(event.set)


async def wait_for_parent_exit(ppid: int) -> None:
    if os.getppid() == 1:
        return
    loop = asyncio.get_running_loop()
    event = asyncio.Event()
    threading.Thread(target=_watch_stdin, args=(loop, event), daemon=True).start()
    threading.Thread(target=_watch_parent, args=(loop, event, ppid), daemon=True).start()
    await event.wait()
