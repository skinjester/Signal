# SIGNAL

**A diagnostic utility for live music setups.**

<img src="docs/images/signal-01-midi.png" alt="SIGNAL MIDI view showing two independent MIDI clocks, their tempos and clock jitter, alongside control-change activity from a MiniLab." width="800">

SIGNAL watches the system load, audio devices, MIDI sources and USB connections that a performance depends on. It puts them side by side so that a dropout, a drifting clock or a missing controller can be traced to its source.

**[Download the latest build](https://github.com/skinjester/Signal/releases)**

## Why SIGNAL exists

A live setup built around a computer has many places to fail. A synthesizer stops responding, a clock wanders, or the audio crackles, and the cause could be a busy processor, an overloaded audio interface, a noisy MIDI clock or a loose USB cable. Each of those lives in a different system utility, and none of them shows what happened at the same moment.

SIGNAL brings that information into one window. Before a performance it confirms that every device is connected, that audio is reaching the right outputs and that the clock is steady. When something goes wrong, its event log and captures show what changed and when.

## SIGNAL and INSTRUMENT

SIGNAL is a companion to INSTRUMENT, a lightweight plugin host for live performance. INSTRUMENT is where the music happens: virtual instruments, MIDI controllers and a shared clock. SIGNAL observes the environment that INSTRUMENT runs in.

The two applications are independent. SIGNAL does not need INSTRUMENT, and it works with any host, DAW or standalone instrument. Running them together gives each one a clear job:

- **INSTRUMENT** hosts instruments, routes MIDI and follows the clock.
- **SIGNAL** shows whether the computer, the audio interface, the controllers and the USB connections underneath are behaving.

Clock stability is measured the same way in both. SIGNAL uses INSTRUMENT's clock-stability reading, so a clock source can be checked in SIGNAL before it is chosen in INSTRUMENT, and several sources can be compared at once. SIGNAL also shares INSTRUMENT's dark, restrained interface, which keeps information readable without competing with the performance.

## Download

Builds are published on the [SIGNAL Releases page](https://github.com/skinjester/Signal/releases).

| Platform | Availability | Requirements |
| --- | --- | --- |
| macOS | Available on the [Releases page](https://github.com/skinjester/Signal/releases) | macOS 13 or later. Audio level metering needs macOS 14.2 or later. |
| Windows | In development | Windows builds will be added to the same Releases page. |

SIGNAL is in early development. Current macOS builds are not notarized, so macOS may ask for confirmation the first time the app is opened. You can also [build from source](#build-from-source).

## How it works

SIGNAL is a passive observer. It reads the state of the system once a second and listens for changes as they happen. It does not host plugins, change audio routing, send MIDI or record audio.

The sidebar summarizes four areas at a glance: CPU load, audio overloads, MIDI traffic and USB disconnects. Select one to inspect it. The event log below collects changes from all four areas in one timeline.

### System

<img src="docs/images/signal-03-system.png" alt="SIGNAL System view with CPU and memory history, swap, pressure, thermal state and a list of running applications." width="800">

CPU and memory are charted over the last 60 seconds on a fixed 0–100% scale. Below them are swap usage, memory pressure, thermal state and the highest CPU load seen in the session.

The application list shows up to ten of the busiest apps. For each one it reports current CPU, peak CPU over the last minute, memory, total CPU time, thread count, how long it has been running and how often it wakes the processor. All CPU figures are a share of every core, so 100% means the whole processor is busy.

This view shows what else is competing with the performance. An app with a low current CPU and a high peak may be causing occasional spikes. Memory pressure is the system's own stress level, and swap can be in use while pressure is still normal.

### Audio

<img src="docs/images/signal-02-audio.png" alt="SIGNAL Audio view with an HX Stomp running at 48 kHz, per-channel output meters, and two standalone instruments sending audio to it." width="800">

Each audio device shows its state, sample rate, buffer size and the number of overloads reported. The line beside the overload count marks any overloads in the last 60 seconds. Hover over a device for its channel count, buffer period and reported latency.

<img src="docs/images/signal-detail-audio.png" alt="Close-up of two segmented output meters with RMS and peak values in dBFS." width="660">

Running devices meter every output channel from −60 to 0 dBFS. The lit segments show the average level (**RMS**), and the single bright segment shows the recent **PEAK**. The taller segments at the right mark the last 6 dB before clipping. This makes it easy to see which outputs are carrying sound and how close they are to clipping.

The **Instruments** section lists each app that is currently sending audio, with its output device, CPU, memory and a stereo level meter. The meter reads the app's channels directly on its output device, so its levels match the device meter. On multichannel devices, each side shows the loudest channel from that side of any stereo pair. It helps identify which instrument is using the most resources or which one has gone silent. Plugins running inside a host appear as the host itself.

Metering uses a private Core Audio tap that leaves the audio path unchanged. It runs only while the Audio view is open or a capture is in progress, and macOS asks for permission to access system audio the first time.

### MIDI

<img src="docs/images/signal-01-midi.png" alt="SIGNAL MIDI view showing two independent MIDI clocks, their tempos and clock jitter, alongside control-change activity from a MiniLab." width="800">

Every MIDI input source appears as its own row. A MIDI interface such as a mioXM can expose several ports, and each port is monitored separately.

- **Msg/s** counts incoming MIDI messages, including clock pulses.
- **Notes** marks note activity over the last 10 seconds.
- **CC** draws control-change values over the same 10 seconds, from 0 at the bottom to 127 at the top.
- **BPM** is the tempo estimated independently for each source that sends MIDI clock.
- **Clock jitter** shows how evenly those clock pulses arrive.

<img src="docs/images/signal-detail-midi.png" alt="Close-up of two MIDI clock sources at 240 and 120 BPM, each with its own clock jitter meter." width="724">

The jitter meter covers the last 10 seconds. **AVG** is the average difference between each pulse interval and the interval expected at the current tempo. **PEAK** is the difference that 95% of pulses stayed within. The bar is divided into typical (0–2 ms), elevated (2–5 ms) and high (above 5 ms) ranges.

Use this view to confirm that a controller is actually sending, to find which port a device is on, and to compare clock sources. During a tempo change the last BPM stays visible until the new tempo is established. A stopped clock shows no tempo.

### USB

<img src="docs/images/signal-04-usb.png" alt="SIGNAL USB view showing devices nested under their hubs with brand, speed, link rate, USB version and connection history." width="800">

USB devices are arranged under the hubs they connect through. Each row shows the manufacturer, the negotiated speed and link rate, the USB version and the connection state. The history bars cover the last 60 seconds, one bar every 3 seconds: tall bars mean connected and short bars mean removed. **Removals** counts how many times that device has disconnected from that port during the session.

Use the topology to see which devices share a hub. If several devices on one hub drop at the same time, the hub or its cable is a likely place to look. Hover over a row for the device identifiers, removals per hour and how long the connection has lasted.

### Event log

<img src="docs/images/signal-detail-events.png" alt="Event log listing two MIDI clock acquisitions with their times." width="660">

The event log records changes across every area with the time they occurred:

- Devices and MIDI sources connecting or disappearing
- Audio overloads, and changes to sample rate or buffer size
- Apps starting, stopping or moving their audio output
- MIDI clocks arriving or going idle
- High CPU load, and changes in memory pressure or thermal state

Warnings are shown in brighter text. Click **EVENT LOG** to collapse it, drag its divider to resize it, or use **Clear events** to start fresh.

### Capture

<img src="docs/images/signal-detail-capture.png" alt="The capture control in its three states: Live, Start capture and Stop capture." width="240">

The control in the top right shows that monitoring is live and how long SIGNAL has been running.

1. Click **Live**. It changes to **Start capture**.
2. Click **Start capture**. The timer now shows the length of the capture.
3. Click **Stop capture** and choose where to save the file.

A capture covers every area, whichever one is on screen. The saved JSON file contains one sample per second, including audio output levels, the events that occurred during the capture, and full snapshots from its start and end. It holds up to about six hours of samples and 5,000 events.

Monitoring data is only saved when you choose to save a capture. Captures include device and application names, so review them before sharing.

## Controls

- **Hide idle** hides audio devices that are not running and MIDI sources that have been quiet for the last few seconds.
- **Refresh** on the MIDI and USB views removes entries that are no longer connected. The USB disconnect total for the session is kept.
- The filter menu beside **Source** or **Instruments** shows or hides individual entries. Right-clicking an entry also hides it.
- Every table column stays visible as the window narrows. Scroll horizontally to reach columns outside the view.
- Drag a column divider to resize a column, or double-click it to fit the contents. Drag the sidebar divider to collapse the sidebar into a narrow icon rail.
- Hover over most values for more detail.

### Monitor view

<img src="docs/images/signal-05-monitor.png" alt="Narrow SIGNAL monitor view showing only the four summary cards and the capture control." width="210">

Narrow the window and SIGNAL becomes a compact monitor with just the four summaries and the capture control. It can sit beside a host during a performance. Click a summary to expand back into that view.

## Settings and themes

<img src="docs/images/signal-detail-settings.png" alt="The gear icon beside the Live capture control." width="240">

Click the gear icon beside **Live**, choose **Settings…** from the SIGNAL menu, or press **⌘,** to open Settings. Changes apply immediately and are remembered the next time SIGNAL opens.

<img src="docs/images/signal-06-settings.png" alt="SIGNAL Settings window with System, Light and Dark appearance options and a grid of nine color themes." width="540">

**Appearance** chooses between the light and dark versions of the interface:

- **System** follows the appearance set in macOS. This is the default.
- **Light** always uses the light version of the selected theme.
- **Dark** always uses the dark version.

**Theme** sets the color palette. There are nine themes: Mono, Phosphor, Amber, Ocean, Dusk, Cobalt, Tangerine, Crimson and Slate. Each one has a light and a dark version, shown side by side in its preview. Mono is the default.

The theme's accent color marks live activity, including meters, history charts and the selected sidebar item. Text and backgrounds are balanced to keep a similar level of contrast in every theme.

**Phosphor, dark**

<img src="docs/images/signal-theme-phosphor-dark.png" alt="SIGNAL System view in the dark Phosphor theme." width="788">

**Cobalt, dark**

<img src="docs/images/signal-theme-cobalt-dark.png" alt="SIGNAL System view in the dark Cobalt theme." width="788">

**Ocean, light**

<img src="docs/images/signal-theme-ocean-light.png" alt="SIGNAL System view in the light Ocean theme." width="788">

**Tangerine, light**

<img src="docs/images/signal-theme-tangerine-light.png" alt="SIGNAL System view in the light Tangerine theme." width="788">

## Reading the results

SIGNAL reports what the operating system makes available. Values that are unavailable appear as a dash.

- **Overloads** depend on the audio driver reporting them. A count of zero means none were reported.
- **Clock jitter** is measured where pulses arrive at SIGNAL. It describes the timing of the incoming clock and does not measure latency inside another application.
- **USB** monitoring covers connections and negotiated speed. It does not measure packet loss, power or cable quality.
- **Buffer period** is the length of one audio buffer. It is only part of the total latency of a setup.
- **MIDI** monitoring supports MIDI 1.0. MIDI 2.0 messages are seen only as Core MIDI converts them.

Closing the window quits SIGNAL. No background service is installed.

## Build from source

Requires macOS 13 or later and the Apple Xcode Command Line Tools. No third-party dependencies are needed. The build matches the architecture of the Mac it is built on.

```bash
xcode-select --install  # only if the tools are not installed
bash scripts/build.sh
```

The app is created at `build/dist/macos/SIGNAL-<version>-bNNN/SIGNAL-<version>-bNNN.app`. The version comes from `VERSION`, and each successful build increments a local build counter.

### Code signing

`scripts/build.sh` signs with a **Developer ID Application** certificate when one is installed. Otherwise it uses a self-signed **SIGNAL Development** certificate, which keeps macOS permissions such as system audio recording across local builds. Create that certificate once with:

```bash
bash scripts/setup-signing.sh
```

Without either certificate, builds are ad-hoc signed. Set `SIGNAL_SIGN_IDENTITY` to choose a specific identity.

### Publish a release

Commit your changes, then run:

```bash
bash scripts/release.sh 0.2.0
```

This tests and builds SIGNAL, zips the app, records the new version in `VERSION`, pushes the current branch and publishes the zip on the Releases page. Leave out the version to release the one already in `VERSION`. Add `--dry-run` to rehearse without publishing, or `--help` for the other options.

When the app is signed with a Developer ID, the release is also notarized by Apple. Store notarization credentials once with `xcrun notarytool store-credentials SIGNAL`, or set `SIGNAL_NOTARY_PROFILE` to use another profile name.

### Tests

```bash
bash scripts/test.sh
```

The tests cover MIDI parsing, steady and changing clock tempos, independent clocks, timeouts and timestamp handling. Audio, MIDI and USB behavior should also be checked on a Mac with real devices.

### Source layout

- `Sources/SIGNAL.swift`: the SwiftUI interface and capture export.
- `Sources/Theme.swift`: color themes with light and dark variants.
- `Sources/Monitor.m`: system, audio, MIDI and USB observation.
- `Sources/AudioMeter.m`: Core Audio taps and per-channel level measurement.
- `Sources/Clock.c`: MIDI parsing and clock timing.
- `Resources/`: IBM Plex Sans, included under the SIL Open Font License.

## About

Designed and developed by [Gary Boodhoo](https://garyb.design), product designer, creative technologist and musician.
