"""Linux process-level checks for the local RoostProbe fixture. Python 3.11+."""
import argparse
import asyncio
import json
import os
from pathlib import Path
import re
import secrets
import socket
import time
from urllib.parse import urlsplit

CHANNEL = "roost-probe:" + secrets.token_hex(16)
SESSION_KEY = secrets.token_hex(32)


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


async def request(port, path, *, cookie="", stream=False, method="GET", expected=200):
    async with asyncio.timeout(6):
        reader, writer = await asyncio.open_connection("127.0.0.1", port)
        headers = [f"{method} {path} HTTP/1.1", f"Host: 127.0.0.1:{port}"]
        if cookie:
            headers.append("Cookie: " + cookie)
        if not stream:
            headers.append("Connection: close")
        if method == "POST":
            headers.append("Content-Length: 0")
        writer.write(("\r\n".join(headers) + "\r\n\r\n").encode())
        await writer.drain()
        head = (await reader.readuntil(b"\r\n\r\n")).decode()
        code = int(head.split()[1])
        if stream and code == 200:
            return reader, writer
        if code != expected:
            writer.close()
            raise RuntimeError(f"{method} {path}: HTTP {code}, expected {expected}")
        body = await reader.read()
        writer.close()
        return head, body.decode()


async def update(reader, revision, count):
    async with asyncio.timeout(10):
        while line := await reader.readline():
            if line.startswith(b"data: "):
                packet = json.loads(line[6:])
                check(packet["revision"] == revision, f"Unexpected revision, wanted {revision}: {packet}")
                check(packet["render"]["dynamics"]["0"] == str(count), f"Unexpected render: {packet}")
                return packet
        raise RuntimeError("Stream closed before update")


async def connect(port, identity=None, revision=1, count=0, *, cookie=""):
    if identity is None:
        head, body = await request(port, "/room", cookie=cookie)
        refreshed = re.search(r"(?im)^set-cookie: ([^;]+)", head)
        if refreshed:
            cookie = refreshed[1]
        check(cookie, "Initial page did not issue a session cookie")
        path = re.search(r'data-esw-stream="([^"]+)"', body)[1]
        identity = path, cookie
    path, cookie = identity
    reader, writer = await request(port, path, cookie=cookie, stream=True)
    packet = await update(reader, revision, count)
    check("statics" in packet["render"], "Expected complete snapshot")
    return identity, reader, writer


def rss(pid):
    status = Path(f"/proc/{pid}/status").read_text()
    return int(re.search(r"VmRSS:\s+(\d+)", status)[1])


async def start(binary, url):
    port = free_port()
    env = dict(os.environ, ROOST_ENV="prod", ROOST_PORT=str(port), ROOST_HOST="127.0.0.1",
               DATABASE_URL=os.environ["POSTGRES_URL"], VALKEY_URL=url, ROOST_PROBE_CHANNEL=CHANNEL,
               ROOST_SECRET_KEY_BASE=SESSION_KEY)
    process = await asyncio.create_subprocess_exec(binary, env=env)
    try:
        async with asyncio.timeout(10):
            while process.returncode is None:
                try:
                    await request(port, "/ready")
                    await request(port, "/query")
                    return process, port
                except (ConnectionRefusedError, RuntimeError):
                    await asyncio.sleep(.05)
            raise RuntimeError(f"Server exited with {process.returncode}")
    except BaseException:
        await cleanup(process)
        raise


async def cleanup(process):
    if process.returncode is None:
        process.kill()
        await process.wait()


async def load(process, port, sessions):
    start_rss = rss(process.pid)
    opened = []
    start_time = time.monotonic()
    for i in range(0, sessions, 32):
        batch = min(32, sessions - i)
        opened.extend(await asyncio.gather(*(connect(port) for _ in range(batch))))
        if len(opened) % 512 == 0 or len(opened) == sessions:
            print(f"{len(opened)} streams, {time.monotonic()-start_time:.2f}s, "
                  f"RSS {rss(process.pid)/1024:.1f} MiB", flush=True)
    print(f"Start {start_rss/1024:.1f} MiB, growth {(rss(process.pid)-start_rss)/sessions:.1f} KiB/stream")
    return opened


class ValkeyLink:
    """Loopback relay for the second process. Only this process loses its link."""

    def __init__(self, url):
        self.target = urlsplit(url)
        check(self.target.scheme == "valkey" and self.target.hostname, "Use a dedicated plaintext valkey:// test URL")
        self.clients = set()
        self.paused = False

    async def accept(self, client, writer):
        if self.paused:
            writer.close()
            return
        self.clients.add(writer)

        async def copy(source, destination):
            try:
                while data := await source.read(65536):
                    destination.write(data)
                    await destination.drain()
            except ConnectionError:
                pass
            finally:
                destination.close()

        try:
            server, upstream = await asyncio.open_connection(self.target.hostname, self.target.port or 6379)
            await asyncio.gather(copy(client, upstream), copy(server, writer))
        finally:
            self.clients.discard(writer)
            writer.close()

    def interrupt(self):
        self.paused = True
        for writer in self.clients:
            writer.close()

    def url(self, port):
        credentials, separator, _ = self.target.netloc.rpartition("@")
        return self.target._replace(netloc=f"{credentials}{separator}127.0.0.1:{port}").geturl()


async def wait_ready(port, code):
    async with asyncio.timeout(10):
        while True:
            try:
                await request(port, "/ready", expected=code)
                return
            except RuntimeError:
                await asyncio.sleep(.02)


async def broadcast(port, opened, revision, count):
    await request(port, "/publish", method="POST")
    await asyncio.gather(*(update(reader, revision, count) for _, reader, _ in opened))


async def hold(port, count):
    pending = [asyncio.create_task(request(port, "/hold")) for _ in range(count)]
    async with asyncio.timeout(2):
        while (await request(port, "/active"))[1] != str(count):
            for task in pending:
                if task.done():
                    task.result()
                    raise RuntimeError("Missed the active transaction window")
            await asyncio.sleep(.01)
    return pending


async def saturation(port):
    pending = await hold(port, 2)
    started = time.monotonic()
    await asyncio.gather(*(request(port, "/query", expected=503) for _ in range(16)),
                         request(port, "/health", expected=503))
    elapsed = time.monotonic() - started
    check(elapsed < 1 and not any(task.done() for task in pending), "Pool did not shed load in time")
    await asyncio.gather(*pending)
    await request(port, "/query")
    await request(port, "/health")
    print(f"Pool: 16 HTTP 503s and unhealthy in {elapsed:.3f}s, recovered")


async def drain(process, port, opened):
    pending = await hold(port, 1)
    started = time.monotonic()
    process.terminate()
    async with asyncio.timeout(10):
        await wait_ready(port, 503)
        await request(port, "/health", expected=503)
        await request(port, "/query", expected=503)
        await asyncio.gather(*pending)
        check(await process.wait() == 0, "SIGTERM failed")
        await asyncio.gather(*(reader.read() for _, reader, _ in opened))
    print(f"SIGTERM: refused new work, finished transaction, closed {len(opened)} streams "
          f"in {time.monotonic()-started:.2f}s")
    for _, _, writer in opened:
        writer.close()


async def exercise(binary, sessions):
    url = os.environ["VALKEY_URL"]
    link = ValkeyLink(url)
    async with await asyncio.start_server(link.accept, "127.0.0.1", 0) as relay:
        first, a = await start(binary, url)
        try:
            second, b = await start(binary, link.url(relay.sockets[0].getsockname()[1]))
            try:
                await saturation(a)
                local = await connect(a)
                remote = await connect(b)
                await broadcast(a, [local, remote], 2, 1)
                remote[2].transport.abort()
                remote = await connect(b, remote[0], 2, 1)
                await broadcast(b, [local, remote], 3, 2)
                print("Reconnected with the same revision, received a broadcast in both directions")
                link.interrupt()
                await wait_ready(b, 503)
                await broadcast(a, [local], 4, 3)
                link.paused = False
                await wait_ready(b, 200)
                await request(a, "/publish", method="POST")
                await update(local[1], 5, 4)
                await update(remote[1], 4, 3)
                print("Valkey: subscription recovered, no replay during outage")
                await drain(second, b, [remote])
                # The replacement can read the cookie but cannot resume another process's page.
                path, cookie = remote[0]
                await request(a, path, cookie=cookie, expected=204)
                replacement = await connect(a, cookie=cookie)
                await request(a, "/publish", method="POST")
                await update(local[1], 6, 5)
                await update(replacement[1], 2, 1)
                print("Rollout: expired old stream, fresh page and surviving page both updated")
                local[2].close()
                replacement[2].close()
            finally:
                await cleanup(second)

            opened = await load(first, a, sessions)
            await broadcast(a, opened, 2, 1)
            print(f"Broadcast reached {sessions} streams, RSS {rss(first.pid)/1024:.1f} MiB")
            instances = int((await request(a, "/instances"))[1])
            check(instances >= sessions, f"Only {instances} live states for {sessions} streams")
            for _, _, writer in opened:
                writer.transport.abort()
            # TCP disconnect detection can take several heartbeats before ESW starts its idle timer.
            dropped = time.monotonic()
            while (remaining := int((await request(a, "/instances"))[1])) > 0:
                check(time.monotonic() - dropped < 90, f"{remaining} live states still retained after 90s")
                await asyncio.sleep(.5)
            for (path, cookie), _, _ in opened[::max(1, sessions // 16)]:
                await request(a, path, cookie=cookie, expected=204)
            print(f"Zero live states {time.monotonic()-dropped:.1f}s after disconnect, "
                  f"RSS {rss(first.pid)/1024:.1f} MiB")
            opened = await load(first, a, sessions)
            await broadcast(a, opened, 2, 1)
            await drain(first, a, opened)
        finally:
            await cleanup(first)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, default=Path(".build/release/RoostProbe"))
    parser.add_argument("--sessions", type=int, default=2048)
    args = parser.parse_args()
    check(1 <= args.sessions <= 3999, "Use 1 to 3999 sessions")
    asyncio.run(exercise(args.binary.resolve(), args.sessions))
