"""Entry point: handshake on stdin, server on a loopback port, ready line on stdout."""
from __future__ import annotations

import asyncio
import logging
import os
import socket
import sys

import uvicorn

from .brain import Brain
from .handshake import HandshakeError, parse_handshake, ready_line
from .parent_watch import wait_for_parent_exit
from .server import create_app

log = logging.getLogger("orion_brain")


async def _run(brain: Brain, ppid: int) -> None:
    app = create_app(token=brain.hs.token, dispatcher=brain.dispatcher, hub=brain.hub)
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    server = uvicorn.Server(uvicorn.Config(app, log_config=None, lifespan="off", ws="websockets-sansio"))
    serving = asyncio.create_task(server.serve(sockets=[sock]))
    while not server.started:
        if serving.done():
            serving.result()
            raise RuntimeError("server stopped before starting")
        await asyncio.sleep(0.01)
    sys.stdout.write(ready_line(port, os.getpid()) + "\n")
    sys.stdout.flush()
    await brain.startup()
    await wait_for_parent_exit(ppid)
    server.should_exit = True
    await brain.shutdown()
    await serving


def main() -> int:
    logging.basicConfig(stream=sys.stderr, level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    line = sys.stdin.readline()
    try:
        hs = parse_handshake(line)
    except HandshakeError as e:
        log.error("handshake rejected: %s", e)
        return 2
    asyncio.run(_run(Brain(hs), os.getppid()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
