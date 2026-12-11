# Device Configurator

Run `blueprint run example -- device-configurator` from the repository root
on Windows. The app discovers COM ports and matching HID collections on
startup. It defaults to Virtual Echo Device. Applying settings or sending
a command in that mode leaves the physical ports alone.

## Try a session without hardware

1. Leave Virtual Echo Device on. Pick 9600 baud, change the parity and
   toggle DTR or RTS. Click **Apply & connect**.
2. Send `PING`. The console should show a TX row followed by an RX row
   with `50 49 4E 47`. Switch to Hex and send `00 FF 41`. The ASCII
   preview renders both nonprinting bytes as dots.
3. Enter `01 FF 03` in the HID feature field and click **Set feature**.
   Leave just `01` in the field and click **Get feature**. The virtual
   device remembers one report until you disconnect or reapply settings.

The console keeps 256 rows with previews of the first 32 bytes. Click a
row to review it above the table. **Send** writes one command and reads
one reply. **Read** takes another chunk or report. **Listen** repeats
reads on a physical connection. Turn it off to send again once the current
read completes. A timeout leaves the connection open.

## Connect hardware

Disconnect before switching targets. Select a port in Devices. Check the
port number and framing before clicking **Apply & connect**. The app opens
the port exclusively and sets the control lines. Opening can reset some
boards. With RTS/CTS, the driver controls RTS. Use loopback hardware for
a repeat of the ASCII and hex checks. Unplug it during **Listen** to
check the disconnect banner and sidebar. Plug it back in to see the
arrival badge.

The HID grant in `src/main.roc` matches vendor `1209`, product `0001`,
usage page `FF00` in hexadecimal. Replace these IDs with those of your
own collection before building. For a fixed serial endpoint, narrow
`AnyPort` to `Named(["COM7"])`. All dependencies share these grants.
A saved HID path still has to match the grant. Only send reports defined
by the device protocol. Include the report ID (zero for unnumbered
reports) and all padding required by the device.

## Automated checks

Run `roc ../../cli/windows.roc -- test --target x64mingw` here. The specs
use transcripts under `tests/fixtures` for devices, reports, timeouts and
hotplug events. They exercise a denied product ID through a saved path.
No spec sends data to hardware. The roc-star target under `tests/star`
checks hex round trips, malformed input, ASCII previews and USB IDs.
