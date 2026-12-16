# Hardware configuration in TIA Portal for the CPU 1516F-3

AX cannot configure this CPU (6ES7 516-3FN01-0AB0), so its hardware configuration comes from TIA Portal. The program still comes from AX. TIA Portal is needed once, and again only if the hardware settings change.

The addresses and IP settings match `hwc/plc.hwl.yml` and `src/configuration.st`. Menu names can differ slightly between TIA versions. These steps have not been tested on the rig yet.

## 1. Back up what is on the CPU

1. Create a new, empty project and connect the PC to X2 (192.168.1.1).
2. Try **Online > Upload device as new station (hardware and software)**. The CPU holds a TIA V18 project, so use V18 or newer.
3. Save that project separately. Loading the new configuration replaces it on the CPU.

If the upload fails, check that you no longer need the old program before you go on.

## 2. Create the station

1. In another new project, choose **Add new device** and pick CPU 1516F-3 PN/DP, **6ES7 516-3FN01-0AB0, version V2.9**.
2. Add the modules. Compare the article number and firmware with the labels on the modules.

| Slot | Module | Article number | Firmware |
|---|---|---|---|
| 1 | CPU 1516F-3 PN/DP | 6ES7 516-3FN01-0AB0 | V2.9 |
| 2 | DI 32x24VDC HF | 6ES7 521-1BL00-0AB0 | V2.1 or V2.2 |
| 3 | DQ 32x24VDC/0.5A HF | 6ES7 522-1BL01-0AB0 | V1.0 or V1.1 |

Do not add program blocks. An empty Main [OB1] is created with the CPU; delete it if TIA lets you.

## 3. CPU properties

| Setting | Value |
|---|---|
| Fail-safe > F-activation | **Disabled.** The AX loader does not support F-CPUs with it enabled |
| PROFINET interface X1 | 10.168.152.139. The mask 255.255.255.0 is an assumption; check it with your network admin |
| PROFINET interface X2 | 192.168.1.1, mask 255.255.255.0 |
| Startup after POWER ON | Warm restart - RUN |
| Cycle: maximum cycle time | 150 ms |
| Cycle: communication load | 20 % |
| OPC UA > Server | Activate the server, port 4840 |
| OPC UA > Server interfaces | Enable the **standard SIMATIC server interface** |
| OPC UA > Security policies | "No security" only while X2 is a direct cable to the PC |
| OPC UA > Guest authentication | On, or define a user and pass it to the PC client |
| Runtime licences > OPC UA | The licence you bought. A 1516 needs "Medium" |
| Protection & Security | Choose an access level and set a Full access password. `apax sw_load` needs that password |

## 4. Module properties

| Module | Start address | Process image |
|---|---|---|
| DI 32 (slot 2) | Inputs, byte 0 (IB0 to IB3) | **PIP 1**, no organization block |
| DQ 32 (slot 3) | Outputs, byte 0 (QB0 to QB3) | **PIP 1**, no organization block |

On the DQ module, set the reaction to CPU STOP to **Shutdown**, so relays open and stimulus lines go low.

PIP 1 matters: the 1 ms task updates that partition. With "Automatic update" the outputs would not follow the 1 ms timing.

## 5. Load

1. Disconnect anything on the DQ module that must not switch.
2. Compile the station, then download the hardware configuration through X2.
3. The CPU should go to RUN without a red error LED. Port 4840 should then be reachable.
4. Load the program with AX: `apax build`, then `apax sw_load`.
