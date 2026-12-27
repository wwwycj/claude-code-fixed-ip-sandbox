#!/usr/bin/env python3
import base64
import ipaddress
import os
import select
import socket
import threading
import time

UPSTREAM_IP = os.environ["UPSTREAM_PROXY_IP"]
UPSTREAM_PORT = int(os.environ.get("UPSTREAM_PROXY_PORT", "48112"))
LISTEN_HOST = "172.31.240.2"
LISTEN_PORT = 18080
MAX_HEADER = 16384
TUNNEL_SLOTS = threading.BoundedSemaphore(48)


def load_auth():
    with open("/run/secrets/nm_auth", "r", encoding="utf-8") as f:
        raw = f.read().strip()
    return base64.b64encode(raw.encode("utf-8")).decode("ascii")


AUTH_B64 = load_auth()


def allowed_target(authority):
    if not authority or any(c in authority for c in ("\r", "\n", " ", "\t")):
        raise ValueError("bad authority")
    if authority.startswith("["):
        host, port_s = authority[1:].split("]:", 1)
    else:
        host, port_s = authority.rsplit(":", 1)
    port = int(port_s)
    if not (1 <= port <= 65535):
        raise ValueError("bad port")
    if host.lower() == "localhost" or host.lower().endswith(".localhost"):
        raise ValueError("localhost blocked")
    try:
        ip = ipaddress.ip_address(host)
        if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved or ip.is_multicast or ip.is_unspecified:
            raise ValueError("private/reserved IP blocked")
    except ValueError as e:
        if str(e) != "bad IP address":
            # ipaddress raises ValueError('... does not appear to be an IPv4 or IPv6 address') for domains
            if "does not appear" not in str(e):
                raise
    return authority


def read_headers(sock):
    data = bytearray()
    while b"\r\n\r\n" not in data:
        chunk = sock.recv(4096)
        if not chunk:
            raise ConnectionError("eof before headers")
        data.extend(chunk)
        if len(data) > MAX_HEADER:
            raise ValueError("headers too large")
    head, rest = bytes(data).split(b"\r\n\r\n", 1)
    return head.decode("iso-8859-1"), rest


def send_simple(client, code, reason):
    body = f"{code} {reason}\n".encode("utf-8")
    client.sendall(f"HTTP/1.1 {code} {reason}\r\nContent-Type: text/plain\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n".encode("ascii") + body)


def pipe_both(a, b):
    sockets = [a, b]
    try:
        while True:
            ready, _, _ = select.select(sockets, [], [], 3600)
            if not ready:
                break
            for s in ready:
                data = s.recv(65536)
                if not data:
                    return
                other = b if s is a else a
                other.sendall(data)
    except (OSError, ValueError):
        pass
    finally:
        for s in sockets:
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def handle_client(client):
    upstream = None
    acquired = TUNNEL_SLOTS.acquire(blocking=False)
    try:
        client.settimeout(20)
        head, initial_body = read_headers(client)
        lines = head.split("\r\n")
        parts = lines[0].split(" ")
        if len(parts) != 3:
            send_simple(client, 400, "Bad Request")
            return
        method, target, _ = parts
        if method.upper() == "CONNECT":
            authority = allowed_target(target)
            upstream = socket.create_connection((UPSTREAM_IP, UPSTREAM_PORT), timeout=15)
            upstream.settimeout(20)
            req = (
                f"CONNECT {authority} HTTP/1.1\r\n"
                f"Host: {authority}\r\n"
                f"Proxy-Authorization: Basic {AUTH_B64}\r\n"
                f"Proxy-Connection: Keep-Alive\r\n\r\n"
            ).encode("ascii")
            upstream.sendall(req)
            uhead, urest = read_headers(upstream)
            uline = uhead.split("\r\n")[0]
            code = int(uline.split(" ")[1])
            if code == 407:
                send_simple(client, 407, "Upstream Auth Required")
                return
            if code != 200:
                send_simple(client, 502, "Bad Gateway")
                return
            client.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
            if urest:
                # Upstream should never send payload before our inner TLS ClientHello.
                pass
            upstream.settimeout(None)
            client.settimeout(None)
            pipe_both(client, upstream)
            return

        # Plain HTTP: forward absolute-form to upstream with auth injected, connection close semantics.
        if not target.lower().startswith("http://"):
            send_simple(client, 400, "Use CONNECT for HTTPS")
            return
        allowed_target(target.split("//", 1)[1].split("/", 1)[0])
        out_headers = [f"{method} {target} HTTP/1.1", f"Proxy-Authorization: Basic {AUTH_B64}", "Proxy-Connection: close", "Connection: close"]
        for line in lines[1:]:
            if not line or ":" not in line:
                continue
            k = line.split(":", 1)[0].strip().lower()
            if k in ("proxy-authorization", "proxy-connection", "connection", "keep-alive"):
                continue
            out_headers.append(line)
        upstream = socket.create_connection((UPSTREAM_IP, UPSTREAM_PORT), timeout=15)
        upstream.settimeout(None)
        upstream.sendall(("\r\n".join(out_headers) + "\r\n\r\n").encode("iso-8859-1") + initial_body)
        client.settimeout(None)
        pipe_both(client, upstream)
    except Exception:
        try:
            send_simple(client, 502, "Proxy Failure")
        except OSError:
            pass
    finally:
        if upstream:
            try:
                upstream.close()
            except OSError:
                pass
        try:
            client.close()
        except OSError:
            pass
        if acquired:
            TUNNEL_SLOTS.release()


def main():
    # Drop privileges; listener is high port and firewall was already installed by root entrypoint.
    os.setgroups([])
    os.setgid(10001)
    os.setuid(10001)
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((LISTEN_HOST, LISTEN_PORT))
    srv.listen(64)
    while True:
        try:
            c, _ = srv.accept()
        except InterruptedError:
            continue
        threading.Thread(target=handle_client, args=(c,), daemon=True).start()


if __name__ == "__main__":
    main()
