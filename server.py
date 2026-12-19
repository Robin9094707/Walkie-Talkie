#!/usr/bin/env python3
"""TogetherRadio relay. Python 3.10+; pip install 'websockets>=15,<17'."""
import argparse
import asyncio
import hmac
import json
import os
import secrets
import ssl
import time
from dataclasses import dataclass
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed

@dataclass
class Peer:
    socket: object
    name: str
    id: str
    quota: float = 64000
    updated: float = 0

class Radio:
    def __init__(self, token):
        self.token = token
        self.peers = {}
        self.floor = None
        self.floor_time = 0
        self.lock = asyncio.Lock()

    async def send(self, peer, obj):
        try:
            await asyncio.wait_for(peer.socket.send(json.dumps(obj)), 2)
        except (ConnectionClosed, TimeoutError):
            pass

    async def broadcast(self, obj):
        await asyncio.gather(*(self.send(p, obj) for p in list(self.peers.values())))

    async def state(self):
        await self.broadcast({"type":"state", "peers":[{"id":p.id,"name":p.name} for p in self.peers.values()],
                              "speaker":self.floor})

    async def handler(self, ws):
        peer = None
        try:
            raw = await asyncio.wait_for(ws.recv(), 8)
            data = json.loads(raw) if isinstance(raw, str) else {}
            if not isinstance(data, dict):
                await ws.close(1008, "Invalid handshake"); return
            token = data.get("token")
            if data.get("type") != "join" or not isinstance(token, str) or not hmac.compare_digest(token.encode(), self.token.encode()):
                await ws.close(1008, "Invalid pairing key"); return
            name = data.get("name")
            if not isinstance(name, str) or not name.strip():
                await ws.close(1008, "Invalid name"); return
            async with self.lock:
                if len(self.peers) >= 2:
                    await ws.close(1008, "Room full"); return
                peer = Peer(ws, name.strip()[:32], secrets.token_hex(8), updated=time.monotonic())
                self.peers[peer.id] = peer
                await self.send(peer, {"type":"welcome","id":peer.id,"sampleRate":16000})
                await self.state()
            async for msg in ws:
                if isinstance(msg, bytes):
                    if self.floor != peer.id or not 0 < len(msg) <= 8192 or len(msg)%2:
                        continue
                    now = time.monotonic()
                    peer.quota = min(64000, peer.quota + (now-peer.updated)*40000)
                    peer.updated = now
                    if len(msg) > peer.quota: continue
                    peer.quota -= len(msg)
                    for other in list(self.peers.values()):
                        if other.id != peer.id:
                            try: await asyncio.wait_for(other.socket.send(msg), 1)
                            except (ConnectionClosed, TimeoutError): pass
                    continue
                try: cmd = json.loads(msg)
                except (ValueError, TypeError): continue
                if not isinstance(cmd, dict): continue
                async with self.lock:
                    if cmd.get("type") == "start":
                        if self.floor is None or self.floor == peer.id:
                            self.floor = peer.id
                            self.floor_time = time.monotonic()
                            await self.send(peer, {"type":"granted"})
                            await self.state()
                        else: await self.send(peer, {"type":"busy"})
                    elif cmd.get("type") == "stop" and self.floor == peer.id:
                        self.floor = None
                        await self.state()
        except (ConnectionClosed, TimeoutError, ValueError, TypeError):
            pass
        finally:
            if peer:
                async with self.lock:
                    self.peers.pop(peer.id, None)
                    if self.floor == peer.id: self.floor = None
                    await self.state()

    async def watchdog(self):
        while True:
            await asyncio.sleep(1)
            async with self.lock:
                if self.floor and time.monotonic()-self.floor_time > 90:
                    self.floor = None
                    await self.state()

async def main():
    parser = argparse.ArgumentParser(description="TogetherRadio: private audio relay")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--token", default=os.environ.get("RADIO_TOKEN"))
    parser.add_argument("--cert", help="TLS certificate PEM")
    parser.add_argument("--key", help="TLS private key PEM")
    parser.add_argument("--allow-insecure-lan", action="store_true", help="Explicitly allow unencrypted network access for testing only")
    args = parser.parse_args()
    if not 1 <= args.port <= 65535: parser.error("Invalid port")
    if bool(args.cert) != bool(args.key): parser.error("--cert and --key must be supplied together")
    if args.host not in ("127.0.0.1","::1","localhost") and not args.cert and not args.allow_insecure_lan:
        parser.error("Use TLS or explicitly opt in to insecure LAN")
    token = args.token or secrets.token_urlsafe(24)
    if len(token) < 16: parser.error("Pairing key must be at least 16 characters")
    context = None
    if args.cert:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(args.cert, args.key)
    scheme = "wss" if context else "ws"
    print(f"TogetherRadio: {scheme}://{args.host}:{args.port}", flush=True)
    if not args.token: print(f"Generated pairing key (changes on restart): {token}", flush=True)
    print("Enter the server URL, pairing key and your name on both iPhones. Max. 2 peers.", flush=True)
    radio = Radio(token)
    async with serve(radio.handler, args.host, args.port, ssl=context, max_size=8192,
                     max_queue=8, ping_interval=15, ping_timeout=15, compression=None):
        await radio.watchdog()

if __name__ == "__main__":
    try: asyncio.run(main())
    except KeyboardInterrupt: pass
