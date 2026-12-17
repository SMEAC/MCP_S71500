# Set up a new PC and load the new CPU

For the CPU 6ES7 516-3AN02-0AB0 (FW V2.9) on X1 at 10.168.152.138. Steps 1 to 3 were tested from a clean clone on 2026-12-17. The load in step 5 has not been tested on this CPU.

Passwords and the certificate are never stored in git. Choose new ones on the new PC, and keep them safe.

## 1. Install the tools

- SIMATIC AX (AX Code with apax), then sign in with `apax login`.
- Git for Windows. The certificate script uses the openssl that comes with it.
- Siemens communication driver: TIA Portal normally brings it. Without any other Siemens software, run `apax pc-identifier install` as administrator after step 2.

## 2. Get the project

```powershell
git clone -b claude/cpu-certificate https://github.com/SMEAC/MCP_S71500 C:\dev\MCP_S71500
cd C:\dev\MCP_S71500
apax install
```

If `apax install` stops with `EBUSY`, close AX Code and run it again.

## 3. Build the program

```powershell
apax build
```

Expected: `Compile finished with 0 error(s)`, twice.

## 4. Passwords, certificate and hardware compile

Run these one at a time. Each one asks for its password.

```powershell
apax hwc setup-secure-communication --input hwc --module-name PLC_1
powershell -ExecutionPolicy Bypass -File scripts\setup-certificate.ps1
apax hwc set-accessprotection-password --input hwc --module-name PLC_1 --level FullAccess
apax hw_compile
```

- The first sets the **master password**: 8 to 120 characters, with a number, a lowercase and an uppercase letter.
- The second creates the certificate for 10.168.152.138. It asks for a **passphrase**, then for the same one again at each import.
- The third sets the **Full access password**, which later downloads need.
- The last should end with `Compile succeeded`.

## 5. Load the hardware configuration

This stops the CPU and overwrites what is on it. Disconnect anything on the DQ module that must not switch.

1. The PC needs an address such as 10.168.152.140, mask 255.255.255.0. Check `ping 10.168.152.138`.
2. In Control Panel, **Set PG/PC Interface**: access point `S7ONLINE`, with the Ethernet adapter that goes to the PLC (entry ending in `TCPIP.Auto.1`).
3. Read the CPU's details. This changes nothing. The article number should be 6ES7 516-3AN02-0AB0 and the firmware V2.9:

```powershell
apax plc-info inspect -t 10.168.152.138
```

4. Load. It asks for the master password. The last option accepts Siemens' security disclaimer, so read that first (`apax sld --show-security-disclaimer`):

```powershell
cmd /c 'apax hwld load --input hwbin/PLC_1 --target 10.168.152.138 --master-password "" --accept-security-disclaimer'
```

If it reports `Incompatible target`, the CPU does not accept the 3AN01 configuration. Use [tia-hardware-setup.md](tia-hardware-setup.md) instead, with 6ES7 516-3AN02-0AB0, V2.9, and skip section 4 there.
