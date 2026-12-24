#!/usr/bin/env python3
"""Gives Wine sockets their real local port on macOS 27.3 when a network filter app is running.

Steam's window never loads on macOS 27.3 for some users: it stays on "Loading Steam's window", Steam's
console_log says "Failed to reconnect to websocket: wine" and its web helper "Transport SendMsg: socket not
ready". On macOS 27.3, when a NetworkExtension content filter is active (LuLu and Microsoft Defender confirmed;
other firewall, VPN and security apps use the same framework), getsockname() on a TCP socket right after a
non-blocking connect() reports local port 0 until the handshake completes. wineserver reads the local address
once, right after connect() (IOCTL_AFD_WINE_CONNECT in server/sock.c), and never again. So the socket keeps
port 0 for its whole life in getsockname() and the TCP table, and Steam, which looks its own web helper's
loopback connection up in that table, finds no match and refuses it. WineHQ bug 60704; CodeWeavers reported it
to Apple as an OS bug (2026-12-16).

Two changes in server/sock.c, both small:
 1. Before connecting an unbound TCP socket, bind it to port 0. bind() assigns the port at once, so the address
    read after connect() is right. Confirmed to make Steam's window load on 27.3 (WineHQ 60704, comment 1).
 2. When a connecting socket becomes connected, read its local address again (belt and braces, for a socket
    that was bound some other way).
Both only make Wine report the address the kernel actually uses; nothing changes where the kernel already
assigned the port at connect().

Usage: wineserver-connect-port.py <wine source dir>. Edits in place; fails if the code isn't as expected.
"""
import sys
from pathlib import Path

MARK = "mapc_connect_port"

BIND_BEFORE_CONNECT = r'''        memcpy( &peer_addr, &unix_addr, sizeof(unix_addr) );
        /* MaPC (mapc_connect_port, engine/patches/wineserver-connect-port.py): bind an unbound TCP socket to
         * port 0 first, so the kernel assigns the local port now. With a network filter active, macOS 27.3
         * reports port 0 after a non-blocking connect() until the handshake completes (WineHQ bug 60704). */
        if (!sock->bound && sock->type == WS_SOCK_STREAM
            && (sock->family == WS_AF_INET || sock->family == WS_AF_INET6))
        {
            union unix_sockaddr any_addr;
            socklen_t any_len = get_unix_sockaddr_any( &any_addr, sock->family );

            if (any_len) bind( unix_fd, &any_addr.addr, any_len );
        }
        ret = connect( unix_fd, &unix_addr.addr, unix_len );
'''

REFRESH_ON_CONNECTED = r'''        else if (event & POLLOUT)
        {
            union unix_sockaddr unix_addr;
            socklen_t unix_len = sizeof(unix_addr);

            sock->state = SOCK_CONNECTED;
            sock->connect_time = current_time;
            sock->errors[AFD_POLL_BIT_CONNECT_ERR] = 0;
            /* MaPC (mapc_connect_port): the local port may only exist now (macOS 27.3, WineHQ bug 60704). */
            if (!getsockname( get_unix_fd( fd ), &unix_addr.addr, &unix_len ))
                sock->addr_len = sockaddr_from_unix( &unix_addr, &sock->addr.addr, sizeof(sock->addr) );
        }
'''


def replace_once(text, old, new, what):
    n = text.count(old)
    if n != 1:
        sys.exit(f"wineserver connect-port patch: expected 1 {what}, found {n}")
    return text.replace(old, new)


def main():
    path = Path(sys.argv[1]) / "server/sock.c"
    text = path.read_text()
    if MARK in text:
        return
    text = replace_once(text,
                        "        memcpy( &peer_addr, &unix_addr, sizeof(unix_addr) );\n"
                        "        ret = connect( unix_fd, &unix_addr.addr, unix_len );\n",
                        BIND_BEFORE_CONNECT, "connect() in IOCTL_AFD_WINE_CONNECT")
    text = replace_once(text,
                        "        else if (event & POLLOUT)\n"
                        "        {\n"
                        "            sock->state = SOCK_CONNECTED;\n"
                        "            sock->connect_time = current_time;\n"
                        "            sock->errors[AFD_POLL_BIT_CONNECT_ERR] = 0;\n"
                        "        }\n",
                        REFRESH_ON_CONNECTED, "SOCK_CONNECTING -> SOCK_CONNECTED in sock_poll_event")
    path.write_text(text)


if __name__ == "__main__":
    main()
