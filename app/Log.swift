import os

/// Content-free timing and stop reasons for capture, the shortcut and dictation.
let timingLog = Logger(subsystem: "cc.clouddev.dictation", category: "timing")

/// The meeting subsystem's log: recorder, capture and the call offer; content-free.
let meetingLog = Logger(subsystem: "cc.clouddev.dictation", category: "meeting")
