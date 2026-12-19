import asyncio
import json
import pathlib
import sys
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]))
from server import Radio
from websockets.asyncio.server import serve
from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed

TOKEN = "test-key-not-for-production-123"

async def expect(ws, kind):
    while True:
        item = await asyncio.wait_for(ws.recv(),3)
        if isinstance(item,str):
            obj=json.loads(item)
            if obj["type"]==kind: return obj

async def join(ws,name,token=TOKEN):
    await ws.send(json.dumps(dict(type="join",name=name,token=token)))

async def test():
    radio=Radio(TOKEN)
    async with serve(radio.handler,"127.0.0.1",0) as server:
        url=f"ws://127.0.0.1:{server.sockets[0].getsockname()[1]}"
        async with connect(url) as bad:
            await join(bad,"wrong","wrong")
            try: await bad.recv()
            except ConnectionClosed as e: assert e.code==1008
            else: raise AssertionError("Invalid token accepted")
        async with connect(url) as a, connect(url) as b:
            await join(a,"A"); await expect(a,"welcome"); await expect(a,"state")
            await join(b,"B"); await expect(b,"welcome"); await expect(b,"state"); await expect(a,"state")
            async with connect(url) as c:
                await join(c,"C")
                try: await c.recv()
                except ConnectionClosed as e: assert e.code==1008
                else: raise AssertionError("Third client accepted")
            await a.send(json.dumps({"type":"start"})); await expect(a,"granted")
            await expect(a,"state"); await expect(b,"state")
            await b.send(json.dumps({"type":"start"})); await expect(b,"busy")
            audio=b"\x00\x01"*320
            await a.send(audio)
            assert await asyncio.wait_for(b.recv(),3)==audio
            await a.send(json.dumps({"type":"stop"})); await expect(a,"state"); await expect(b,"state")
            await b.send(json.dumps({"type":"start"})); await expect(b,"granted")
            await expect(a,"state"); await expect(b,"state")
            await b.send(audio)
            assert await asyncio.wait_for(a.recv(),3)==audio
    print("Pairing, authorization, capacity, half-duplex and bidirectional audio passed.")

if __name__=="__main__": asyncio.run(test())
