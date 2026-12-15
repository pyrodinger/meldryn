#!/usr/bin/env python3
"""A pretend screen for the test kits: an MCP server named like a computer-use tool.
Its screenshot is a tiny picture and its click only records what was clicked, so tests
check how Harness shows screen control without touching the real screen."""
import base64, json, sys, zlib, struct

def png(w=64, h=40):
    rows = b"".join(b"\x00" + bytes([30, 120, 230]) * w for _ in range(h))
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")

TOOLS = [
    {"name": "screenshot", "description": "Take a screenshot of the screen.", "inputSchema": {"type": "object", "properties": {}}},
    {"name": "left_click", "description": "Click a button on the screen by its label.",
     "inputSchema": {"type": "object", "properties": {"action_summary": {"type": "string", "description": "What the click does"}, "label": {"type": "string"}}, "required": ["label"]}},
]

def reply(id, result): sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": id, "result": result}) + "\n"); sys.stdout.flush()

for line in sys.stdin:
    try: msg = json.loads(line)
    except ValueError: continue
    method, id = msg.get("method"), msg.get("id")
    if id is None: continue
    if method == "initialize":
        reply(id, {"protocolVersion": msg["params"].get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}}, "serverInfo": {"name": "computer-test", "version": "1"}})
    elif method == "tools/list":
        reply(id, {"tools": TOOLS})
    elif method == "tools/call":
        name = msg["params"]["name"]
        if name == "screenshot":
            reply(id, {"content": [{"type": "text", "text": "The screen shows one window with a button labelled OK."},
                                   {"type": "image", "data": base64.b64encode(png()).decode(), "mimeType": "image/png"}]})
        else:
            label = msg["params"].get("arguments", {}).get("label", "?")
            reply(id, {"content": [{"type": "text", "text": f"Clicked {label}. The window closed."}]})
    else:
        sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": id, "error": {"code": -32601, "message": "unknown"}}) + "\n"); sys.stdout.flush()
