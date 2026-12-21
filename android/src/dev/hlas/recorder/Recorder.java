package dev.hlas.recorder;

import android.app.*;
import android.content.*;
import android.media.MediaRecorder;
import android.net.Uri;
import android.os.*;
import android.provider.MediaStore;
import java.text.SimpleDateFormat;
import java.util.*;

// All controls and callbacks run on the application main thread.
public final class Recorder extends Service {
    static final String STOP = "dev.hlas.STOP";
    static long started;
    static Runnable onChange;
    static String error;
    private static final String CHANNEL = "recording";
    private MediaRecorder recorder;
    private Uri pending;
    private ParcelFileDescriptor fd;

    public IBinder onBind(Intent intent) { return null; }

    @Override public int onStartCommand(Intent intent, int flags, int id) {
        if (STOP.equals(intent.getAction())) {
            finishRecording();
            return START_NOT_STICKY;
        }
        if (recorder != null) return START_NOT_STICKY;
        error = null;
        try {
            getSystemService(NotificationManager.class).createNotificationChannel(
                new NotificationChannel(CHANNEL, "Nahrávání", NotificationManager.IMPORTANCE_LOW));
            PendingIntent main = PendingIntent.getActivity(this, 0,
                new Intent(this, Main.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE);
            PendingIntent stop = PendingIntent.getService(this, 1,
                new Intent(this, Recorder.class).setAction(STOP), PendingIntent.FLAG_IMMUTABLE);
            startForeground(1, new Notification.Builder(this, CHANNEL)
                .setContentTitle("Hlas nahrává").setSmallIcon(android.R.drawable.ic_btn_speak_now)
                .setContentIntent(main).setOngoing(true).setUsesChronometer(true)
                .addAction(new Notification.Action.Builder(null, "Uložit", stop).build()).build());

            String name = "Hlas-" + new SimpleDateFormat("yyyyMMdd-HHmmss", Locale.ROOT).format(new Date()) + ".m4a";
            ContentValues v = new ContentValues();
            v.put(MediaStore.Audio.Media.DISPLAY_NAME, name);
            v.put(MediaStore.Audio.Media.MIME_TYPE, "audio/mp4");
            v.put(MediaStore.Audio.Media.RELATIVE_PATH, "Music/Hlas");
            v.put(MediaStore.Audio.Media.IS_PENDING, 1);
            pending = getContentResolver().insert(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, v);
            fd = getContentResolver().openFileDescriptor(pending, "rw");
            recorder = Build.VERSION.SDK_INT >= 31 ? new MediaRecorder(this) : new MediaRecorder();
            recorder.setAudioSource(MediaRecorder.AudioSource.MIC);
            recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4);
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC);
            recorder.setAudioSamplingRate(44100);
            recorder.setAudioEncodingBitRate(96000);
            recorder.setAudioChannels(1);
            recorder.setOutputFile(fd.getFileDescriptor());
            recorder.setOnErrorListener((r, what, extra) -> finishRecording());
            recorder.setOnInfoListener((r, what, extra) -> {
                if (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_FILESIZE_REACHED) finishRecording();
            });
            recorder.prepare();
            recorder.start();
            started = SystemClock.elapsedRealtime();
            if (onChange != null) onChange.run();
        } catch (Exception e) {
            error = "Nahrávání se nepodařilo spustit. Zkontroluj mikrofon a místo v telefonu.";
            finishRecording();
        }
        return START_NOT_STICKY;
    }

    private void finishRecording() {
        boolean recorded = false;
        try {
            if (started != 0) {
                recorder.stop();
                recorded = true;
            }
        } catch (RuntimeException e) {
            error = "Nahrávku se nepodařilo uložit. Zkus mluvit déle.";
        } finally {
            started = 0;
            if (recorder != null) recorder.release();
            recorder = null;
            if (fd != null) try { fd.close(); } catch (Exception ignored) {}
            fd = null;
        }
        try {
            if (pending != null && recorded) {
                ContentValues done = new ContentValues();
                done.put(MediaStore.Audio.Media.IS_PENDING, 0);
                if (getContentResolver().update(pending, done, null, null) != 1)
                    throw new IllegalStateException();
                getSharedPreferences("hlas", 0).edit().putString("last", pending.toString()).apply();
            } else if (pending != null) {
                getContentResolver().delete(pending, null, null);
            }
        } catch (RuntimeException e) {
            error = "Telefon nedokončil uložení nahrávky.";
        }
        pending = null;
        if (onChange != null) onChange.run();
        stopForeground(STOP_FOREGROUND_REMOVE);
        stopSelf();
    }

    @Override public void onDestroy() {
        if (recorder != null) finishRecording();
        super.onDestroy();
    }
}
