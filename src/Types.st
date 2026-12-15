// =============================================================================
//  Types.st - data types of the MCP interface (read/written by the PC via OPC UA)
//
//  Table capacity: 2000 steps. To change it, edit every "1999" below and
//  MCP_CAPACITY in configuration.st, and CAPACITY in pc/mcp_opcua.py.
// =============================================================================

TYPE
    /// Parameters. Written by the PC only while no sequence runs.
    {S7.extern=ReadWrite}
    McpConfig : STRUCT
        /// Heartbeat timeout in ms; 0 = watchdog off
        watchdog_ms : UDINT := UDINT#2000;
        /// All relays open for this long before the next one closes
        muxBreak_ms : UINT := UINT#10;
        /// Wait after closing a relay before muxReady = TRUE
        muxSettleDefault_ms : UINT := UINT#20;
        /// Per-channel settle time; 0 = use muxSettleDefault_ms
        muxSettle_ms : ARRAY[1..8] OF UINT;
        /// Stimulus pattern in the safe state
        safeStim : BYTE := BYTE#16#00;
        /// Bits that are 0 here always stay at their safeStim value
        stimEnableMask : BYTE := BYTE#16#FF;
        /// TRUE = a watchdog timeout lets a running sequence finish first
        wdLetSequenceFinish : BOOL := FALSE;
        /// TRUE = go to the safe state when a sequence finishes
        endToSafe : BOOL := FALSE;
        /// Must equal the cycle time of the McpTick task in ms
        tick_ms : UINT := UINT#1;
        /// Static value for the two spare output bytes (QB2 = low byte, QB3 = high byte)
        spareOutputs : WORD := WORD#16#0000;
    END_STRUCT;

    /// Commands. The PC writes the arguments first, then increments cmdSeq.
    {S7.extern=ReadWrite}
    McpCmd : STRUCT
        /// PC increments about once per second while outputs are active
        heartbeat : UINT;
        /// PC increments to issue the command (write it LAST)
        cmdSeq : UINT;
        /// 0 NOP, 1 START, 2 STOP/SAFE, 3 SET_STIM, 4 SELECT_MUX, 5 VALIDATE, 6 RESET_FAULT
        cmdCode : UINT;
        /// START: number of passes, 0 = endless until STOP
        repeats : UINT := UINT#1;
        /// SET_STIM: pattern for the 8 stimulus outputs
        staticStim : BYTE;
        /// SELECT_MUX: 0 = all open, 1..8
        muxChannel : USINT;
        /// START/VALIDATE: 0 = do not check
        expectedChecksum : DWORD;
    END_STRUCT;

    /// Status, written by the PLC only.
    {S7.extern=ReadWrite}
    McpStatus : STRUCT
        cmdAck : UINT;           // = cmdSeq once handled (written last)
        cmdResult : INT;         // 0 OK, < 0 error, see README
        errorStep : UINT;        // step that failed validation
        validatedSteps : UINT;
        tableChecksum : DWORD;
        state : UINT;            // 0 IDLE, 1 RUNNING, 2 DONE, 3 STOPPED, 4 FAULT
        faultCode : UINT;        // 0 none, 1 watchdog
        stepIndex : UINT;        // next step to execute in this pass
        repeatDone : UINT;       // passes completed
        runId : UINT;            // increments on every START
        stimOut : BYTE;          // stimulus byte written this tick
        muxOut : BYTE;           // relay byte written this tick (one-hot)
        muxChannel : USINT;      // channel being selected, 0 = all open
        muxReady : BOOL;         // relays settled on muxChannel
        inputs : DWORD;          // DI 32 snapshot of this tick (IB0 = low byte)
        elapsed_ms : UDINT;      // time in current pass
        heartbeatAge_ms : UDINT;
        tickCount : UDINT;       // free-running tick counter (PLC alive)
        intervalMax_us : UDINT;  // longest tick-to-tick interval since START
        intervalMin_us : UDINT;  // shortest interval since START
        overruns : UDINT;        // intervals > 1.5 ticks since START
    END_STRUCT;

    /// Sequence table as parallel arrays (easy to write via OPC UA).
    /// Step i = (t_ms[i], stim[i], mux[i], flags[i]).
    {S7.extern=ReadWrite}
    McpSeqTable : STRUCT
        capacity : UINT := UINT#2000;            // read-only information
        stepCount : UINT;                        // 1..capacity
        passLength_ms : UDINT;                   // 0 = last step time + 1 tick
        t_ms : ARRAY[0..1999] OF UDINT;          // non-decreasing
        stim : ARRAY[0..1999] OF BYTE;           // bit0 = Q0.0
        mux : ARRAY[0..1999] OF USINT;           // 0 keep, 1..8 select, 255 open all
        flags : ARRAY[0..1999] OF BYTE;          // bit0 = 1: keep stim (mux-only step)
    END_STRUCT;

    /// Achieved timing of the current or last pass, written by the PLC.
    {S7.extern=ReadWrite}
    McpRunLog : STRUCT
        runId : UINT;
        loggedSteps : UINT;
        passNo : UDINT;
        t_ms : ARRAY[0..1999] OF UDINT;          // pass time (ms grid) when executed
        t_us : ARRAY[0..1999] OF UDINT;          // measured µs since pass start
        inputs : ARRAY[0..1999] OF DWORD;        // DI 32 at the moment the step ran
    END_STRUCT;

    /// OB1 -> 1 ms task mailbox (not visible to the PC).
    /// Each request: value(s) first, then the counter is incremented.
    McpMailbox : STRUCT
        startReq : UINT;
        startSteps : UINT;
        startRepeats : UINT;
        startPassLen : UDINT;
        stopReq : UINT;
        stimReq : UINT;
        stimValue : BYTE;
        muxReq : UINT;
        muxValue : USINT;
        resetReq : UINT;
    END_STRUCT;
END_TYPE

/// Increment with explicit wrap at 65535 (no reliance on overflow behaviour)
FUNCTION McpInc : UINT
    VAR_INPUT
        x : UINT;
    END_VAR
    IF x = UINT#65535 THEN
        McpInc := UINT#0;
    ELSE
        McpInc := x + UINT#1;
    END_IF;
END_FUNCTION
