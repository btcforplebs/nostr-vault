# TCP proxy: listen PORT_IN, forward to PORT_OUT. Bytes from the client
# (the bunker) to the relay are held DELAY s while the flag file exists:
# the bunker gets requests at once, but its answers reach the relay late.
import asyncio, os, sys, time
PIN, POUT, DELAY, FLAG = int(sys.argv[1]), int(sys.argv[2]), float(sys.argv[3]), sys.argv[4]

async def pipe(r, w, delayed):
    q = asyncio.Queue()
    async def writer():
        while True:
            due, data = await q.get()
            if data is None: break
            wait = due - time.time()
            if wait > 0: await asyncio.sleep(wait)
            w.write(data); await w.drain()
        w.close()
    t = asyncio.create_task(writer())
    while True:
        data = await r.read(65536)
        # Only real messages are held; pings/pongs (a few bytes) pass at once
        # so the relay keeps the bunker's connection open.
        hold = delayed and os.path.exists(FLAG) and len(data) > 100
        if not hold and data:
            w.write(data); await w.drain(); continue
        if hold and data: print(time.strftime('%T'), f"holding {len(data)} bytes {DELAY}s", flush=True)
        await q.put((time.time() + (DELAY if hold else 0), data if data else None))
        if not data: break
    await t

async def handle(cr, cw):
    sr, sw = await asyncio.open_connection('127.0.0.1', POUT)
    await asyncio.gather(pipe(cr, sw, True), pipe(sr, cw, False), return_exceptions=True)

async def main():
    s = await asyncio.start_server(handle, '127.0.0.1', PIN)
    async with s: await s.serve_forever()
asyncio.run(main())
