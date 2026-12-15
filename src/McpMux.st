// =============================================================================
//  McpMux.st - one-hot relay mux with break-before-make, stepped once per tick
// =============================================================================
FUNCTION_BLOCK McpMux
    VAR_INPUT
        target : USINT;      // 0 = all open, 1..8 = channel (other values = all open)
        tick_ms : UDINT;
        break_ms : UINT;
        settle_ms : UINT;
    END_VAR
    VAR_OUTPUT
        relays : BYTE;       // one-hot pattern, bit0 = channel 1
        channel : USINT;     // channel being switched to / closed
        ready : BOOL;        // relays stable on 'channel'
    END_VAR
    VAR
        _goal : USINT;
        _phase : INT;        // 0 stable, 1 break, 2 settle
        _timer : UDINT;
    END_VAR
    VAR_TEMP
        tgt : USINT;
    END_VAR

    tgt := target;
    IF tgt > USINT#8 THEN
        tgt := USINT#0;
    END_IF;

    // New target: open everything at once (break), then time the gap.
    IF tgt <> _goal THEN
        _goal := tgt;
        _phase := 1;
        IF relays = BYTE#16#00 THEN
            _timer := TO_UDINT(break_ms);     // already open: no break wait needed
        ELSE
            relays := BYTE#16#00;
            _timer := UDINT#0;
        END_IF;
    END_IF;

    CASE _phase OF
        1:  // BREAK: all relays open
            relays := BYTE#16#00;
            IF _timer >= TO_UDINT(break_ms) THEN
                _timer := UDINT#0;
                IF _goal = USINT#0 THEN
                    _phase := 0;
                ELSE
                    relays := SHL(IN := BYTE#16#01, N := _goal - USINT#1);   // MAKE
                    _phase := 2;
                END_IF;
            ELSE
                _timer := _timer + tick_ms;
            END_IF;
        2:  // SETTLE: wait operate, bounce and signal settle time
            IF _timer + tick_ms >= TO_UDINT(settle_ms) THEN
                _phase := 0;
            ELSE
                _timer := _timer + tick_ms;
            END_IF;
    END_CASE;

    channel := _goal;
    ready := (_phase = 0);
END_FUNCTION_BLOCK
