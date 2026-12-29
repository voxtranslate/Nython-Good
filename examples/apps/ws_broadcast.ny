# nython: python
# WebSocket echo + broadcast over lib/websocket_asyncio.ny (RFC 6455 + permessage-deflate):
# a room server, 3 clients, text and binary frames, a 200 KB message, ping/pong, a clean close code.
import asyncio
import websocket_asyncio as ws

room = set()
joined = []


async def handler(conn):
    room.add(conn)
    joined.append(conn.request.path if hasattr(conn, "request") and conn.request else "?")
    try:
        async for msg in conn:
            if isinstance(msg, bytes):
                await conn.send(msg[::-1])            # binary: echo reversed to the sender only
            elif msg.startswith("echo "):
                await conn.send(msg[5:])
            elif msg.startswith("all "):
                for c in list(room):
                    await c.send("broadcast:" + msg[4:])
            elif msg == "big":
                await conn.send("x" * 200000)
            else:
                await conn.close(code=1008, reason="unknown command")
    finally:
        room.discard(conn)


async def main():
    out = []
    async with ws.serve(handler, "127.0.0.1", 0) as server:
        port = server.port
        uri = "ws://127.0.0.1:%d/room" % port
        async with ws.connect(uri) as a, ws.connect(uri) as b, ws.connect(uri) as c:
            await a.send("echo hello")
            out.append(("a echo", await a.recv()))
            await b.send(b"\x01\x02\x03")
            out.append(("b binary", await b.recv()))
            await c.send("big")
            big = await c.recv()
            out.append(("c big", len(big), big[:3], big[-3:]))
            await a.send("all hi room")
            for name, conn in (("a", a), ("b", b), ("c", c)):
                out.append((name + " got", await conn.recv()))
            lat = await a.ping()
            out.append(("ping resolved", (await asyncio.wait_for(lat, 2)) >= 0))
            await c.send("garbage")
            try:
                await c.recv()
                out.append(("c closed", "no"))
            except ws.ConnectionClosed as e:
                out.append(("c closed", getattr(e, "code", None) if hasattr(e, "code") else c.close_code, c.close_reason))
            out.append(("compression", a.extension is not None))
        out.append(("room empty", await _drain()))
    return out


async def _drain():
    for _ in range(50):
        if not room:
            return True
        await asyncio.sleep(0.02)
    return False


for item in asyncio.run(main()):
    print(item)
print("handled connections:", len(joined), set(joined))
print("OK")
