# SIGNAL

A passive macOS audio-system diagnostic utility, designed as a sibling to INSTRUMENT.

SIGNAL observes the Mac's system load, CoreAudio devices, CoreMIDI sources and USB device lifecycle in source-specific diagnostic views. It neither hosts plugins nor opens audio streams, changes routing, sends MIDI, or records audio. Incident capture is an explicit local JSON export. Closing the last window terminates the app. No background service is installed.

## Build locally

Requirements: macOS 13 or later, Apple Xcode Command Line Tools (with a macOS SDK and Swift compiler). No third-party package manager or Xcode project is required. The build uses the current machine's native architecture (Intel or Apple silicon).

```bash
xcode-select --install  # only if tools are not installed
bash scripts/build.sh
```

Or open this folder in Cursor and press **Cmd+Shift+B**. The build script produces and ad-hoc signs a standalone app bundle at:

```
build/dist/macos/SIGNAL-<version>-bNNN/SIGNAL-<version>-bNNN.app
```

Open the resulting application in Finder or with `open build/dist/macos/SIGNAL-<version>-bNNN/*.app`. The product version is read from `VERSION`. Each successful build increments only the ignored architecture build counter, after compilation and signing. The app reads `CFBundleShortVersionString` for the dashboard label and incident JSON. Generated builds are ignored by Git. The bundle ID is `com.skinjester.signal`. This initial build has no custom app icon, notarization or distribution signature.

## Dashboard

- **System:** one-second system CPU observations, session peak, approximate active/wired/compressed memory, memory pressure notifications and thermal state. System CPU is normalized across logical processors; SIGNAL's own process CPU is in single-core equivalents (100% is one full core). Resident physical footprint is reported in MiB.
- **Audio:** CoreAudio device inventory, operating sample rate, buffer frames, nominal buffer period, device input/output channels, running state, observed overload notifications, and configuration changes. Hover a row for reported output latency and safety offset in frames. Device period is not actual end-to-end latency.
- **MIDI:** dynamic input endpoint inventory, correctly framed MIDI 1.0 messages per second (including clock and other system real-time bytes; completed SysEx counts once), 10-second note on/off activity and control-change message density in 100 ms callback-arrival bins, independently estimated clock BPM, and rolling ten-second mean and P95 absolute clock interval error in milliseconds (up to 2048 intervals). Hover a row for timestamp quality counts. A clock needs multiple distinct timestamps; timestamp batches cannot establish individual pulse timing. Clock period adapts to sustained tempo changes, while stopped or stale clocks display no BPM. The estimator is intentionally preliminary; it does not prove source jitter, loss, or delivery timing inside another application. It does not decode MIDI 2.0 UMP beyond what CoreMIDI's legacy port converts.
- **USB:** initial registry enumeration and observed attach/remove events, parent-device topology, negotiated speed when IOKit provides the legacy Device Speed property, and last event. A new registry instance after reconnection is shown separately from the removed instance. Hub and device events can be related to the same physical interruption. No packet loss, transfer errors, voltage, cable quality, or bandwidth saturation is directly measured.
- **Source histories:** CPU and memory show fixed-scale 60-second curves. Audio devices show observed overload timestamps over 60 seconds. USB devices show their last 60 seconds of connection history using observed registry instances; hover for identifiers, speed, and removal statistics. MIDI devices show note and CC history inline, with clock stability meters only where measured. The MIDI table reflows as the window narrows. The shared event log shows observed lifecycle, overload, clock, thermal, pressure and high CPU events in aligned time, domain and device/event columns.
- **Capture incident:** exports the latest snapshot, up to 21,600 one-second samples (approximately six hours), and up to 5,000 recent events. Memory and UI overhead depend on device count and session length. Longer sessions discard the oldest observations, not the session totals. The JSON contains device names and timestamps, which may be personal. Nothing is written by SIGNAL until capture is requested.

No synthetic readings are shown. Unavailable values display an em dash. CoreAudio overload listener registration does not establish that a particular driver will emit overload notifications, and zero is only the observed count. Memory pressure initially says unknown until a pressure notification is received. MIDI sources are CoreMIDI endpoints, not necessarily separate physical instruments. A mioXM can expose multiple ports; downstream equipment names are only as provided by the OS.

## First validation on your Mac

1. Launch without playing. Verify the idle dashboard lists the expected interfaces and endpoints. Confirm Activity Monitor shows acceptable SIGNAL CPU and memory overhead.
2. Play the Launchkey and MiniLab independently. Verify activity appears only on the corresponding sources. Check that connected silent sources retain their readable labels.
3. Send a fixed MIDI clock from HX Stomp and Launchkey simultaneously for two minutes. Verify independent BPM values and sensible jitter; change one tempo and verify reacquisition.
4. Open INSTRUMENT, play through HX Stomp, and verify its audio device becomes Running. Compare the buffer period to the configured frames/sample rate. No added audio stream should appear solely from SIGNAL.
5. While not performing or recording, disconnect and reconnect a MIDI-only controller. Review USB and CoreMIDI events and topology. Then repeat with HX Stomp only if it is safe to interrupt its audio.
6. Capture an incident, open the JSON and verify recorded events and samples. Close SIGNAL to verify monitoring stops.

## Tests

```bash
bash scripts/test.sh
```

The portable C tests check steady and changing clock tempo, independent clocks, timeout, MIDI message framing, and timestamp quality. Native compilation and actual CoreAudio/CoreMIDI/IOKit event delivery must be validated on macOS. The application is an initial source build, not a tested release. No audio service restart command is included; recovery controls should follow monitoring validation and require explicit confirmation.

## Source

- `Sources/Monitor.m`: native observer, device lifecycle, host counters, JSON bridge.
- `Sources/Clock.c`: portable MIDI parser and timestamp estimator.
- `Sources/SIGNAL.swift`: SwiftUI dashboard, timeline and incident export.
- `Resources/`: IBM Plex Sans Regular, included under the SIL Open Font License. See the included license.

