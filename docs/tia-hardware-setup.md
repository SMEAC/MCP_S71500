# Hardware configuration in TIA Portal V21 for the CPU 1516F-3

> **Only needed for the F-CPU, or as a fallback.** For the standard CPU 6ES7 516-3AN02-0AB0, try `apax hwld load` first. If that CPU refuses the AX configuration, follow these steps with 6ES7 516-3AN02-0AB0, V2.9, and skip section 4.

AX cannot configure this CPU (6ES7 516-3FN01-0AB0), so its hardware configuration comes from TIA Portal. The program still comes from AX. TIA Portal is needed once, and again only if the hardware settings change.

The addresses and IP settings match `hwc/plc.hwl.yml` and `src/configuration.st`. The F-activation steps come from Siemens' *SIMATIC Safety V21.1, Configuring and Programming* manual (section 2.3). The other steps have not been checked in V21, so some names may differ slightly.

## 1. Prepare

1. Connect the TIA Portal PC to the CPU's X1 port. Give its network adapter an address such as 10.168.152.140, mask 255.255.255.0. Every device needs its own address.
2. Disconnect anything on the DQ module that must not switch.

## 2. Back up what is on the CPU

1. Create a new, empty project, for example `Backup_old_PLC`.
2. Choose **Online > Upload device as new station (hardware and software)**, then select the CPU at 10.168.152.138.
3. Save and close it. Do not use this project for the new configuration.

If the upload fails, make sure you no longer need the old program before you go on.

## 3. Create the new project and add the CPU

1. Create a second project, for example `MCP_rig`.
2. Choose **Add new device > Controllers > SIMATIC S7-1500 > CPU > CPU 1516F-3 PN/DP > 6ES7 516-3FN01-0AB0**, and set **Version** to **V2.9**.
3. If a security settings wizard opens:
   - Set a password to protect confidential PLC configuration data, and keep it safe.
   - Leave secure PG/PC and HMI communication at its default.
   - For access, choose a level and set a **Full access** password. `apax sw_load` needs that password.

## 4. Turn off F-activation

Do this before anything else in the project.

1. In the device view, click the CPU. In the **Properties** tab at the bottom, open **Fail-safe**.
2. If the button says **Disable F-activation**, click it and confirm the dialog with **Yes**.
3. If it says **Enable F-activation**, it is already off. Leave it. F-activation is only on by default when a STEP 7 Safety licence is installed.
4. Check the project tree: **Safety Administration**, `FOB_RTG1` and `Main_Safety_RTG1` should be gone.

## 5. Add the modules

Drag them from the hardware catalog. Compare the article number and firmware with the module labels.

| Slot | Module | Article number | Firmware |
|---|---|---|---|
| 2 | DI 32x24VDC HF | 6ES7 521-1BL00-0AB0 | V2.1 or V2.2 |
| 3 | DQ 32x24VDC/0.5A HF | 6ES7 522-1BL01-0AB0 | V1.0 or V1.1 |

If the rack has a load power supply (PM) or other modules, add those in their real slots too.

Then set the **I/O addresses** in each module's properties:

| Module | Start address | Process image | Organization block |
|---|---|---|---|
| DI 32 | Inputs 0 (IB0 to IB3) | **PIP 1** | none |
| DQ 32 | Outputs 0 (QB0 to QB3) | **PIP 1** | none |

On the DQ module, set the reaction to CPU STOP to **Shutdown**, so relays open and stimulus lines go low.

PIP 1 matters: the 1 ms task updates that partition. With "Automatic update" the outputs would not follow the 1 ms timing.

## 6. CPU properties

| Setting | Value |
|---|---|
| PROFINET interface [X1] > Ethernet addresses | 10.168.152.138, mask 255.255.255.0 (the mask is an assumption; check it with your network admin) |
| PROFINET interface [X2] > Ethernet addresses | 192.168.1.1, mask 255.255.255.0 |
| Startup > after POWER ON | Warm restart - RUN |
| Cycle > maximum cycle time | 150 ms |
| Communication load | 20 % |
| OPC UA > Server > General | Activate the OPC UA server, port 4840 |
| OPC UA > Server > server interfaces | Enable the **standard SIMATIC server interface** |
| OPC UA > Server > Security | Allow "No security" only while X1 is a direct cable to the PC |
| OPC UA > user authentication | Guest authentication on, or define a user for the PC client |
| Runtime licenses > OPC UA | The licence you bought. A 1516 needs "Medium" |

Do not write any program blocks. The empty Main [OB1] can stay.

## 7. Compile and download

1. Right-click the CPU > **Compile > Hardware (rebuild all)**. It should finish without errors.
2. Right-click the CPU > **Download to device > Hardware configuration**. Select the Ethernet adapter connected to X1, search, and pick the CPU at 10.168.152.138.
3. The CPU goes to STOP for the download. Read the preview before you confirm. If it lists old blocks on the CPU that will be deleted, that is expected.
4. Let the CPU start again. The RUN LED should be green and the ERROR LED off.

If the download stops because of a password for confidential configuration data, the CPU still has the one from its old project. Stop there and note the message.

## 8. Load the program with AX

Port 4840 should now be reachable. Then run `apax build` and `apax sw_load`.
