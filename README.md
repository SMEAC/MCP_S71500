# MCP sequencer for S7-1500 with SIMATIC AX

This is the AX version of the demonstrator program: 8 stimulus outputs played back from a table at 1 ms resolution, an 8-channel one-relay-per-channel mux with break-before-make, a heartbeat watchdog and a safe state. The PC (MCP server) talks to it over **OPC UA**.

> **Status.** `apax build` passes with 0 errors for targets `1500` and `llvm` (stc 11.7, catalog 2510). `apax hw_compile` passes too, after the one-time security setup in step 3. Nothing has been loaded to a PLC yet; the 1516F-3 refused the hardware configuration (see below). The PC client was tested end to end against `pc/sim_plc.py`, a Python port of the PLC logic, not against this compiled program.

## CPU support: read this first

| Item | Status in AX |
|---|---|
| Current CPU: **CPU 1516-3 PN/DP** (6ES7 516-3AN02-0AB0) | **Not listed in AX, but probably usable as a 3AN01.** Siemens' [data sheet](https://support.industry.siemens.com/teddatasheet/?format=pdf&mlfbs=6ES7516-3AN02-0AB0&language=en&caller=SIOS) says older TIA versions configure it as 6ES7 516-3AN01-0AB0. Needs FW V2.9. Not confirmed with `hw_load` yet. Fallback: hardware from TIA Portal V17 or newer, program from AX |
| Previous CPU: **CPU 1516F-3 PN/DP** (6ES7 516-3FN01-0AB0), FW V2.9 | **Not in the AX catalog**, and it refuses `hw_load` |
| Configured type: **CPU 1516-3 PN/DP** (6ES7 516-3AN01-0AB0), FW V2.9 | Supported. `hwc/plc.hwl.yml` uses this one |
| DI 32x24VDC HF (6ES7 521-1BL00-0AB0) V2.1/V2.2 | Supported |
| DQ 32x24VDC/0.5A HF (6ES7 522-1BL01-0AB0) V1.0/V1.1 | Supported |

**Tested on 2026-12-16:** `apax hw_load` refuses the 1516F-3: `Incompatible target ... 6ES7 516-3FN01-0AB0: load data is configured for 6ES7 516-3AN01-0AB0`. It also leaves the CPU in STOP. So `hw_load` only works with a standard CPU. The options for the F-CPU were:

1. **Hardware configuration from TIA Portal, program from AX.** Siemens documents this route. The AX software loader (`sld`) supports S7-1500 F-CPUs from FW V2.9 only with **F-activation disabled**, so no safety program can run on the CPU. In TIA Portal, configure the real CPU (V2.9) with DI32 in slot 2 and DQ32 in slot 3, the addresses and process image partition (PIP 1) from `hwc/plc.hwl.yml`, the OPC UA server with its standard SIMATIC server interface, and the IP addresses. Leave out all code blocks. Then run `apax sw_load`. Not tested yet. Exact settings: [docs/tia-hardware-setup.md](docs/tia-hardware-setup.md).
2. **A standard CPU 1516-3 PN/DP** (6ES7 516-3AN01-0AB0, V2.9). Then `hwc/plc.hwl.yml` can be used as it is.
3. **TIA Portal for everything**, using an SCL version of the program. This is the route to take if the CPU needs a safety program.

## Project layout

```
plc-ax/
  apax.yml                 project, dependencies and scripts
  hwc/plc.hwl.yml          hardware: CPU, DI32 (slot 2), DQ32 (slot 3), OPC UA server, IPs
  src/configuration.st     tasks, OPC UA globals, I/O addresses
  src/Types.st             interface types (config, command, status, table, log)
  src/McpMux.st            break-before-make relay FB
  src/McpTick.st           1 ms task: playback, mux, watchdog, outputs
  src/McpMain.st           program cycle: command handshake, table validation
  pc/mcp_opcua.py          OPC UA client for the MCP server (asyncua)
  pc/sim_plc.py            OPC UA PLC simulator for developing without hardware
```

## How it maps to the hardware

| Signal | Address | Notes |
|---|---|---|
| Stimulus lines 0..7 | QB0 (DQ32 byte 0) | `McpQStim` |
| Mux relays ch 1..8 | QB1 (DQ32 byte 1) | `McpQMux`, one-hot, bit 0 = channel 1 |
| Spare outputs | QB2..QB3 | static, from `McpCfg.spareOutputs` |
| Digital inputs | IB0..IB3 (DI32) | shown live in `McpStat.inputs`, and logged per step in `McpLog.inputs` |

Both modules are in **process image partition 1**, which the 1 ms task `McpTickTask` updates. The task reads fresh inputs when it starts, and its outputs take effect when it ends, every millisecond. This replaces the `:P` peripheral writes of the TIA version.

## What changed from the TIA version

* **OPC UA instead of python-snap7.** AX has no non-optimized data blocks, and its hardware config only offers the OPC UA server, web server and syslog services. The interface variables carry `{S7.extern}` and `{OpcUa.accesslevel}` pragmas.
* **The sequence table is four parallel arrays** (`t_ms`, `stim`, `mux`, `flags`), so each one is a single OPC UA write.
* **The run log also records the DI32 inputs** at each step, so a sequence can check how the board under test responded.
* **Timing figures use `GetSystemDateTime`** (package `@ax/simatic-clocks`) instead of RUNTIME. They are diagnostics only; playback timing does not depend on them.
* The commands, error codes, checksum and state machine are unchanged.

## Step by step

### 0. Prerequisites

* SIMATIC AX with apax and AxCode ([3-month trial, then a yearly subscription](https://www.siemens.com/en-gb/products/simatic-ax/logic-control-engineering/)).
* An **OPC UA runtime licence "Medium"** for a CPU 1516 ([AX licensing note](https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/hw-docs/4.2.0/the-simatic-ax-hardware-declaration-language/configuration-of-plc-services/opc-ua-server-service/licensing-information)). `OpcUaPurchasedLicense: 2` in the hwl file declares it.
* The PC on the same network as X1 (PLC 10.168.152.138, PC for example 10.168.152.140, mask 255.255.255.0). Connect it with a direct cable: OPC UA "NoSecurity" must not be used on a shared network.

Starting on a new PC? Follow [docs/new-pc-setup.md](docs/new-pc-setup.md).

### 1. Install and check the catalog

```
cd plc-ax
apax install
apax hw_catalog          # writes hwc/hw_catalog.txt; check your CPU and modules are listed
```

### 2. Reconcile the hardware file with your AX version

```
apax hw_template_cpu     # generates the full CPU template for 6ES7 516-3AN01-0AB0 V2.9
apax hw_template_di
apax hw_template_dq
```

Compare the generated templates with `hwc/plc.hwl.yml`. Take the exact key names from the templates, especially the OPC UA parameters, the guest/anonymous access option, and the DQ module's "reaction to CPU STOP / substitute value". Set the X1 subnet mask, which I assumed to be /24.

### 3. Compile and load the hardware

```
apax hw_compile
apax hw_load
```

Before the first `hw_compile`, set a master password, a CPU certificate and a Full access password once. The compiler asks for this on V2.9 too, at every access level:

```
apax hwc setup-secure-communication --input hwc --module-name PLC_1
powershell -ExecutionPolicy Bypass -File scripts/setup-certificate.ps1
apax hwc set-accessprotection-password --input hwc --module-name PLC_1 --level FullAccess
```

The first command prompts for the master password: 8 to 120 characters, with a number, a lowercase and an uppercase letter. The script creates a self-signed certificate, asks for a passphrase, and imports it for TLS and OPC UA. The results go to `hwc/hwc.gen/` and `certificate/`, which git ignores, so repeat all three on every new clone. `AccessProtection` in the hwl file is `NoAccess`, the catalog template's default. That level requires the Full access password set by the last command, which is also needed to download.

### 4. Build and load the program

```
apax build
apax sw_load
```

### 5. First test from the PC

```python
from mcp_opcua import Rig, Step, MUX_OPEN

rig = Rig("opc.tcp://10.168.152.138:4840")      # add user=..., password=... if guest access is off
print(rig.status())                          # stateName IDLE, tickCount rising ~1000/s
rig.command(0)                               # handshake test

rig.set_stim(0b0000_0101)                    # Q0.0 and Q0.2 on
rig.select_mux(3)                            # break-before-make to channel 3, waits for muxReady
rig.heartbeat()                              # ~1/s while outputs are active, or the watchdog trips after 2 s

steps = [Step(0, 0x01, mux=1), Step(50, 0x03), Step(60, None, mux=MUX_OPEN), Step(80, 0x00)]
cs = rig.load_sequence(steps, pass_length_ms=100)
rig.run(repeats=10, expected_cs=cs)
rig.wait_done()                              # sends heartbeats while it waits
print(rig.run_log())                         # [(planned ms, measured us, DI32), ...]
rig.stop()
```

Without the PLC: run `python pc/sim_plc.py` and connect to `opc.tcp://127.0.0.1:4840`.

## OPC UA interface

The client finds the nodes by browse name, so it works whatever NodeIds AX assigns. All five globals are defined in `src/configuration.st`.

| Global | Access | Members (ST type) |
|---|---|---|
| `McpCfg` | read/write, idle only | watchdog_ms UDINT=2000, muxBreak_ms UINT=10, muxSettleDefault_ms UINT=20, muxSettle_ms ARRAY[1..8] OF UINT, safeStim BYTE, stimEnableMask BYTE=16#FF, wdLetSequenceFinish BOOL, endToSafe BOOL, tick_ms UINT=1, spareOutputs WORD |
| `McpCommand` | read/write | heartbeat, cmdSeq (write last), cmdCode, repeats UINT; staticStim BYTE; muxChannel USINT; expectedChecksum DWORD |
| `McpStat` | read | cmdAck, cmdResult INT, errorStep, validatedSteps, tableChecksum, state, faultCode, stepIndex, repeatDone, runId, stimOut, muxOut, muxChannel, muxReady BOOL, inputs DWORD, elapsed_ms, heartbeatAge_ms, tickCount, intervalMax_us, intervalMin_us, overruns |
| `McpSeq` | read/write, not while RUNNING | capacity UINT=2000, stepCount UINT, passLength_ms UDINT, t_ms[0..1999] UDINT, stim[] BYTE, mux[] USINT (0 keep, 1..8, 255 open), flags[] BYTE (bit0 = keep stim) |
| `McpLog` | read | runId, loggedSteps, passNo, t_ms[], t_us[], inputs[] DWORD |

| cmdCode | Command | | cmdResult | Meaning |
|---|---|---|---|---|
| 0 | No-op | | 0 | OK |
| 1 | START (validates first) | | −1 | Busy: sequence running |
| 2 | STOP and safe state | | −2 | Fault: send RESET_FAULT |
| 3 | SET_STIM | | −3 | stepCount 0 or > capacity |
| 4 | SELECT_MUX | | −4 | Mux channel > 8 |
| 5 | VALIDATE | | −5 / −6 | Step time order / step mux value (see errorStep) |
| 6 | RESET_FAULT | | −7 / −10 | passLength too short / checksum mismatch |

Checksum: `cs = ROL32(cs,1) XOR t_ms XOR (stim<<24 | mux<<16 | flags<<8)` for each step, then `cs = ROL32(cs,1) XOR passLength_ms`.

## Things to verify on the first build

These are the points I could not confirm from Siemens documentation without an AX installation:

* The `TASK … : CyclicInterrupt := (CycleTime, PhaseOffset, ProcessImagePartition, EventPriority)` syntax. It is taken from the [AX PIP page](https://docs.industrial-operations-x.siemens.cloud/r/en-us/ax/hw-docs/4.2.0/the-simatic-ax-hardware-declaration-language/io-addresses-and-channels/process-image-partitions-pip/using-process-images-in-the-user-program). Check the allowed EventPriority range.
* `AT %QB0` globals next to the I/O file that `hwc compile` generates. If the compiler complains about duplicate addresses, use the generated names instead.
* `GetSystemDateTime` and its conversion to nanoseconds, copied from Siemens' [conveyor library](https://github.com/simatic-ax/conveyor). If it doesn't compile, delete those lines; only the jitter figures depend on it.
* OPC UA array write size. Each table array is written in one call. If the server rejects 2000 elements, lower the capacity or ask me to add chunked writes.

## Timing checks to do once

* Run a table that toggles Q0.0 every 1 ms. Compare a scope trace with `intervalMax_us`, `intervalMin_us` and `overruns`.
* Repeat while the MCP server polls status at its normal rate.
