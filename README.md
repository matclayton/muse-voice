# Muse on the Home Assistant Voice Preview Edition

Custom firmware that turns a [Home Assistant Voice Preview Edition](https://www.home-assistant.io/voice-pe/)
(Voice PE) into a [Muse](https://gadgets.muse.ai) voice gadget, built on Meta's
[Muse Gadgets SDK](https://github.com/facebookincubator/muse-gadget-sdk), with:

- **"Hey Muse" wake word**, on the device: starts a live, two-way voice call with
  Muse. Muse answers through the speaker, and you can talk over it (the Voice PE's
  XMOS audio chip cancels the speaker's echo).
- **Centre button**: tap to start or end a call, hold to record a voice note.
- **Mute switch**: cuts the microphone and turns the LED ring steady red.
- **Dial**: speaker volume, shown on the ring.

Not affiliated with Meta, Nabu Casa or Home Assistant. Experimental: it works on
one device (see [Status](#status)), use at your own risk.

> **Flashing this replaces the Voice PE's Home Assistant firmware.** It only
> touches the ESP32-S3; the XMOS audio chip keeps its own firmware. You can go
> back to Home Assistant at any time (see [Going back to Home Assistant](#going-back-to-home-assistant)),
> and backing up the flash first (step 4) lets you restore the exact original.

## How this repo is put together

| Path | What it is |
|---|---|
| `muse-gadget-sdk/` | The SDK as a git submodule, pinned at `5de5b37`. Never committed to directly. |
| `patches/` | Our changes to the SDK, applied in order on top of the pinned commit. |
| `sdkconfig.voice-pe` | Our build settings on top of the SDK's Voice PE board config. |
| `voice-pe.sh` | Builds and flashes: applies the patches, adds your token, runs `idf.py`. |

The patches:

- **0001**: a tap on the centre button starts a call. Upstream bug: the 250 ms
  recorded after you let go counted toward the 300 ms tap limit, so every real tap
  became a voice note.
- **0002**: the "Hey Muse" wake word. While idle, the voice task keeps the
  microphone open and feeds 20 ms chunks to a detector task; a hit starts a call.
  The detector is the SDK's own `components/muse_wakeword` model (ESP-SR WakeNet
  is still selectable for comparison).
- **0003**: the mute switch turns the LED ring steady red.

## What you need

- A Home Assistant Voice Preview Edition and a USB-C **data** cable.
- macOS or Linux, with git and about 5 GB free for ESP-IDF.
- A Muse account with developer mode, and an **SDK token**: gadgets.muse.ai →
  Account → SDK tokens (it starts `mgst_`).
- The Muse app on your phone, for pairing.

## Building and flashing

### 1. Clone, with the SDK

```bash
git clone --recursive https://github.com/matclayton/muse-voice.git
cd muse-voice
```

Already cloned without `--recursive`? Run `git submodule update --init`.

### 2. Install ESP-IDF v6.0.3

The SDK needs exactly v6.0.3. macOS (Homebrew):

```bash
brew install cmake ninja dfu-util ccache python@3.12
```

```bash
git clone -b v6.0.3 --recursive --depth 1 --shallow-submodules https://github.com/espressif/esp-idf.git ~/esp/esp-idf-v6.0.3
```

```bash
PATH="/opt/homebrew/opt/python@3.12/libexec/bin:$PATH" ~/esp/esp-idf-v6.0.3/install.sh esp32s3
```

ESP-IDF is installed with Python 3.12 because a newer default `python3` (3.15
here) breaks its setup. `voice-pe.sh` puts Homebrew's 3.12 first on `PATH` by
itself. On Linux, install ESP-IDF's
[prerequisites](https://docs.espressif.com/projects/esp-idf/en/v6.0.3/esp32s3/get-started/linux-macos-setup.html),
run `install.sh esp32s3` with a supported Python, and if that Python isn't your
default, set `IDF_PYTHON_DIR` to its directory. ESP-IDF somewhere other than
`~/esp/esp-idf-v6.0.3`: set `IDF_PATH`.

### 3. Save your SDK token

Into `.sdk-token` at the repo root, which is gitignored. This reads it without
showing it on screen:

```bash
printf 'mgst token: '; read -rs t; printf '%s' "$t" > .sdk-token; chmod 600 .sdk-token; unset t; echo
```

Never commit it or paste it anywhere. `voice-pe.sh` writes it only into the build
directory's `sdkconfig` (inside the submodule's ignored build folder) and prints
just its length and a hash prefix.

### 4. Back up the device (first time only)

Plug the Voice PE in and find its port: `/dev/cu.usbmodem*` on macOS,
`/dev/ttyACM*` on Linux. Then save its whole 16 MB flash somewhere **outside**
the repo (the backup holds your Wi-Fi password):

```bash
mkdir -p ~/VoicePE-backup && ./voice-pe.sh esptool --port /dev/cu.usbmodem101 read-flash 0 ALL ~/VoicePE-backup/voice-pe-full-flash.bin
```

(`./voice-pe.sh esptool …` is ESP-IDF's esptool with its environment set up.)

### 5. Clear the settings area (first time, coming from Home Assistant)

The Home Assistant firmware has app code where this firmware keeps its settings
(NVS, 0x11000 to 0x17000), and the firmware refuses to wipe a corrupt settings
area by itself. Erase just that region:

```bash
./voice-pe.sh esptool --port /dev/cu.usbmodem101 erase-region 0x11000 0x6000
```

Skip this when the device already runs this firmware: it would forget the
pairing and Wi-Fi.

### 6. Build and flash

```bash
./voice-pe.sh build
```

```bash
./voice-pe.sh flash /dev/cu.usbmodem101
```

The port can be left out when only one board is plugged in. `./voice-pe.sh
monitor` shows the console (Ctrl+] to quit), and `flash-monitor` does both.

### 7. Pair

In the Muse app: Settings → Devices → Developer mode, then Add Device, and pick
`MuseGadget-ha-voice-XXXXXX`. The ring goes green once it's connected, then dark
while idle. From then on it only needs power: any USB-C charger will do.

## Using it

| Do | What happens |
|---|---|
| Say "Hey Muse" | A live call starts (ring: purple, then blue while listening). Talk normally; say goodbye or "cancel" to end it. |
| Tap the centre button | Starts a call, or ends the one in progress. |
| Hold the centre button | Records a voice note while held; Muse answers. |
| Mute switch on | Microphone off, ring steady red, calls hang up. The button gets its setup role back. |
| Mute on, hold the button 5 s | Forgets the pairing and Wi-Fi (pair again in the app). |
| Turn the dial | Speaker volume, shown as a white arc. |

Ring colours: green = connected, yellow blinking = reconnecting, red blinking =
error, steady red = muted.

## Settings

In `sdkconfig.voice-pe`:

- `CONFIG_VOICE_PE_WAKE_SENSITIVITY_LOW` / `_DEFAULT` / `_HIGH`: the wake word's
  trade-off between misses and false wakes (Default catches about 74% of wake
  words at about 0.4 false wakes an hour, on the model card's synthetic test set).
- `CONFIG_VOICE_PE_WAKE_ENGINE_WAKENET=y`: ESP-SR WakeNet10 instead (answers to
  "Hi Muse" too). It needs `CONFIG_PARTITION_TABLE_CUSTOM_FILENAME="partitions_voice_pe.csv"`
  and `CONFIG_SR_WN_WN10_HIMUSE=y`; tune it with `CONFIG_VOICE_PE_WAKE_DET_MODE_90`
  or `CONFIG_VOICE_PE_WAKE_THRESHOLD`.
- `CONFIG_VOICE_PE_WAKE_WORD=n`: no wake word; the button still works.
- `CONFIG_MUSE_REALTIME_VOICE_IDLE_S` / `_MAX_S`: hang up after this many quiet
  seconds (45) / always after this many (900).

`voice-pe.sh` passes this file to ESP-IDF as the last defaults file, after
removing its keys from the build's `sdkconfig`, so these values always win.

## Working on it

The SDK checkout must always be either the pinned commit untouched or the
pinned commit plus every patch; `voice-pe.sh` checks that before each build and
applies the patches to a clean checkout.

To change the firmware:

1. Edit files under `muse-gadget-sdk/esp32/` (the Voice PE code is in `main/`:
   `voice.c`, `voice_wake.c`, `voice_board.c`, `led_status.c`).
2. Save the change into a patch:
   - `./voice-pe.sh save-patch` rewrites the **last** patch to include it, or
   - `./voice-pe.sh save-patch 0004-short-name.patch` starts a new one.
   Only the last patch can be rewritten this way; it holds everything the
   patches before it don't.
3. `./voice-pe.sh build` and `flash`, then commit `patches/` (and
   `sdkconfig.voice-pe` if you changed settings) in this repo. Never commit
   inside the submodule.

Watching it: `./voice-pe.sh monitor` shows, among the rest:

- `link.wake: feed: loudest … dBFS, … wk=N, dropped N` every 5 s while
  listening (wk = wake words heard this boot);
- `link.wake: wake word heard …` and `link.voice: call: …` for each call;
- `link.heartbeat: … int=FREE/LARGEST min=…` every 5 s (internal RAM; keep the
  largest block above 12K, which a reconnect needs).

Opening the serial port can reset the chip (`rst:0x15 USB_UART_CHIP_RESET`):
that's the USB connection, not a crash.

Moving to a newer SDK: check out the new commit in `muse-gadget-sdk`, commit
the new pin, then `./voice-pe.sh build`. If a patch no longer applies, apply
the patches by hand, fix the conflicts, and regenerate them in order. Re-read
the SDK's `esp32/AGENTS.md` first; it changes often.

## Going back to Home Assistant

- Use the ESPHome web installer: https://esphome.github.io/home-assistant-voice-pe,
  in Chrome or Edge over USB, then add it to Home Assistant again. Nabu Casa's
  "Reinstalling the firmware on Home Assistant Voice Preview Edition" covers the
  details.
- Or write your step 4 backup back, which restores the exact original, settings
  included:

```bash
./voice-pe.sh esptool --port /dev/cu.usbmodem101 write-flash 0 ~/VoicePE-backup/voice-pe-full-flash.bin
```

## Status

Tested on one Voice PE (ESP32-S3 rev 0.2, XMOS firmware 1.3.1), 2026-12-01:

- Taps start calls; the Muse VM accepts them; full duplex and talking over Muse
  work; goodbye ends the call.
- "Hey Muse" with a TV on: 4 of 4 caught, no wakes from "Hey Music".
- Self-trigger: in two runs where Muse said "hey Muse" and hung up, it didn't
  wake itself.
- Mute: red ring, calls hang up, listening resumes when unmuted.
- App 1.63 MB of the 2 MB slot (19% free); idle internal RAM 80K free with a
  50K largest block.

Not done: a 24-hour run, real-voice accuracy beyond one household, other units.

## Troubleshooting

- **`ESP-IDF Python virtual environment ... not found`**: ESP-IDF picked up a
  different `python3` from the one it was installed with; see step 2.
- **`the SDK's files differ from the pinned SDK plus patches/`**: you edited the
  SDK without saving a patch (`./voice-pe.sh save-patch`), or the submodule moved.
- **`NVS requires explicit recovery`** at boot: step 5 was skipped.
- **The port is busy or missing**: close any other monitor; check the cable
  carries data; replug.
- **A tap records a voice note instead of calling**: patch 0001 isn't applied.
- **Calls never start**: the Muse VM must accept realtime calls from the
  gadget's credentials. The log shows `muse_call: realtime: HTTP …` for each try.

## Licence and credits

Apache License 2.0: see [LICENSE](LICENSE). [NOTICE](NOTICE) has the
attributions that go with it, and the third-party parts the build pulls in under
their own terms. If you redistribute this or a firmware built from it, include
both.

- [Muse Gadgets SDK](https://github.com/facebookincubator/muse-gadget-sdk),
  Apache-2.0, Meta Platforms: the firmware itself and the "Hey Muse" model.
- The wake word plumbing (`voice_wake.c`) is adapted from the StackChan K151
  Muse port ([stackchan-muse-wake](https://github.com/xqq52111-max/stackchan-muse-wake)),
  Apache-2.0.
- [ESP-SR](https://github.com/espressif/esp-sr) WakeNet (optional engine),
  Espressif.
