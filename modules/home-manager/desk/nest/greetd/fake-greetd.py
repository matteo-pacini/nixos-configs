"""A stand-in for greetd's socket, for the login screen in desk-nest
(`desk-nest greeter`). It speaks greetd's IPC (a native-endian 32-bit length,
then JSON; greetd_ipc in greetd's source) as greetd answers it, for one user
with one hidden prompt:

  create_session          -> auth_message secret "Password:"
  post_auth_message_response
    "nest-unlock"         -> success (the session is ready)
    anything else         -> after 2 s, as pam_unix's delay, error
                             auth_error, and the session is gone
  start_session           -> success when ready, else error "session is not
                             ready"
  cancel_session          -> success, the session gone (also with none)

It logs each request's type, and for an answer only "right" or "wrong", to
the log file, with start_session's cmd and env.

Usage: fake-greetd.py <socket path> <log file>
"""

import json
import os
import socket
import struct
import sys
import time

WORD = "nest-unlock"


def log(path, line):
    with open(path, "a") as f:
        f.write(line + "\n")


def read(conn):
    head = b""
    while len(head) < 4:
        chunk = conn.recv(4 - len(head))
        if not chunk:
            return None
        head += chunk
    (length,) = struct.unpack("=I", head)
    body = b""
    while len(body) < length:
        chunk = conn.recv(length - len(body))
        if not chunk:
            return None
        body += chunk
    return json.loads(body)


def send(conn, message):
    body = json.dumps(message).encode()
    conn.sendall(struct.pack("=I", len(body)) + body)


def serve(conn, logfile):
    # None: no session; "asking": the prompt is out; "ready": authenticated.
    session = None
    while True:
        req = read(conn)
        if req is None:
            return
        kind = req.get("type")
        if kind == "create_session":
            log(logfile, f"create_session {req.get('username')}")
            session = "asking"
            send(conn, {"type": "auth_message", "auth_message_type": "secret", "auth_message": "Password:"})
        elif kind == "post_auth_message_response":
            right = req.get("response") == WORD
            log(logfile, "post_auth_message_response " + ("right" if right else "wrong"))
            if session != "asking":
                send(conn, {"type": "error", "error_type": "error", "description": "no session under configuration"})
            elif right:
                session = "ready"
                send(conn, {"type": "success"})
            else:
                time.sleep(2)
                session = None
                send(conn, {"type": "error", "error_type": "auth_error", "description": "pam_authenticate: AUTH_ERR"})
        elif kind == "start_session":
            log(logfile, f"start_session cmd={json.dumps(req.get('cmd'))} env={json.dumps(req.get('env'))}")
            if session == "ready":
                session = None
                send(conn, {"type": "success"})
            else:
                send(conn, {"type": "error", "error_type": "error", "description": "session is not ready"})
        elif kind == "cancel_session":
            log(logfile, "cancel_session")
            session = None
            send(conn, {"type": "success"})
        else:
            log(logfile, f"unknown request {kind}")
            send(conn, {"type": "error", "error_type": "error", "description": "unknown request"})


def main():
    path, logfile = sys.argv[1], sys.argv[2]
    if os.path.exists(path):
        os.unlink(path)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(path)
    server.listen(1)
    log(logfile, "listening")
    while True:
        conn, _ = server.accept()
        with conn:
            serve(conn, logfile)


if __name__ == "__main__":
    main()
