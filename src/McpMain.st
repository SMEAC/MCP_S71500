// =============================================================================
//  McpMain.st - runs in the ProgramCycle task (like OB1).
//  Command handshake with the PC and validation of the sequence table.
//  Hands requests to the 1 ms task through McpMbx (value first, then counter).
// =============================================================================
PROGRAM McpMain
    VAR_EXTERNAL
        McpCfg : McpConfig;
        McpCommand : McpCmd;
        McpStat : McpStatus;
        McpSeq : McpSeqTable;
        McpMbx : McpMailbox;
    END_VAR
    VAR_EXTERNAL CONSTANT
        MCP_CAPACITY : UINT;
    END_VAR
    VAR CONSTANT
        CMD_NOP : UINT := UINT#0;
        CMD_START : UINT := UINT#1;
        CMD_STOP : UINT := UINT#2;
        CMD_SET_STIM : UINT := UINT#3;
        CMD_SELECT_MUX : UINT := UINT#4;
        CMD_VALIDATE : UINT := UINT#5;
        CMD_RESET_FAULT : UINT := UINT#6;
        ST_RUNNING : UINT := UINT#1;
        ST_FAULT : UINT := UINT#4;
        E_OK : INT := INT#0;
        E_BUSY : INT := INT#-1;
        E_FAULT : INT := INT#-2;
        E_STEPCOUNT : INT := INT#-3;
        E_MUXARG : INT := INT#-4;
        E_TIME_ORDER : INT := INT#-5;
        E_STEP_MUX : INT := INT#-6;
        E_PASSLEN : INT := INT#-7;
        E_CHECKSUM : INT := INT#-10;
        E_UNKNOWN : INT := INT#-99;
    END_VAR
    VAR
        _lastSeq : UINT;
    END_VAR
    VAR_TEMP
        code : UINT;
        result : INT;
        n : UINT;
        i : UINT;
        cs : DWORD;
        tPrev : UDINT;
        passLen : UDINT;
        m : USINT;
        tick : UDINT;
        stepWord : DWORD;
    END_VAR

    IF McpCommand.cmdSeq = _lastSeq THEN
        RETURN;
    END_IF;
    _lastSeq := McpCommand.cmdSeq;
    code := McpCommand.cmdCode;
    result := E_OK;
    passLen := UDINT#0;
    n := UINT#0;

    tick := TO_UDINT(McpCfg.tick_ms);
    IF tick = UDINT#0 THEN
        tick := UDINT#1;
    END_IF;

    // ---------- validate the table (START and VALIDATE) ----------
    IF code = CMD_START OR code = CMD_VALIDATE THEN
        n := McpSeq.stepCount;
        cs := DWORD#16#00000000;
        McpStat.errorStep := UINT#0;
        IF n = UINT#0 OR n > MCP_CAPACITY THEN
            result := E_STEPCOUNT;
        ELSE
            tPrev := UDINT#0;
            FOR i := UINT#0 TO n - UINT#1 DO
                IF McpSeq.t_ms[i] < tPrev THEN
                    result := E_TIME_ORDER;
                END_IF;
                m := McpSeq.mux[i];
                IF m > USINT#8 AND m <> USINT#255 THEN
                    result := E_STEP_MUX;
                END_IF;
                IF result <> E_OK THEN
                    McpStat.errorStep := i;
                    EXIT;
                END_IF;
                tPrev := McpSeq.t_ms[i];
                // cs = ROL(cs,1) XOR t_ms XOR (stim<<24 | mux<<16 | flags<<8)
                stepWord := SHL(TO_DWORD(McpSeq.stim[i]), UINT#24)
                            OR SHL(TO_DWORD(TO_BYTE(m)), UINT#16)
                            OR SHL(TO_DWORD(McpSeq.flags[i]), UINT#8);
                cs := ROL(cs, UINT#1) XOR TO_DWORD(tPrev) XOR stepWord;
            END_FOR;
            IF result = E_OK THEN
                passLen := McpSeq.passLength_ms;
                IF passLen = UDINT#0 THEN
                    passLen := tPrev + tick;
                ELSIF passLen <= tPrev THEN
                    result := E_PASSLEN;
                END_IF;
                cs := ROL(cs, UINT#1) XOR TO_DWORD(McpSeq.passLength_ms);
            END_IF;
            IF result = E_OK AND McpCommand.expectedChecksum <> DWORD#16#00000000
               AND McpCommand.expectedChecksum <> cs THEN
                result := E_CHECKSUM;
            END_IF;
        END_IF;
        McpStat.tableChecksum := cs;
        McpStat.validatedSteps := n;
    END_IF;

    // ---------- execute ----------
    CASE code OF
        UINT#0:  // NOP (handshake test)
            result := E_OK;
        UINT#1:  // START
            IF McpStat.state = ST_RUNNING THEN
                result := E_BUSY;
            ELSIF McpStat.state = ST_FAULT THEN
                result := E_FAULT;
            ELSIF result = E_OK THEN
                McpMbx.startSteps := n;
                McpMbx.startRepeats := McpCommand.repeats;
                McpMbx.startPassLen := passLen;
                McpMbx.startReq := McpInc(McpMbx.startReq);
            END_IF;
        UINT#2:  // STOP / SAFE STATE (always accepted)
            McpMbx.stopReq := McpInc(McpMbx.stopReq);
        UINT#3:  // SET_STIM (static pattern, only when no sequence runs)
            IF McpStat.state = ST_RUNNING THEN
                result := E_BUSY;
            ELSIF McpStat.state = ST_FAULT THEN
                result := E_FAULT;
            ELSE
                McpMbx.stimValue := McpCommand.staticStim;
                McpMbx.stimReq := McpInc(McpMbx.stimReq);
            END_IF;
        UINT#4:  // SELECT_MUX (0 = all open)
            IF McpStat.state = ST_RUNNING THEN
                result := E_BUSY;
            ELSIF McpStat.state = ST_FAULT THEN
                result := E_FAULT;
            ELSIF McpCommand.muxChannel > USINT#8 THEN
                result := E_MUXARG;
            ELSE
                McpMbx.muxValue := McpCommand.muxChannel;
                McpMbx.muxReq := McpInc(McpMbx.muxReq);
            END_IF;
        UINT#5:  // VALIDATE: result already set by the validation above
            result := result;
        UINT#6:  // RESET_FAULT
            McpMbx.resetReq := McpInc(McpMbx.resetReq);
    ELSE
        result := E_UNKNOWN;
    END_CASE;

    McpStat.cmdResult := result;
    McpStat.cmdAck := _lastSeq;      // last: the PC reads cmdResult once cmdAck matches
END_PROGRAM
