"""
mcp_opcua.py - PC-side client for the AX sequencer program over OPC UA.

This replaces the snap7 client of the TIA version: SIMATIC AX has no
non-optimized data blocks and its hardware config offers only OPC UA, web
server and syslog services, so the PLC is reached through its OPC UA server.

    pip install asyncua

Nodes are found by browse name (McpCfg, McpCommand, McpStat, McpSeq, McpLog
and their members), so the code does not depend on how AX numbers NodeIds.
"""
from __future__ import annotations

import time
from dataclasses import dataclass

from asyncua import ua
from asyncua.sync import Client

CAPACITY = 2000
MUX_KEEP, MUX_OPEN = 0, 255
FLAG_KEEP_STIM = 0x01

CMD_NOP, CMD_START, CMD_STOP, CMD_SET_STIM, CMD_SELECT_MUX, CMD_VALIDATE, CMD_RESET_FAULT = range(7)
STATES = {0: "IDLE", 1: "RUNNING", 2: "DONE", 3: "STOPPED", 4: "FAULT"}
RESULTS = {
    0: "OK", -1: "BUSY (sequence running)", -2: "FAULT active, reset first",
    -3: "stepCount is 0 or larger than capacity", -4: "mux channel argument > 8",
    -5: "step times not ascending", -6: "invalid mux value in a step",
    -7: "passLength_ms not greater than last step time", -10: "checksum mismatch",
    -99: "unknown command",
}

VT = ua.VariantType
# OPC UA type of every member the PC writes (ST type in comments)
CFG_TYPES = {
    "watchdog_ms": VT.UInt32,           # UDINT
    "muxBreak_ms": VT.UInt16,           # UINT
    "muxSettleDefault_ms": VT.UInt16,   # UINT
    "muxSettle_ms": VT.UInt16,          # ARRAY[1..8] OF UINT
    "safeStim": VT.Byte,                # BYTE
    "stimEnableMask": VT.Byte,          # BYTE
    "wdLetSequenceFinish": VT.Boolean,  # BOOL
    "endToSafe": VT.Boolean,            # BOOL
    "tick_ms": VT.UInt16,               # UINT
    "spareOutputs": VT.UInt16,          # WORD
}
CMD_TYPES = {
    "heartbeat": VT.UInt16, "cmdSeq": VT.UInt16, "cmdCode": VT.UInt16,
    "repeats": VT.UInt16, "staticStim": VT.Byte, "muxChannel": VT.Byte,
    "expectedChecksum": VT.UInt32,
}
SEQ_TYPES = {
    "stepCount": VT.UInt16, "passLength_ms": VT.UInt32,
    "t_ms": VT.UInt32, "stim": VT.Byte, "mux": VT.Byte, "flags": VT.Byte,
}
GLOBALS = ("McpCfg", "McpCommand", "McpStat", "McpSeq", "McpLog")


@dataclass
class Step:
    t_ms: int
    stim: int | None = None      # None = keep the current stimulus pattern
    mux: int = MUX_KEEP          # 0 keep, 1..8 select, 255 open all


def checksum(steps: list[Step], pass_length_ms: int) -> int:
    """Same algorithm as McpMain: ROL1, XOR t_ms, XOR stim<<24|mux<<16|flags<<8."""
    cs = 0
    for s in steps:
        flags = FLAG_KEEP_STIM if s.stim is None else 0
        cs = ((cs << 1) | (cs >> 31)) & 0xFFFFFFFF
        cs ^= s.t_ms ^ (((s.stim or 0) & 0xFF) << 24) ^ (s.mux << 16) ^ (flags << 8)
    cs = ((cs << 1) | (cs >> 31)) & 0xFFFFFFFF
    return cs ^ (pass_length_ms & 0xFFFFFFFF)


def validate(steps: list[Step], pass_length_ms: int, capacity: int = CAPACITY) -> None:
    if not 1 <= len(steps) <= capacity:
        raise ValueError(f"need 1..{capacity} steps")
    prev = 0
    for i, s in enumerate(steps):
        if s.t_ms < prev:
            raise ValueError(f"step {i}: time goes backwards")
        if not (0 <= s.mux <= 8 or s.mux == MUX_OPEN):
            raise ValueError(f"step {i}: mux must be 0..8 or 255")
        if s.stim is not None and not 0 <= s.stim <= 0xFF:
            raise ValueError(f"step {i}: stim must be one byte")
        prev = s.t_ms
    if pass_length_ms and pass_length_ms <= prev:
        raise ValueError("pass_length_ms must be greater than the last step time (or 0)")


class Rig:
    """One OPC UA session to the PLC."""

    def __init__(self, url: str = "opc.tcp://10.168.152.138:4840",
                 user: str | None = None, password: str | None = None, timeout: float = 5):
        self.c = Client(url, timeout=timeout)
        if user:
            self.c.set_user(user)
            self.c.set_password(password or "")
        self.c.connect()
        self.n = self._discover()
        self._seq = self.c.get_node(self.n["McpCommand"]["cmdSeq"]).read_value()
        self._hb = self.c.get_node(self.n["McpCommand"]["heartbeat"]).read_value()
        self.capacity = self._read("McpSeq", "capacity")

    def close(self):
        self.c.disconnect()

    # ------------------------------------------------------------ discovery
    def _discover(self) -> dict:
        """Breadth-first search under Objects for the five interface globals."""
        found, queue, seen = {}, [(self.c.nodes.objects, 0)], set()
        while queue and len(found) < len(GLOBALS):
            node, depth = queue.pop(0)
            for child in node.get_children():
                if child.nodeid in seen:
                    continue
                seen.add(child.nodeid)
                name = child.read_browse_name().Name
                if name in GLOBALS and name not in found:
                    found[name] = {c.read_browse_name().Name: c.nodeid for c in child.get_children()}
                elif depth < 5 and name not in ("Server", "Aliases", "Locations"):
                    queue.append((child, depth + 1))
        missing = set(GLOBALS) - set(found)
        if missing:
            raise RuntimeError(f"OPC UA nodes not found: {sorted(missing)} - "
                               "check the S7.extern/OpcUa pragmas and that the program is loaded")
        return found

    # ------------------------------------------------------------ helpers
    def _node(self, glob, member):
        return self.c.get_node(self.n[glob][member])

    def _read(self, glob, member):
        return self._node(glob, member).read_value()

    def _write(self, glob, member, value, vtype):
        # S7 OPC UA servers reject writes that carry timestamps: send the value only
        self._node(glob, member).write_value(ua.DataValue(ua.Variant(value, vtype)))

    def status(self) -> dict:
        names = list(self.n["McpStat"].keys())
        values = self.c.read_values([self.c.get_node(self.n["McpStat"][k]) for k in names])
        d = dict(zip(names, values))
        d["stateName"] = STATES.get(d.get("state"), "?")
        d["cmdResultText"] = RESULTS.get(d.get("cmdResult"), "?")
        return d

    def heartbeat(self):
        """Call about once per second while outputs are active (watchdog)."""
        self._hb = (self._hb + 1) & 0xFFFF
        self._write("McpCommand", "heartbeat", self._hb, VT.UInt16)

    def write_config(self, **values):
        """e.g. write_config(muxBreak_ms=5, muxSettle_ms=[0]*8). Only while idle."""
        for k, v in values.items():
            self._write("McpCfg", k, v, CFG_TYPES[k])

    # ------------------------------------------------------------ handshake
    def command(self, code, repeats=1, stim=0, mux=0, expected_cs=0, timeout=2.0) -> dict:
        w = self._write
        w("McpCommand", "cmdCode", code, VT.UInt16)
        w("McpCommand", "repeats", repeats, VT.UInt16)
        w("McpCommand", "staticStim", stim & 0xFF, VT.Byte)
        w("McpCommand", "muxChannel", mux, VT.Byte)
        w("McpCommand", "expectedChecksum", expected_cs, VT.UInt32)
        self._seq = ((self._seq + 1) & 0xFFFF) or 1
        w("McpCommand", "cmdSeq", self._seq, VT.UInt16)          # last
        t0 = time.monotonic()
        while time.monotonic() - t0 < timeout:
            st = self.status()
            if st["cmdAck"] == self._seq:
                if st["cmdResult"] != 0:
                    raise RuntimeError(f"PLC refused command {code}: {st['cmdResultText']} "
                                       f"(errorStep {st['errorStep']})")
                return st
            time.sleep(0.01)
        raise TimeoutError("PLC did not acknowledge (is the program running?)")

    # ------------------------------------------------------------ high level
    def load_sequence(self, steps: list[Step], pass_length_ms: int = 0) -> int:
        if self.status()["state"] == 1:
            raise RuntimeError("sequence running: stop it before loading a new table")
        validate(steps, pass_length_ms, self.capacity)
        pad = self.capacity - len(steps)
        t = [s.t_ms for s in steps] + [0] * pad
        stim = [(s.stim or 0) & 0xFF for s in steps] + [0] * pad
        mux = [s.mux for s in steps] + [0] * pad
        flags = [FLAG_KEEP_STIM if s.stim is None else 0 for s in steps] + [0] * pad
        self._write("McpSeq", "t_ms", t, VT.UInt32)
        self._write("McpSeq", "stim", stim, VT.Byte)
        self._write("McpSeq", "mux", mux, VT.Byte)
        self._write("McpSeq", "flags", flags, VT.Byte)
        self._write("McpSeq", "passLength_ms", pass_length_ms, VT.UInt32)
        self._write("McpSeq", "stepCount", len(steps), VT.UInt16)
        cs = checksum(steps, pass_length_ms)
        self.command(CMD_VALIDATE, expected_cs=cs)
        return cs

    def run(self, repeats=1, expected_cs=0):
        return self.command(CMD_START, repeats=repeats, expected_cs=expected_cs)

    def stop(self):
        return self.command(CMD_STOP)

    def set_stim(self, pattern: int):
        return self.command(CMD_SET_STIM, stim=pattern)

    def select_mux(self, channel: int, wait_ready=True, timeout=2.0):
        self.command(CMD_SELECT_MUX, mux=channel)
        t0 = time.monotonic()
        while wait_ready and time.monotonic() - t0 < timeout:
            st = self.status()
            if st["muxChannel"] == channel and st["muxReady"]:
                return st
            time.sleep(0.005)
        return self.status()

    def reset_fault(self):
        return self.command(CMD_RESET_FAULT)

    def wait_done(self, timeout=60.0, poll=0.1) -> dict:
        """Poll until the sequence is no longer RUNNING, sending heartbeats."""
        t0, last_hb = time.monotonic(), 0.0
        while time.monotonic() - t0 < timeout:
            if time.monotonic() - last_hb > 0.5:
                self.heartbeat()
                last_hb = time.monotonic()
            st = self.status()
            if st["state"] != 1:
                return st
            time.sleep(poll)
        raise TimeoutError("sequence still running")

    def run_log(self) -> list[tuple[int, int, int]]:
        """[(planned ms, measured us since pass start, DI32 snapshot)] of the current/last pass."""
        n = self._read("McpLog", "loggedSteps")
        t = self._read("McpLog", "t_ms")[:n]
        us = self._read("McpLog", "t_us")[:n]
        di = self._read("McpLog", "inputs")[:n]
        return list(zip(t, us, di))


if __name__ == "__main__":
    demo = [Step(0, 0x01, mux=1), Step(5, 0x03), Step(10, None, mux=MUX_OPEN), Step(20, 0x00)]
    validate(demo, 50)
    print("checksum = 16#%08X" % checksum(demo, 50))
