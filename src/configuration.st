// =============================================================================
//  configuration.st - tasks, programs, global interface variables and I/O
//
//  Hardware (hwc/plc.hwl.yml):
//    slot 2  DI 32x24VDC HF          inputs  IB0..IB3   PIP 1
//    slot 3  DQ 32x24VDC/0.5A HF     outputs QB0..QB3   PIP 1
//      QB0 = 8 stimulus outputs, QB1 = 8 mux relays, QB2..QB3 = spare
//
//  PIP 1 is updated by McpTickTask, so the 1 ms task reads fresh inputs at its
//  start and its outputs become effective when it ends.
// =============================================================================
USING Siemens.Simatic.Tasks;

CONFIGURATION McpConfiguration
    // Program cycle (OB1-like): command handshake and table validation
    TASK Main(Priority := 1);
    PROGRAM P_Main WITH Main : McpMain;

    // 1 ms cyclic interrupt with process image partition 1 (OB30-like)
    TASK McpTickTask : CyclicInterrupt := (
        CycleTime := T#1ms,
        PhaseOffset := T#0ms,
        ProcessImagePartition := UINT#1,
        EventPriority := USINT#20
    );
    PROGRAM P_Tick WITH McpTickTask : McpTick;

    VAR_GLOBAL
        // ---- interface to the MCP server (OPC UA) ----
        {S7.extern=ReadWrite}
        {OpcUa.accesslevel=ReadWrite}
        McpCfg : McpConfig;

        {S7.extern=ReadWrite}
        {OpcUa.accesslevel=ReadWrite}
        McpCommand : McpCmd;

        {S7.extern=Read}
        {OpcUa.accesslevel=Read}
        McpStat : McpStatus;

        {S7.extern=ReadWrite}
        {OpcUa.accesslevel=ReadWrite}
        McpSeq : McpSeqTable;

        {S7.extern=Read}
        {OpcUa.accesslevel=Read}
        McpLog : McpRunLog;

        // ---- internal ----
        McpMbx : McpMailbox;

        // ---- I/O, must match hwc/plc.hwl.yml ----
        McpQStim AT %QB0 : BYTE;      // DQ32 byte 0: stimulus lines
        McpQMux AT %QB1 : BYTE;       // DQ32 byte 1: mux relays (one-hot)
        McpQSpare0 AT %QB2 : BYTE;    // DQ32 byte 2: spare (McpCfg.spareOutputs low byte)
        McpQSpare1 AT %QB3 : BYTE;    // DQ32 byte 3: spare (McpCfg.spareOutputs high byte)
        McpIDI0 AT %IB0 : BYTE;       // DI32 bytes 0..3
        McpIDI1 AT %IB1 : BYTE;
        McpIDI2 AT %IB2 : BYTE;
        McpIDI3 AT %IB3 : BYTE;
    END_VAR

    VAR_GLOBAL CONSTANT
        /// Number of step slots; must match the array bounds in Types.st
        MCP_CAPACITY : UINT := UINT#2000;
    END_VAR
END_CONFIGURATION
