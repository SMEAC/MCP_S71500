// =============================================================================
//  McpTick.st - runs every 1 ms in the cyclic-interrupt task "McpTickTask".
//  Plays the sequence table, drives the mux, runs the watchdog and writes the
//  outputs. The DI/DQ modules are in PIP 1, which this task updates, so the
//  outputs written here leave at the end of this task, every tick.
// =============================================================================
USING Siemens.Simatic.Clocks;

PROGRAM McpTick
    VAR_EXTERNAL
        McpCfg : McpConfig;
        McpCommand : McpCmd;
        McpStat : McpStatus;
        McpSeq : McpSeqTable;
        McpLog : McpRunLog;
        McpMbx : McpMailbox;
        // I/O (configuration.st, PIP 1)
        McpQStim : BYTE;
        McpQMux : BYTE;
        McpQSpare0 : BYTE;
        McpQSpare1 : BYTE;
        McpIDI0 : BYTE;
        McpIDI1 : BYTE;
        McpIDI2 : BYTE;
        McpIDI3 : BYTE;
    END_VAR
    VAR CONSTANT
        ST_IDLE : UINT := UINT#0;
        ST_RUNNING : UINT := UINT#1;
        ST_DONE : UINT := UINT#2;
        ST_STOPPED : UINT := UINT#3;
        ST_FAULT : UINT := UINT#4;
        FAULT_WATCHDOG : UINT := UINT#1;
        UDINT_MAX : UDINT := UDINT#4294967295;
    END_VAR
    VAR
        _initDone : BOOL;
        _stim : BYTE;
        _muxTarget : USINT;
        _state : UINT;
        _faultCode : UINT;
        _elapsed : UDINT;
        _passLen : UDINT;
        _passNo : UDINT;
        _stepIdx : UINT;
        _steps : UINT;
        _repeats : UINT;
        _repeatDone : UINT;
        _runId : UINT;
        _lastStartReq : UINT;
        _lastStopReq : UINT;
        _lastStimReq : UINT;
        _lastMuxReq : UINT;
        _lastResetReq : UINT;
        _lastHeartbeat : UINT;
        _hbAge : UDINT;
        _wdPending : BOOL;
        _tickCount : UDINT;
        _lastTickNs : LINT;
        _passStartNs : LINT;
        _intervalMax_us : UDINT;
        _intervalMin_us : UDINT;
        _overruns : UDINT;
        _mux : McpMux;
    END_VAR
    VAR_TEMP
        tick : UDINT;
        nowNs : LINT;
        us : UDINT;
        settle : UINT;
        mask : BYTE;
        stimNow : BYTE;
        goSafe : BOOL;
        outputsActive : BOOL;
        m : USINT;
        di : DWORD;
        ldt : LDATE_AND_TIME;
    END_VAR

    tick := TO_UDINT(McpCfg.tick_ms);
    IF tick = UDINT#0 THEN
        tick := UDINT#1;
    END_IF;
    goSafe := FALSE;

    // Inputs of this tick (DI 32, IB0 = low byte)
    di := TO_DWORD(McpIDI0)
          OR SHL(TO_DWORD(McpIDI1), UINT#8)
          OR SHL(TO_DWORD(McpIDI2), UINT#16)
          OR SHL(TO_DWORD(McpIDI3), UINT#24);

    // Diagnostic clock (system time in ns). Only used for jitter figures and the log.
    GetSystemDateTime(value => ldt);
    nowNs := TO_LINT(TO_LWORD(ldt));

    // ---- 0. First tick after start-up: safe outputs
    IF NOT _initDone THEN
        _initDone := TRUE;
        _stim := McpCfg.safeStim;
        _muxTarget := USINT#0;
        _state := ST_IDLE;
        _intervalMin_us := UDINT_MAX;
        _lastHeartbeat := McpCommand.heartbeat;
    ELSE
        // ---- 1. Tick-to-tick interval (jitter check)
        IF nowNs > _lastTickNs THEN
            us := TO_UDINT((nowNs - _lastTickNs) / LINT#1000);
        ELSE
            us := UDINT#0;
        END_IF;
        IF us > _intervalMax_us THEN
            _intervalMax_us := us;
        END_IF;
        IF us < _intervalMin_us THEN
            _intervalMin_us := us;
        END_IF;
        IF us > tick * UDINT#1500 THEN
            _overruns := _overruns + UDINT#1;
        END_IF;
    END_IF;
    _lastTickNs := nowNs;

    IF _tickCount = UDINT_MAX THEN
        _tickCount := UDINT#0;
    ELSE
        _tickCount := _tickCount + UDINT#1;
    END_IF;

    // ---- 2. Requests from the command handler (McpMain)
    IF McpMbx.resetReq <> _lastResetReq THEN
        _lastResetReq := McpMbx.resetReq;
        IF _state = ST_FAULT THEN
            _state := ST_IDLE;
            _faultCode := UINT#0;
        END_IF;
        _hbAge := UDINT#0;
        _wdPending := FALSE;
    END_IF;

    IF McpMbx.stopReq <> _lastStopReq THEN
        _lastStopReq := McpMbx.stopReq;
        goSafe := TRUE;
        IF _state = ST_RUNNING OR _state = ST_DONE THEN
            _state := ST_STOPPED;
        END_IF;
    END_IF;

    IF McpMbx.stimReq <> _lastStimReq THEN
        _lastStimReq := McpMbx.stimReq;
        IF _state <> ST_RUNNING AND _state <> ST_FAULT THEN
            _stim := McpMbx.stimValue;
        END_IF;
    END_IF;

    IF McpMbx.muxReq <> _lastMuxReq THEN
        _lastMuxReq := McpMbx.muxReq;
        IF _state <> ST_RUNNING AND _state <> ST_FAULT THEN
            _muxTarget := McpMbx.muxValue;
        END_IF;
    END_IF;

    IF McpMbx.startReq <> _lastStartReq THEN
        _lastStartReq := McpMbx.startReq;
        IF _state <> ST_RUNNING AND _state <> ST_FAULT AND NOT goSafe THEN
            _steps := McpMbx.startSteps;
            _repeats := McpMbx.startRepeats;
            _passLen := McpMbx.startPassLen;
            _stepIdx := UINT#0;
            _elapsed := UDINT#0;
            _passNo := UDINT#0;
            _repeatDone := UINT#0;
            _runId := McpInc(_runId);
            _state := ST_RUNNING;
            _intervalMax_us := UDINT#0;
            _intervalMin_us := UDINT_MAX;
            _overruns := UDINT#0;
            _passStartNs := nowNs;
            McpLog.runId := _runId;
            McpLog.passNo := UDINT#0;
            McpLog.loggedSteps := UINT#0;
        END_IF;
    END_IF;

    // ---- 3. Playback
    IF _state = ST_RUNNING AND NOT goSafe THEN
        // end of pass: next pass or finished
        IF _stepIdx >= _steps AND _elapsed >= _passLen THEN
            _repeatDone := McpInc(_repeatDone);
            IF _repeats = UINT#0 OR _repeatDone < _repeats THEN
                _stepIdx := UINT#0;
                _elapsed := UDINT#0;
                _passNo := _passNo + UDINT#1;
                _passStartNs := nowNs;
                McpLog.passNo := _passNo;
                McpLog.loggedSteps := UINT#0;
            ELSE
                _state := ST_DONE;
                IF McpCfg.endToSafe THEN
                    goSafe := TRUE;
                END_IF;
            END_IF;
        END_IF;

        IF _state = ST_RUNNING THEN
            // execute every step that is due in this tick
            WHILE _stepIdx < _steps DO
                IF McpSeq.t_ms[_stepIdx] > _elapsed THEN
                    EXIT;    // next step not due yet
                END_IF;
                IF (McpSeq.flags[_stepIdx] AND BYTE#16#01) = BYTE#16#00 THEN
                    _stim := McpSeq.stim[_stepIdx];
                END_IF;
                m := McpSeq.mux[_stepIdx];
                IF m = USINT#255 THEN
                    _muxTarget := USINT#0;
                ELSIF m >= USINT#1 AND m <= USINT#8 THEN
                    _muxTarget := m;
                END_IF;
                McpLog.t_ms[_stepIdx] := _elapsed;
                IF nowNs > _passStartNs THEN
                    McpLog.t_us[_stepIdx] := TO_UDINT((nowNs - _passStartNs) / LINT#1000);
                ELSE
                    McpLog.t_us[_stepIdx] := UDINT#0;
                END_IF;
                McpLog.inputs[_stepIdx] := di;
                _stepIdx := _stepIdx + UINT#1;
                McpLog.loggedSteps := _stepIdx;
            END_WHILE;
            _elapsed := _elapsed + tick;
        END_IF;
    END_IF;

    // ---- 4. Communication watchdog
    IF McpCommand.heartbeat <> _lastHeartbeat THEN
        _lastHeartbeat := McpCommand.heartbeat;
        _hbAge := UDINT#0;
    ELSIF _hbAge < UDINT#4000000000 THEN
        _hbAge := _hbAge + tick;
    END_IF;

    outputsActive := (_state = ST_RUNNING)
                     OR (_stim <> McpCfg.safeStim)
                     OR (_muxTarget <> USINT#0);

    IF McpCfg.watchdog_ms > UDINT#0 AND _hbAge >= McpCfg.watchdog_ms
       AND _state <> ST_FAULT AND outputsActive THEN
        IF _state = ST_RUNNING AND McpCfg.wdLetSequenceFinish THEN
            _wdPending := TRUE;
        ELSE
            goSafe := TRUE;
            _state := ST_FAULT;
            _faultCode := FAULT_WATCHDOG;
        END_IF;
    END_IF;
    IF _wdPending AND _state <> ST_RUNNING THEN
        _wdPending := FALSE;
        IF _hbAge >= McpCfg.watchdog_ms THEN
            goSafe := TRUE;
            _state := ST_FAULT;
            _faultCode := FAULT_WATCHDOG;
        END_IF;
    END_IF;

    // ---- 5. Safe state
    IF goSafe THEN
        _stim := McpCfg.safeStim;
        _muxTarget := USINT#0;
    END_IF;

    // ---- 6. Mux, timed in ticks
    settle := McpCfg.muxSettleDefault_ms;
    IF _muxTarget >= USINT#1 AND _muxTarget <= USINT#8 THEN
        IF McpCfg.muxSettle_ms[_muxTarget] > UINT#0 THEN
            settle := McpCfg.muxSettle_ms[_muxTarget];
        END_IF;
    END_IF;
    _mux(target := _muxTarget,
         tick_ms := tick,
         break_ms := McpCfg.muxBreak_ms,
         settle_ms := settle);

    // ---- 7. Outputs (PIP 1: leave at the end of this task)
    mask := McpCfg.stimEnableMask;
    stimNow := (_stim AND mask) OR (McpCfg.safeStim AND NOT mask);
    McpQStim := stimNow;
    McpQMux := _mux.relays;
    McpQSpare0 := TO_BYTE(McpCfg.spareOutputs AND WORD#16#00FF);
    McpQSpare1 := TO_BYTE(SHR(McpCfg.spareOutputs, UINT#8));

    // ---- 8. Status for the PC
    McpStat.state := _state;
    McpStat.faultCode := _faultCode;
    McpStat.stepIndex := _stepIdx;
    McpStat.repeatDone := _repeatDone;
    McpStat.runId := _runId;
    McpStat.stimOut := stimNow;
    McpStat.muxOut := _mux.relays;
    McpStat.muxChannel := _mux.channel;
    McpStat.muxReady := _mux.ready;
    McpStat.inputs := di;
    McpStat.elapsed_ms := _elapsed;
    McpStat.heartbeatAge_ms := _hbAge;
    McpStat.tickCount := _tickCount;
    McpStat.intervalMax_us := _intervalMax_us;
    McpStat.intervalMin_us := _intervalMin_us;
    McpStat.overruns := _overruns;
END_PROGRAM
