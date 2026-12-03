#!/usr/bin/env python3
"""The one service the customer shares: a maintenance console on loopback.

usage: console.py PORT-FILE   (listens on 127.0.0.1, writes its port there)
One line in, one line out: status | restart pump-controller.
"""
import socketserver
import sys

state = {"pump-controller": "FAULT (stale config)"}


class Console(socketserver.StreamRequestHandler):
    def handle(self):
        self.wfile.write(b"site-1 maintenance console\n")
        for line in self.rfile:
            cmd = line.decode(errors="replace").strip()
            if cmd == "status":
                reply = "pump-controller: " + state["pump-controller"]
            elif cmd == "restart pump-controller":
                state["pump-controller"] = "OK"
                reply = "pump-controller: restarted"
            else:
                reply = "commands: status | restart pump-controller"
            self.wfile.write(reply.encode() + b"\n")


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


with Server(("127.0.0.1", 0), Console) as srv:
    with open(sys.argv[1], "w") as f:
        f.write(str(srv.server_address[1]))
    srv.serve_forever()
