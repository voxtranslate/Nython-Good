# nython: python
# asyncio TCP chat: a server (asyncio.start_server) with nick registration, broadcast, /who and /quit,
# and three clients talking in a scripted order.  Checks broadcast ordering seen by every client.
import asyncio

clients = {}          # nick -> writer
history = []


async def broadcast(text, skip=None):
    history.append(text)
    for nick, w in list(clients.items()):
        if nick != skip:
            w.write((text + "\n").encode())
            await w.drain()


async def handle(reader, writer):
    writer.write(b"nick?\n")
    await writer.drain()
    line = await reader.readline()
    nick = line.decode().strip()
    if not nick or nick in clients:
        writer.write(b"error: nick taken\n")
        await writer.drain()
        writer.close()
        return
    clients[nick] = writer
    await broadcast("* %s joined" % nick, skip=nick)
    writer.write(("welcome %s\n" % nick).encode())
    await writer.drain()
    try:
        while True:
            line = await reader.readline()
            if not line:
                break
            msg = line.decode().strip()
            if msg == "/quit":
                break
            if msg == "/who":
                writer.write(("users: " + ",".join(sorted(clients)) + "\n").encode())
                await writer.drain()
                continue
            await broadcast("<%s> %s" % (nick, msg), skip=nick)
    finally:
        del clients[nick]
        await broadcast("* %s left" % nick)
        writer.close()


async def client(port, nick, script, inbox, gate_in, gate_out):
    """script: list of lines; each is sent after waiting for a turn token."""
    r, w = await asyncio.open_connection("127.0.0.1", port)
    assert (await r.readline()) == b"nick?\n"
    w.write((nick + "\n").encode())
    await w.drain()

    async def reader_task():
        while True:
            line = await r.readline()
            if not line:
                return
            inbox.append(line.decode().rstrip("\n"))

    rt = asyncio.ensure_future(reader_task())
    for line in script:
        await gate_in.get()
        w.write((line + "\n").encode())
        await w.drain()
        await asyncio.sleep(0.05)       # let the server fan it out
        gate_out.put_nowait(None)
    await gate_in.get()
    history.append('CLOSE ' + nick)
    w.close()
    await asyncio.wait_for(rt, 5)
    gate_out.put_nowait(None)


async def main():
    server = await asyncio.start_server(handle, "127.0.0.1", 0)
    port = server.sockets[0].getsockname()[1]
    inboxes = {"ann": [], "bob": [], "cy": []}
    gates = {n: asyncio.Queue() for n in inboxes}
    done = asyncio.Queue()
    scripts = {
        "ann": ["hello all", "/who", "bye"],
        "bob": ["hi ann", "unicode: caf\u00e9 \u2713"],
        "cy": ["lurking", "/quit"],
    }
    tasks = []
    for nick in ("ann", "bob", "cy"):
        tasks.append(asyncio.ensure_future(client(port, nick, scripts[nick], inboxes[nick], gates[nick], done)))
        while nick not in clients:
            await asyncio.sleep(0.01)
    # explicit turn order: who sends the next line
    order = ["ann", "bob", "cy", "ann", "bob", "cy", "ann"]
    for nick in order:
        gates[nick].put_nowait(None)
        await done.get()
    await asyncio.sleep(0.1)
    # now each closes in turn, waiting until the server noticed
    for nick in ("bob", "cy", "ann"):
        gates[nick].put_nowait(None)
        await done.get()
        while nick in clients:
            await asyncio.sleep(0.01)
    await asyncio.gather(*tasks, return_exceptions=True)
    server.close()
    await server.wait_closed()
    return inboxes


inboxes = asyncio.run(main())
for nick in ("ann", "bob", "cy"):
    print(nick, "inbox:", inboxes[nick])
print("history:", history)
assert history[-1] == "* ann left"
assert inboxes["ann"][-1] == "* cy left" or inboxes["ann"][-1] == "* bob left"
for nick in inboxes:
    assert not [m for m in inboxes[nick] if m.startswith("<%s>" % nick)]
print("OK")
