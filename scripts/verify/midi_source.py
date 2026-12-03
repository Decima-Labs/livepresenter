#!/usr/bin/env python3
"""A made-up MIDI device: a CoreMIDI source named by the first argument, which sends what each line
on stdin asks for and quits when stdin closes.

  note <channel 1-16> <note 0-127> <velocity 0-127>    a note on
  off <channel 1-16> <note 0-127>                      a note off
  program <channel 1-16> <program 0-127>               a program change
  raw <hex>                                            bytes as given
"""

import ctypes
import struct
import sys

UTF8 = 0x08000100
cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
cf.CFStringCreateWithCString.restype = ctypes.c_void_p
cf.CFStringCreateWithCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
midi = ctypes.CDLL("/System/Library/Frameworks/CoreMIDI.framework/CoreMIDI")
midi.MIDIClientCreate.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_uint32)]
midi.MIDISourceCreate.argtypes = [ctypes.c_uint32, ctypes.c_void_p, ctypes.POINTER(ctypes.c_uint32)]
midi.MIDIReceived.argtypes = [ctypes.c_uint32, ctypes.c_char_p]
midi.MIDIEndpointDispose.argtypes = [ctypes.c_uint32]


def name(text):
    return cf.CFStringCreateWithCString(None, text.encode(), UTF8)


client = ctypes.c_uint32()
source = ctypes.c_uint32()
if midi.MIDIClientCreate(name("verify"), None, None, ctypes.byref(client)) != 0:
    sys.exit("midi_source: no CoreMIDI client")
if midi.MIDISourceCreate(client, name(sys.argv[1]), ctypes.byref(source)) != 0:
    sys.exit("midi_source: no CoreMIDI source")
print("ready", flush=True)


def send(data):
    # A MIDIPacketList of one packet, packed to 4 bytes: count, time stamp 0 (now), length, data.
    packet = struct.pack("<IQH", 1, 0, len(data)) + data
    midi.MIDIReceived(source, packet + bytes(256))


for line in sys.stdin:
    words = line.split()
    if not words:
        continue
    if words[0] == "note":
        channel, note, velocity = map(int, words[1:4])
        send(bytes([0x90 | (channel - 1), note, velocity]))
    elif words[0] == "off":
        channel, note = map(int, words[1:3])
        send(bytes([0x80 | (channel - 1), note, 0]))
    elif words[0] == "program":
        channel, program = map(int, words[1:3])
        send(bytes([0xC0 | (channel - 1), program]))
    elif words[0] == "raw":
        send(bytes.fromhex(words[1]))
    print("sent", flush=True)
midi.MIDIEndpointDispose(source)
