import os

// The subsystem string is read at run time by app/tools/latency_report.sh and app/tools/dictation_health.py (they also match the stage names logged with `took=`).

/// Content-free timing and stop reasons for capture, the shortcut and dictation.
let timingLog = Logger(subsystem: "cc.clouddev.dictation", category: "timing")

/// The meeting subsystem's log: recorder, capture and the call offer; content-free.
let meetingLog = Logger(subsystem: "cc.clouddev.dictation", category: "meeting")
