import signal
import sys

# Fixture for ports/test.lua: a listener that ignores SIGTERM, so the action's
# SIGKILL fallback has something to act on.
import http.server

signal.signal(signal.SIGTERM, signal.SIG_IGN)
server = http.server.HTTPServer(
    ("127.0.0.1", int(sys.argv[1])), http.server.SimpleHTTPRequestHandler
)
server.serve_forever()
