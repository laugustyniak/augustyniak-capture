# Audio source selection and signal checks

`features/audio_sources/` supplies Linux source selection and temporary signal
checks for Config's Capture & AI category (#494). It does not add a capture type
or change transcript processing. System audio is selectable for checking, not
for recording alongside the microphone.

The service inventories PulseAudio/PipeWire sources through `pactl` and keeps
physical inputs separate from output monitors. Identifiers are source names
accepted by the recorder's `--device` argument, not numeric indices or quoted
`node.name` properties. Source enumeration does not open the microphone.

Only an explicit source check opens `parec` streams. PCM is consumed in memory
for signal levels and discarded; no source file, Recording or transcription
request is produced. Checks have finite lifetimes. Stop waits for owned
processes, including starts still in flight, before recording can open a device.
Leaving the panel, changing sources, app lifecycle changes and disposal also
stop checks. The implementation must never change a playback route or kill a
process it did not start.

`AudioSourceRepository` stores a machine-bound selection in
`audio-sources.json` under Application Support. The file is outside the synced
settings and the capture archive. A missing file means the legacy system
microphone default; a selection from another machine is ignored. An unreadable
local selection is reported, so a failed read cannot silently substitute a mic.

`RecordingsController.recordingInput` is an optional asynchronous resolver,
called by the ordinary capture entry point before microphone permission and
before any recorder start. The start guard (`isStartingRecording`, set by
`startRecording` before its first await) spans the resolver and native startup,
so hotkeys cannot race a second start, and `AudioSourcesController` treats
`isRecording || isStartingRecording` as locked so a check cannot open a device
in that window. In the shell it resolves through
`AudioSourcesController.prepareForRecording`: stop checks, verify the explicitly
chosen microphone still exists, then supply its `InputDevice` to every recorder
start of the take — the AAC-LC `start`, the live-dictation `startStream`, the
m4a fallback when a live start fails, and an appended fragment. A missing
selected microphone blocks startup with an error before any file exists. Where
the service is unsupported (every platform but Linux) the resolver answers null
before reading the selection, so a damaged `audio-sources.json` cannot refuse a
capture there. A null resolver preserves existing callers and test fakes.

The existing save, pause/resume and persist-before-process paths remain the
recording implementation. Device choices cannot change during an active
recording. Dual-track recording and source-aligned transcript timestamps need
their own persistence design before system audio can enter that pipeline.
