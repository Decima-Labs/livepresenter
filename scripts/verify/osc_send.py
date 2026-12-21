#!/usr/bin/env python3
"""Sends one OSC message over UDP as a lighting desk would.
Usage: osc_send.py <port> <host> <address> [<string argument>...]"""

import socket
import sys


def padded(text):
    data = text.encode() + b"\0"
    return data + b"\0" * (-len(data) % 4)


port, host, address, strings = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4:]
message = padded(address) + padded("," + "s" * len(strings)) + b"".join(padded(s) for s in strings)
sender = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sender.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 65535)
sender.sendto(message, (host, port))
