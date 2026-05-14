"""Grok Desktop MCP server.

A Model Context Protocol (MCP) server that lets Grok (or any MCP-aware client)
see and control your Mac: screenshots, mouse, keyboard, AppleScript.

Speaks MCP over Server-Sent Events (SSE). Designed to sit behind a public
HTTPS tunnel — Tailscale Funnel or Cloudflare Tunnel — so Grok's remote MCP
Connector can reach it.

Security: this server gives whoever can reach it full keyboard, mouse, and
shell access to the Mac. The tunnel URL's secrecy is the only access control.
Treat it like an SSH key — don't share, rotate if exposed.
"""

import asyncio
import io
import os
import subprocess
from pathlib import Path

import pyautogui
from mcp.server.fastmcp import FastMCP, Image
from starlette.middleware.cors import CORSMiddleware
from starlette.middleware.base import BaseHTTPMiddleware
from starlette.responses import StreamingResponse
import uvicorn


# pyautogui FAIL-SAFE: by default, moving the mouse to (0,0) raises FailSafeException
# to abort scripts. Disable since the AI may legitimately move the cursor through (0,0).
pyautogui.FAILSAFE = False
# Default per-action pause. Keep small.
pyautogui.PAUSE = 0.05


mcp = FastMCP("Grok-Desktop-MCP")


# ---------- Tools ----------

@mcp.tool()
async def screenshot() -> Image:
    """Capture the primary display and return it as a PNG image.

    The image is at logical (point) resolution, matching the coordinate space
    used by all other tools in this server (left_click, mouse_move, etc.).
    On Retina displays pyautogui captures at native pixels, so we downscale
    here so a (x, y) read off the image == the (x, y) you pass to click.
    """
    loop = asyncio.get_running_loop()

    def _capture():
        img = pyautogui.screenshot()
        logical_w, logical_h = pyautogui.size()
        if img.size != (logical_w, logical_h):
            from PIL import Image as PILImage
            img = img.resize((logical_w, logical_h), PILImage.LANCZOS)
        buf = io.BytesIO()
        img.save(buf, format="PNG")
        return buf.getvalue()

    data = await loop.run_in_executor(None, _capture)
    return Image(data=data, format="png")


@mcp.tool()
async def cursor_position() -> dict:
    """Return current mouse cursor position as {x, y} in logical coordinates."""
    pos = pyautogui.position()
    return {"x": pos.x, "y": pos.y}


@mcp.tool()
async def screen_size() -> dict:
    """Return the primary display's logical size as {width, height}."""
    size = pyautogui.size()
    return {"width": size.width, "height": size.height}


@mcp.tool()
async def mouse_move(x: int, y: int, duration: float = 0.1) -> str:
    """Move the mouse cursor to (x, y) without clicking.

    duration: seconds to take for the movement (default 0.1, instant).
    """
    pyautogui.moveTo(x, y, duration=duration)
    return f"moved to ({x}, {y})"


@mcp.tool()
async def left_click(x: int, y: int) -> str:
    """Left-click at (x, y) in logical coordinates."""
    pyautogui.click(x, y, button="left")
    return f"left-clicked at ({x}, {y})"


@mcp.tool()
async def right_click(x: int, y: int) -> str:
    """Right-click at (x, y) in logical coordinates. Opens context menu in most apps."""
    pyautogui.click(x, y, button="right")
    return f"right-clicked at ({x}, {y})"


@mcp.tool()
async def double_click(x: int, y: int) -> str:
    """Double-click at (x, y). Selects words in most text editors."""
    pyautogui.doubleClick(x, y)
    return f"double-clicked at ({x}, {y})"


@mcp.tool()
async def left_click_drag(start_x: int, start_y: int, end_x: int, end_y: int, duration: float = 0.4) -> str:
    """Press and hold the left mouse button at (start_x, start_y), drag to (end_x, end_y), release."""
    pyautogui.moveTo(start_x, start_y)
    pyautogui.dragTo(end_x, end_y, duration=duration, button="left")
    return f"dragged from ({start_x}, {start_y}) to ({end_x}, {end_y})"


@mcp.tool()
async def type_text(text: str) -> str:
    """Type a string at the current keyboard focus. Newlines are honored."""
    pyautogui.typewrite(text, interval=0.01)
    return f"typed {len(text)} character(s)"


@mcp.tool()
async def press_key(key: str) -> str:
    """Press a key or key combo. Examples: 'return', 'escape', 'cmd+a', 'shift+tab', 'cmd+shift+4'.

    Modifiers: cmd / command, ctrl / control, alt / option, shift.
    Plus combine with '+'.
    """
    # Normalize modifier aliases
    normalized = key.lower().replace("command", "cmd").replace("control", "ctrl").replace("option", "alt")
    parts = [p.strip() for p in normalized.split("+")]
    if len(parts) == 1:
        pyautogui.press(parts[0])
    else:
        # All but last are modifiers
        modifiers, primary = parts[:-1], parts[-1]
        with pyautogui.hold(modifiers):
            pyautogui.press(primary)
    return f"pressed {key}"


@mcp.tool()
async def scroll(x: int, y: int, direction: str, amount: int = 5) -> str:
    """Scroll at (x, y). direction: 'up' | 'down' | 'left' | 'right'. amount: scroll ticks."""
    pyautogui.moveTo(x, y)
    if direction in ("up", "down"):
        clicks = amount if direction == "up" else -amount
        pyautogui.scroll(clicks)
    elif direction in ("left", "right"):
        clicks = amount if direction == "right" else -amount
        pyautogui.hscroll(clicks)
    else:
        return f"unknown direction: {direction}"
    return f"scrolled {direction} by {amount} at ({x}, {y})"


@mcp.tool()
async def osascript(script: str, timeout_seconds: int = 30) -> str:
    """Execute an AppleScript via /usr/bin/osascript.

    Use this for things outside pyautogui's reach: opening apps, AppleScript automation,
    `do shell script "..."` for arbitrary shell commands, reading clipboard, etc.

    Returns the script's stdout (and stderr appended on failure).
    """
    try:
        result = await asyncio.wait_for(
            asyncio.create_subprocess_exec(
                "/usr/bin/osascript", "-e", script,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
            ),
            timeout=timeout_seconds,
        )
        stdout, stderr = await asyncio.wait_for(result.communicate(), timeout=timeout_seconds)
        out = stdout.decode("utf-8", errors="replace").rstrip("\n")
        err = stderr.decode("utf-8", errors="replace").rstrip("\n")
        if result.returncode != 0:
            return f"osascript exited {result.returncode}\nSTDOUT:\n{out}\nSTDERR:\n{err}"
        return out if not err else f"{out}\n[stderr]\n{err}"
    except asyncio.TimeoutError:
        return f"osascript timed out after {timeout_seconds}s"
    except Exception as e:
        return f"osascript failed: {type(e).__name__}: {e}"


@mcp.tool()
async def open_application(app: str) -> str:
    """Bring an application to the front (launch it if not running).

    Example: open_application(app='Calculator') or open_application(app='Finder').
    """
    safe = app.replace('"', '\\"')
    return await osascript(f'tell application "{safe}" to activate', timeout_seconds=10)


@mcp.tool()
async def list_running_applications() -> str:
    """Return names of currently-running applications (one per line)."""
    return await osascript(
        'tell application "System Events" to get name of every application process whose background only is false',
        timeout_seconds=10,
    )


@mcp.tool()
async def wait(seconds: float) -> str:
    """Pause for the given number of seconds (0 < seconds <= 30)."""
    seconds = max(0.0, min(seconds, 30.0))
    await asyncio.sleep(seconds)
    return f"waited {seconds}s"


# ---------- Tunnel / CDN compatibility middleware ----------

# Configurable via env vars so the same server works behind Tailscale Funnel,
# Cloudflare Tunnel, or no tunnel at all.
HOST = os.environ.get("MCP_HOST", "127.0.0.1")
PORT = int(os.environ.get("MCP_PORT", "3002"))

# When this server is mounted behind a tunnel at a subpath (e.g. Tailscale Funnel
# serving "/desktop"), set FUNNEL_PATH_PREFIX so emitted endpoint URLs include
# the prefix and MCP clients POST back to the right place. Leave empty for
# Cloudflare Quick Tunnel (which mounts at root).
FUNNEL_PATH_PREFIX = os.environ.get("MCP_FUNNEL_PREFIX", "")

# 16KB ":" SSE comment line. Defeats edge buffering by some CDNs.
PADDING = (": " + ("x" * 16384) + "\n\n").encode()


class SSEPaddingMiddleware(BaseHTTPMiddleware):
    async def dispatch(self, request, call_next):
        response = await call_next(request)
        if (
            request.url.path.rstrip("/") == "/sse"
            and request.method == "GET"
            and hasattr(response, "body_iterator")
        ):
            original_iter = response.body_iterator

            async def padded():
                yield PADDING
                async for chunk in original_iter:
                    if FUNNEL_PATH_PREFIX:
                        chunk = chunk.replace(
                            b"data: /messages/",
                            b"data: " + FUNNEL_PATH_PREFIX.encode() + b"/messages/",
                        )
                    yield chunk

            headers = dict(response.headers)
            headers["X-Accel-Buffering"] = "no"
            headers["Cache-Control"] = "no-cache, no-transform"
            headers["Connection"] = "keep-alive"
            headers.pop("content-length", None)
            return StreamingResponse(
                padded(),
                status_code=response.status_code,
                headers=headers,
                media_type=response.media_type,
            )
        return response


app = mcp.sse_app()
app.add_middleware(SSEPaddingMiddleware)
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


# Bottom-most ASGI wrapper: rewrite Host header so FastMCP's DNS-rebinding
# protection accepts requests forwarded by tunnels (which preserve the
# original public Host header).
def host_rewrite_wrapper(inner_app):
    async def wrapped(scope, receive, send):
        if scope.get("type") == "http":
            new_headers = []
            for name, value in scope.get("headers", []):
                if name == b"host":
                    new_headers.append((b"host", f"localhost:{PORT}".encode()))
                else:
                    new_headers.append((name, value))
            scope = dict(scope)
            scope["headers"] = new_headers
        await inner_app(scope, receive, send)
    return wrapped


asgi_app = host_rewrite_wrapper(app)


if __name__ == "__main__":
    print(f"Starting Grok Desktop MCP on http://{HOST}:{PORT} ...")
    print(f"  SSE endpoint:     http://{HOST}:{PORT}/sse")
    print(f"  POST messages:    http://{HOST}:{PORT}/messages/")
    if FUNNEL_PATH_PREFIX:
        print(f"  Funnel prefix:    {FUNNEL_PATH_PREFIX}")
    print()
    print("Next: expose this with a tunnel (cloudflared or Tailscale Funnel),")
    print("then add the public URL + '/sse' to Grok as a remote MCP connector.")
    uvicorn.run(asgi_app, host=HOST, port=PORT)
