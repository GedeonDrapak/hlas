package dev.hlas.recorder;

import android.Manifest;
import android.app.Activity;
import android.content.*;
import android.content.pm.PackageManager;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.*;
import android.view.*;
import android.widget.*;
import java.util.Locale;

public final class Main extends Activity {
    private static final int MINT = 0xff00e67e, INK = 0xff121515, LIGHT = 0xfff5f7f6;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private LinearLayout stack;
    private TextView status, timer;
    private Button record, share;
    private String last;
    private long shown = -1;
    private int dp(int size) { return Math.round(size * getResources().getDisplayMetrics().density); }

    private TextView label(String value, int size, int color, int margin) {
        TextView view = new TextView(this);
        view.setText(value);
        view.setTextColor(color);
        view.setTextSize(size);
        view.setGravity(Gravity.CENTER);
        view.setPadding(0, dp(margin), 0, 0);
        stack.addView(view);
        return view;
    }

    private Button button(String text, int bg, int fg) {
        Button b = new Button(this);
        b.setAllCaps(false);
        b.setText(text);
        b.setTextColor(fg);
        b.setTextSize(17);
        GradientDrawable shape = new GradientDrawable();
        shape.setColor(bg);
        shape.setCornerRadius(dp(30));
        b.setBackground(shape);
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(-1, dp(58));
        p.topMargin = dp(14);
        stack.addView(b, p);
        return b;
    }

    @Override public void onCreate(Bundle saved) {
        super.onCreate(saved);
        getWindow().setStatusBarColor(INK);
        getWindow().setNavigationBarColor(INK);
        ScrollView root = new ScrollView(this);
        root.setFillViewport(true);
        root.setBackgroundColor(INK);
        stack = new LinearLayout(this);
        stack.setOrientation(LinearLayout.VERTICAL);
        stack.setPadding(dp(32), dp(28), dp(32), dp(28));
        stack.setGravity(Gravity.CENTER);
        root.addView(stack);
        setContentView(root);
        label("HLAS", 19, MINT, 0).setLetterSpacing(0.24f);
        timer = label("00:00", 55, LIGHT, 56);
        timer.setTypeface(Typeface.create("sans-serif-light", Typeface.NORMAL));
        timer.setFontFeatureSettings("tnum");
        status = label("Připraveno", 16, 0xffb7bfbe, 8);
        status.setPadding(0, dp(8), 0, dp(32));
        record = button("Nahrávat", MINT, INK);
        share = button("Sdílet poslední nahrávku", 0xff252b2a, LIGHT);
        label("Nahrávky najdeš v Music/Hlas.\nPro přepis je přenes do počítače.", 14, 0xffa8b4b1, 28);
        record.setOnClickListener(v -> {
            if (Recorder.started != 0) {
                startService(new Intent(this, Recorder.class).setAction(Recorder.STOP));
            } else if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                requestPermissions(Build.VERSION.SDK_INT >= 33
                    ? new String[]{Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS}
                    : new String[]{Manifest.permission.RECORD_AUDIO}, 1);
            } else {
                startForegroundService(new Intent(this, Recorder.class));
            }
        });
        share.setOnClickListener(v -> {
            Uri uri = Uri.parse(last);
            Intent send = new Intent(Intent.ACTION_SEND).setType("audio/mp4")
                .putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            try (android.os.ParcelFileDescriptor file = getContentResolver().openFileDescriptor(uri, "r")) {
                if (file == null) throw new java.io.IOException();
                startActivity(Intent.createChooser(send, "Přenést nahrávku"));
            } catch (Exception e) { status.setText("Nahrávka už není dostupná."); }
        });
    }

    @Override public void onRequestPermissionsResult(int code, String[] permissions, int[] grants) {
        if (code == 1 && checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
            record.performClick();
        else status.setText("Pro nahrávání povol mikrofon v nastavení telefonu.");
    }

    private void refresh() {
        long start = Recorder.started;
        boolean active = start != 0;
        if (start != shown || Recorder.error != null) {
            shown = start;
            last = getSharedPreferences("hlas", 0).getString("last", null);
            status.setText(Recorder.error != null ? Recorder.error :
                active ? "Nahrávám do telefonu" : last == null ? "Připraveno" : "Uloženo v Music/Hlas");
            Recorder.error = null;
            record.setText(active ? "Zastavit a uložit" : "Nahrávat");
            share.setVisibility(!active && last != null ? View.VISIBLE : View.GONE);
        }
        long seconds = active ? (SystemClock.elapsedRealtime() - start) / 1000 : 0;
        timer.setText(String.format(Locale.ROOT, "%02d:%02d", seconds / 60, seconds % 60));
        ui.postDelayed(this::refresh, 500);
    }

    @Override public void onResume() { super.onResume(); shown = -1; refresh(); }
    @Override public void onPause() { ui.removeCallbacksAndMessages(null); super.onPause(); }
}
