# Hlas Recorder for Android

Private preview for Android 10 and newer. A small native Java activity and
foreground microphone service use Android MediaRecorder and MediaStore. There
are no third-party dependencies, analytics, cloud credentials or network permission.

Tap Nahrát schůzku to record. The notification stays available while the app is in
the background if notifications are allowed. Stop with Zastavit a uložit or
Uložit in the notification. A completed recording is an AAC mono M4A in
Music/Hlas. The share button opens the system chooser for the last recording.
Use the Files app for older recordings. Files in Music are shared media.
Other apps with audio access or an enabled sync service may read them.

Transfer a completed recording to the computer, for example with KDE Connect
or a user-configured sync folder. On Mac choose Recordings > Watch Folder
Offline. On Windows or Linux use the [local watcher](../windows/README.md).
A sync service may send the text back to the phone. For one-off imports,
choose a local engine first if the recording should stay on the device.

## Local build

Use JDK 17, Android SDK platform 34 and Build Tools 34.0.0.
Set ANDROID_HOME and run bash android/build.sh from the repository root.
The unsigned APK is in .build/android. Sign with your own disposable debug
key for local testing. The preview has its own package identifier.

No automatic sync, on-device transcription or release signing is included.
Keep the original audio until you verify the transcript. A forced stop or
loss of power before MediaRecorder finalizes the file may lose the current
recording. Check background behavior, calls, low storage, microphone access
and sharing on physical devices before distribution.

## Meeting Notes on Linux

Send a finished M4A to Linux. In the 0.8 preview choose Transcribe an audio file,
then Meeting Notes and Copy Markdown. Save the draft before closing the window.
The phone records and shares audio only. Notes are generated on the computer.
