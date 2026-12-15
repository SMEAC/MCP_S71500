"""
sim_plc.py - OPC UA stand-in for the PLC program, for developing the MCP
server without hardware.

It exposes the same variables (McpCfg, McpCommand, McpStat, McpSeq, McpLog)
and runs a Python port of McpMain.st and McpTick.st. Timing is only as good as
the PC's sleep (roughly 1-2 ms per tick), so it is for logic, not timing.

    pip install asyncua
    python sim_plc.py                    # serves opc.tcp://0.0.0.0:4840
    Rig("opc.tcp://127.0.0.1:4840")      # from mcp_opcua.py
"""
from __future__ import annotations

import asyncio
import sys
import time

from asyncua import Server, ua

VT = ua.VariantType
CAP = 2000

LAYOUT = {
    "McpCfg": {
        "watchdog_ms": (2000, VT.UInt32), "muxBreak_ms": (10, VT.UInt16),
        "muxSettleDefault_ms": (20, VT.UInt16), "muxSettle_ms": ([0] * 8, VT.UInt16),
        "safeStim": (0, VT.Byte), "stimEnableMask": (0xFF, VT.Byte),
        "wdLetSequenceFinish": (False, VT.Boolean), "endToSafe": (False, VT.Boolean),
        "tick_ms": (1, VT.UInt16), "spareOutputs": (0, VT.UInt16),
    },
    "McpCommand": {
        "heartbeat": (0, VT.UInt16), "cmdSeq": (0, VT.UInt16), "cmdCode": (0, VT.UInt16),
        "repeats": (1, VT.UInt16), "staticStim": (0, VT.Byte), "muxChannel": (0, VT.Byte),
        "expectedChecksum": (0, VT.UInt32),
    },
    "McpStat": {
        "cmdAck": (0, VT.UInt16), "cmdResult": (0, VT.Int16), "errorStep": (0, VT.UInt16),
        "validatedSteps": (0, VT.UInt16), "tableChecksum": (0, VT.UInt32),
        "state": (0, VT.UInt16), "faultCode": (0, VT.UInt16), "stepIndex": (0, VT.UInt16),
        "repeatDone": (0, VT.UInt16), "runId": (0, VT.UInt16), "stimOut": (0, VT.Byte),
        "muxOut": (0, VT.Byte), "muxChannel": (0, VT.Byte), "muxReady": (True, VT.Boolean),
        "inputs": (0, VT.UInt32), "elapsed_ms": (0, VT.UInt32), "heartbeatAge_ms": (0, VT.UInt32),
        "tickCount": (0, VT.UInt32), "intervalMax_us": (0, VT.UInt32),
        "intervalMin_us": (0, VT.UInt32), "overruns": (0, VT.UInt32),
    },
    "McpSeq": {
        "capacity": (CAP, VT.UInt16), "stepCount": (0, VT.UInt16), "passLength_ms": (0, VT.UInt32),
        "t_ms": ([0] * CAP, VT.UInt32), "stim": ([0] * CAP, VT.Byte),
        "mux": ([0] * CAP, VT.Byte), "flags": ([0] * CAP, VT.Byte),
    },
    "McpLog": {
        "runId": (0, VT.UInt16), "loggedSteps": (0, VT.UInt16), "passNo": (0, VT.UInt32),
        "t_ms": ([0] * CAP, VT.UInt32), "t_us": ([0] * CAP, VT.UInt32),
        "inputs": ([0] * CAP, VT.UInt32),
    },
}
WRITABLE = {"McpCfg", "McpCommand", "McpSeq"}
IDLE, RUNNING, DONE, STOPPED, FAULT = range(5)
inc = lambda x: 0 if x == 0xFFFF else x + 1   # noqa: E731  (McpInc)
rol1 = lambda x: ((x << 1) | (x >> 31)) & 0xFFFFFFFF  # noqa: E731


class Mux:  # port of McpMux.st
    def __init__(self):
        self.goal, self.phase, self.timer, self.relays = 0, 0, 0, 0

    def __call__(self, target, tick, brk, settle):
        tgt = target if target <= 8 else 0
        if tgt != self.goal:
            self.goal, self.phase = tgt, 1
            if self.relays == 0:
                self.timer = brk
            else:
                self.relays, self.timer = 0, 0
        if self.phase == 1:
            self.relays = 0
            if self.timer >= brk:
                self.timer = 0
                if self.goal == 0:
                    self.phase = 0
                else:
                    self.relays, self.phase = 1 << (self.goal - 1), 2
            else:
                self.timer += tick
        elif self.phase == 2:
            if self.timer + tick >= settle:
                self.phase = 0
            else:
                self.timer += tick
        return self.relays, self.goal, self.phase == 0


class Plc:
    def __init__(self):
        self.g = {gn: {k: (list(v) if isinstance(v, list) else v) for k, (v, _) in m.items()}
                  for gn, m in LAYOUT.items()}
        self.mbx = dict(startReq=0, startSteps=0, startRepeats=0, startPassLen=0, stopReq=0,
                        stimReq=0, stimValue=0, muxReq=0, muxValue=0, resetReq=0)
        self.main_last_seq = 0
        t = self.t = {}
        t.update(init=False, stim=0, mux_target=0, state=IDLE, fault=0, elapsed=0, pass_len=0,
                 pass_no=0, idx=0, steps=0, repeats=0, rep_done=0, run_id=0, l_start=0, l_stop=0,
                 l_stim=0, l_mux=0, l_reset=0, l_hb=0, hb_age=0, wd_pending=False, ticks=0,
                 last_ns=0, pass_ns=0, imax=0, imin=0xFFFFFFFF, overruns=0)
        self.mux = Mux()
        self.inputs = 0

    # ---- port of McpMain.st
    def main(self):
        cmd, stat, seq, cfg = (self.g[k] for k in ("McpCommand", "McpStat", "McpSeq", "McpCfg"))
        mbx = self.mbx
        if cmd["cmdSeq"] == self.main_last_seq:
            return
        self.main_last_seq = cmd["cmdSeq"]
        code, result, pass_len, n = cmd["cmdCode"], 0, 0, 0
        tick = cfg["tick_ms"] or 1
        if code in (1, 5):
            n, cs = seq["stepCount"], 0
            stat["errorStep"] = 0
            if n == 0 or n > CAP:
                result = -3
            else:
                prev = 0
                for i in range(n):
                    if seq["t_ms"][i] < prev:
                        result = -5
                    m = seq["mux"][i]
                    if m > 8 and m != 255:
                        result = -6
                    if result:
                        stat["errorStep"] = i
                        break
                    prev = seq["t_ms"][i]
                    cs = rol1(cs) ^ prev ^ ((seq["stim"][i] << 24) | (m << 16) | (seq["flags"][i] << 8))
                if result == 0:
                    pass_len = seq["passLength_ms"]
                    if pass_len == 0:
                        pass_len = prev + tick
                    elif pass_len <= prev:
                        result = -7
                    cs = rol1(cs) ^ seq["passLength_ms"]
                if result == 0 and cmd["expectedChecksum"] not in (0, cs):
                    result = -10
            stat["tableChecksum"], stat["validatedSteps"] = cs, n
        busy = stat["state"] == RUNNING
        fault = stat["state"] == FAULT
        if code == 0:
            pass
        elif code == 1:
            if busy:
                result = -1
            elif fault:
                result = -2
            elif result == 0:
                mbx.update(startSteps=n, startRepeats=cmd["repeats"], startPassLen=pass_len)
                mbx["startReq"] = inc(mbx["startReq"])
        elif code == 2:
            mbx["stopReq"] = inc(mbx["stopReq"])
        elif code == 3:
            if busy or fault:
                result = -1 if busy else -2
            else:
                mbx["stimValue"] = cmd["staticStim"]
                mbx["stimReq"] = inc(mbx["stimReq"])
        elif code == 4:
            if busy or fault:
                result = -1 if busy else -2
            elif cmd["muxChannel"] > 8:
                result = -4
            else:
                mbx["muxValue"] = cmd["muxChannel"]
                mbx["muxReq"] = inc(mbx["muxReq"])
        elif code == 5:
            pass
        elif code == 6:
            mbx["resetReq"] = inc(mbx["resetReq"])
        else:
            result = -99
        stat["cmdResult"] = result
        stat["cmdAck"] = self.main_last_seq

    # ---- port of McpTick.st
    def tick(self):
        t, cfg, cmd, stat, seq, log, mbx = (self.t,) + tuple(
            self.g[k] for k in ("McpCfg", "McpCommand", "McpStat", "McpSeq", "McpLog")) + (self.mbx,)
        tick = cfg["tick_ms"] or 1
        go_safe = False
        now = time.perf_counter_ns()
        if not t["init"]:
            t.update(init=True, stim=cfg["safeStim"], mux_target=0, state=IDLE, imin=0xFFFFFFFF,
                     l_hb=cmd["heartbeat"])
        else:
            us = (now - t["last_ns"]) // 1000
            t["imax"], t["imin"] = max(t["imax"], us), min(t["imin"], us)
            if us > tick * 1500:
                t["overruns"] += 1
        t["last_ns"] = now
        t["ticks"] = (t["ticks"] + 1) & 0xFFFFFFFF
        if mbx["resetReq"] != t["l_reset"]:
            t["l_reset"] = mbx["resetReq"]
            if t["state"] == FAULT:
                t["state"], t["fault"] = IDLE, 0
            t["hb_age"], t["wd_pending"] = 0, False
        if mbx["stopReq"] != t["l_stop"]:
            t["l_stop"] = mbx["stopReq"]
            go_safe = True
            if t["state"] in (RUNNING, DONE):
                t["state"] = STOPPED
        if mbx["stimReq"] != t["l_stim"]:
            t["l_stim"] = mbx["stimReq"]
            if t["state"] not in (RUNNING, FAULT):
                t["stim"] = mbx["stimValue"]
        if mbx["muxReq"] != t["l_mux"]:
            t["l_mux"] = mbx["muxReq"]
            if t["state"] not in (RUNNING, FAULT):
                t["mux_target"] = mbx["muxValue"]
        if mbx["startReq"] != t["l_start"]:
            t["l_start"] = mbx["startReq"]
            if t["state"] not in (RUNNING, FAULT) and not go_safe:
                t.update(steps=mbx["startSteps"], repeats=mbx["startRepeats"],
                         pass_len=mbx["startPassLen"], idx=0, elapsed=0, pass_no=0, rep_done=0,
                         run_id=inc(t["run_id"]), state=RUNNING, imax=0, imin=0xFFFFFFFF,
                         overruns=0, pass_ns=now)
                log.update(runId=t["run_id"], passNo=0, loggedSteps=0)
        if t["state"] == RUNNING and not go_safe:
            if t["idx"] >= t["steps"] and t["elapsed"] >= t["pass_len"]:
                t["rep_done"] = inc(t["rep_done"])
                if t["repeats"] == 0 or t["rep_done"] < t["repeats"]:
                    t.update(idx=0, elapsed=0, pass_no=t["pass_no"] + 1, pass_ns=now)
                    log.update(passNo=t["pass_no"], loggedSteps=0)
                else:
                    t["state"] = DONE
                    go_safe = go_safe or cfg["endToSafe"]
            if t["state"] == RUNNING:
                while t["idx"] < t["steps"]:
                    i = t["idx"]
                    if seq["t_ms"][i] > t["elapsed"]:
                        break
                    if not seq["flags"][i] & 1:
                        t["stim"] = seq["stim"][i]
                    m = seq["mux"][i]
                    if m == 255:
                        t["mux_target"] = 0
                    elif 1 <= m <= 8:
                        t["mux_target"] = m
                    log["t_ms"][i] = t["elapsed"]
                    log["t_us"][i] = (now - t["pass_ns"]) // 1000
                    log["inputs"][i] = self.inputs
                    t["idx"] = i + 1
                    log["loggedSteps"] = t["idx"]
                t["elapsed"] += tick
        if cmd["heartbeat"] != t["l_hb"]:
            t["l_hb"], t["hb_age"] = cmd["heartbeat"], 0
        elif t["hb_age"] < 4_000_000_000:
            t["hb_age"] += tick
        active = t["state"] == RUNNING or t["stim"] != cfg["safeStim"] or t["mux_target"] != 0
        wd = cfg["watchdog_ms"]
        if wd > 0 and t["hb_age"] >= wd and t["state"] != FAULT and active:
            if t["state"] == RUNNING and cfg["wdLetSequenceFinish"]:
                t["wd_pending"] = True
            else:
                go_safe, t["state"], t["fault"] = True, FAULT, 1
        if t["wd_pending"] and t["state"] != RUNNING:
            t["wd_pending"] = False
            if t["hb_age"] >= wd:
                go_safe, t["state"], t["fault"] = True, FAULT, 1
        if go_safe:
            t["stim"], t["mux_target"] = cfg["safeStim"], 0
        mt = t["mux_target"]
        settle = cfg["muxSettleDefault_ms"]
        if 1 <= mt <= 8 and cfg["muxSettle_ms"][mt - 1] > 0:
            settle = cfg["muxSettle_ms"][mt - 1]
        relays, ch, ready = self.mux(mt, tick, cfg["muxBreak_ms"], settle)
        mask = cfg["stimEnableMask"]
        stim_out = (t["stim"] & mask) | (cfg["safeStim"] & ~mask & 0xFF)
        stat.update(state=t["state"], faultCode=t["fault"], stepIndex=t["idx"],
                    repeatDone=t["rep_done"], runId=t["run_id"], stimOut=stim_out, muxOut=relays,
                    muxChannel=ch, muxReady=ready, inputs=self.inputs, elapsed_ms=t["elapsed"],
                    heartbeatAge_ms=t["hb_age"], tickCount=t["ticks"], intervalMax_us=t["imax"],
                    intervalMin_us=t["imin"], overruns=t["overruns"])


async def serve(endpoint="opc.tcp://0.0.0.0:4840/", verbose=True):
    server = Server()
    await server.init()
    server.set_endpoint(endpoint)
    server.set_server_name("MCP sequencer simulator")
    ns = await server.register_namespace("urn:mcp-sequencer-sim")
    plc = await server.nodes.objects.add_object(ns, "PLC_1")
    dbs = await plc.add_object(ns, "DataBlocksGlobal")
    nodes = {}
    sim = Plc()
    for gname, members in LAYOUT.items():
        obj = await dbs.add_object(ns, gname)
        for m, (val, vt) in members.items():
            var = await obj.add_variable(ns, m, ua.Variant(val, vt))
            if gname in WRITABLE:
                await var.set_writable()
            nodes[(gname, m)] = (var, vt)

    async with server:
        if verbose:
            print("simulator on", endpoint, flush=True)
        last_main, loop = 0.0, 0
        arrays = ("t_ms", "stim", "mux", "flags", "muxSettle_ms", "t_us", "inputs")
        while True:
            loop += 1
            # pull PC writes; big arrays every 10th loop and never while a sequence runs
            # (the real PLC has the same rule: do not write the table while RUNNING)
            for (g, m), (var, _) in nodes.items():
                if g not in WRITABLE:
                    continue
                if m in arrays and (loop % 10 or sim.t["state"] == RUNNING) and m != "muxSettle_ms":
                    continue
                v = await var.read_value()
                sim.g[g][m] = list(v) if isinstance(v, (list, tuple)) else v
            sim.tick()
            if time.monotonic() - last_main > 0.004:
                # make sure main() validates the latest table
                if sim.g["McpCommand"]["cmdSeq"] != sim.main_last_seq:
                    for m in ("t_ms", "stim", "mux", "flags"):
                        if sim.t["state"] != RUNNING:
                            sim.g["McpSeq"][m] = list(await nodes[("McpSeq", m)][0].read_value())
                sim.main()
                last_main = time.monotonic()
            for (g, m), (var, vt) in nodes.items():
                if g == "McpStat" or (g == "McpLog" and (m not in arrays or loop % 20 == 0)):
                    await server.write_attribute_value(var.nodeid, ua.DataValue(ua.Variant(sim.g[g][m], vt)))
            await asyncio.sleep(0.0005)


if __name__ == "__main__":
    asyncio.run(serve(sys.argv[1] if len(sys.argv) > 1 else "opc.tcp://0.0.0.0:4840/"))
