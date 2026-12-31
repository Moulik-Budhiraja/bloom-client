package dev.moulik.bloom.tv;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.Context;
import android.content.Intent;
import android.database.ContentObserver;
import android.graphics.Color;
import android.media.AudioManager;
import android.net.ConnectivityManager;
import android.net.LinkAddress;
import android.net.LinkProperties;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.view.KeyEvent;
import android.view.SurfaceView;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.view.inputmethod.InputMethodManager;
import android.webkit.JavascriptInterface;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.FrameLayout;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.Inet4Address;
import org.json.JSONObject;

/** The TV pages, with the video under them. The page's side of this is in TV/src/shell.js. */
public class MainActivity extends Activity {
    private final Handler main = new Handler(Looper.getMainLooper());
    private WebView page;
    private Film film;
    private AudioManager audio;
    private ContentObserver loudness;
    private static final int SUBTITLE = 20;
    private int subtitleRequest;

    @SuppressLint("SetJavaScriptEnabled")
    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        audio = (AudioManager) getSystemService(Context.AUDIO_SERVICE);
        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(Color.BLACK);
        SurfaceView screen = new SurfaceView(this);
        root.addView(screen, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        page = new WebView(this);
        page.setBackgroundColor(Color.TRANSPARENT);
        root.addView(page, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        setContentView(root);
        film = new Film(this, root, screen, this::tell);

        WebSettings settings = page.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setMediaPlaybackRequiresUserGesture(false);
        // The page is drawn for 1920 pixels, whatever the TV calls its size.
        settings.setUseWideViewPort(true);
        settings.setLoadWithOverviewMode(true);
        settings.setTextZoom(100);
        settings.setLayoutAlgorithm(WebSettings.LayoutAlgorithm.NORMAL);
        settings.setMinimumFontSize(1);
        settings.setMinimumLogicalFontSize(1);
        // Only Bloom's own pages are ever opened here, and they have to reach whatever address the server has.
        settings.setAllowFileAccess(true);
        settings.setAllowUniversalAccessFromFileURLs(true);
        page.setWebViewClient(new WebViewClient() {
            @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) { return true; }
            @Override public boolean onRenderProcessGone(WebView view, RenderProcessGoneDetail detail) { recreate(); return true; }
        });
        WebView.setWebContentsDebuggingEnabled((getApplicationInfo().flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0);
        page.addJavascriptInterface(new Bridge(), "BloomTV");
        page.loadUrl("file:///android_asset/index.html");
        page.requestFocus();

        loudness = new ContentObserver(main) { @Override public void onChange(boolean isOwn) { tell(0, "{\"name\":\"volume\"}"); } };
        getContentResolver().registerContentObserver(Settings.System.CONTENT_URI, true, loudness);
    }

    private void tell(int id, String news) { if (page != null) page.evaluateJavascript("window.bloomShell&&bloomShell(" + id + "," + news + ")", null); }

    /** Use the system picker where installed. No permission to browse storage is needed. */
    private void chooseSubtitle(int request) {
        if (subtitleRequest != 0) { subtitle(request, null); return; }
        subtitleRequest = request;
        try {
            startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), SUBTITLE);
        } catch (ActivityNotFoundException | SecurityException unavailable) {
            subtitleRequest = 0;
            subtitle(request, null);
        }
    }
    private void subtitle(int request, String text) {
        tell(0, "{name:'subtitle',request:" + request + ",text:" + (text == null ? "null" : JSONObject.quote(text)) + "}");
    }
    @Override protected void onActivityResult(int code, int result, Intent data) {
        super.onActivityResult(code, result, data);
        if (code != SUBTITLE || subtitleRequest == 0) return;
        int request = subtitleRequest;
        subtitleRequest = 0;
        Uri uri = data == null ? null : data.getData();
        if (result != RESULT_OK) { subtitle(request, ""); return; }
        if (uri == null || !"content".equals(uri.getScheme())) { subtitle(request, null); return; }
        new Thread(() -> {
            try (InputStream stream = getContentResolver().openInputStream(uri)) {
                if (stream == null) throw new IOException();
                ByteArrayOutputStream bytes = new ByteArrayOutputStream();
                byte[] part = new byte[8192];
                for (int n; (n = stream.read(part)) != -1; ) {
                    if (bytes.size() + n > 2 * 1024 * 1024) throw new IOException();
                    bytes.write(part, 0, n);
                }
                String text = bytes.toString("UTF-8");
                main.post(() -> subtitle(request, text.isEmpty() ? null : text));
            } catch (IOException | SecurityException error) { main.post(() -> subtitle(request, null)); }
        }).start();
    }

    @Override protected void onStart() { super.onStart(); film.wake(); }
    /** Other apps need the TV's decoders. */
    @Override protected void onStop() { film.sleep(); super.onStop(); }
    @Override protected void onDestroy() {
        getContentResolver().unregisterContentObserver(loudness);
        film.close();
        WebView old = page;
        page = null;
        ((ViewGroup) old.getParent()).removeView(old);
        old.destroy();
        super.onDestroy();
    }

    /** The buttons a WebView keeps for itself or doesn't know, by the numbers the page has for them. */
    private static int number(int key) {
        switch (key) {
            case KeyEvent.KEYCODE_BACK: return 461;
            case KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE: case KeyEvent.KEYCODE_HEADSETHOOK: return 10252;
            case KeyEvent.KEYCODE_MEDIA_PLAY: return 415;
            case KeyEvent.KEYCODE_MEDIA_PAUSE: return 19;
            case KeyEvent.KEYCODE_MEDIA_STOP: return 413;
            case KeyEvent.KEYCODE_MEDIA_FAST_FORWARD: return 417;
            case KeyEvent.KEYCODE_MEDIA_REWIND: return 412;
            case KeyEvent.KEYCODE_MEDIA_NEXT: return 10233;
            case KeyEvent.KEYCODE_MEDIA_PREVIOUS: return 10232;
            case KeyEvent.KEYCODE_CHANNEL_UP: case KeyEvent.KEYCODE_PAGE_UP: return 427;
            case KeyEvent.KEYCODE_CHANNEL_DOWN: case KeyEvent.KEYCODE_PAGE_DOWN: return 428;
            case KeyEvent.KEYCODE_DPAD_CENTER: return 13;
            default: return 0;
        }
    }
    @Override public boolean dispatchKeyEvent(KeyEvent event) {
        int number = number(event.getKeyCode());
        if (number == 0 || page == null) return super.dispatchKeyEvent(event);
        String name = event.getAction() == KeyEvent.ACTION_DOWN ? "keydown" : event.getAction() == KeyEvent.ACTION_UP ? "keyup" : null;
        if (name != null) page.evaluateJavascript("document.dispatchEvent(Object.assign(new Event('" + name + "',{cancelable:true}),{keyCode:" + number + "}))", null);
        return true;
    }

    /** What the page can ask for. It calls from a thread of its own. */
    private class Bridge {
        @JavascriptInterface public void open(int id, String url, double start) { main.post(() -> film.open(id, url, (long) start)); }
        @JavascriptInterface public void play(int id) { main.post(() -> film.play(id, true)); }
        @JavascriptInterface public void pause(int id) { main.post(() -> film.play(id, false)); }
        @JavascriptInterface public void speed(int id, double rate) { main.post(() -> film.speed(id, (float) rate)); }
        @JavascriptInterface public void audioDelay(int id, double seconds) { main.post(() -> film.audioDelay(id, seconds)); }
        @JavascriptInterface public void chooseSubtitle(int request) { main.post(() -> MainActivity.this.chooseSubtitle(request)); }
        @JavascriptInterface public void picture(int id, String mode) { main.post(() -> film.picture(id, mode)); }
        @JavascriptInterface public void seek(int id, int serial, double to) { main.post(() -> film.seek(id, serial, (long) to)); }
        @JavascriptInterface public void pickAudio(int id, int place) { main.post(() -> film.pickAudio(id, place)); }
        @JavascriptInterface public void close(int id) { main.post(() -> film.close(id)); }
        @JavascriptInterface public double position(int id) { return film.position(id); }
        @JavascriptInterface public String abilities() { return Abilities.of(MainActivity.this); }
        /** Such as “Sony TV”. */
        @JavascriptInterface public String name() {
            String maker = Build.MANUFACTURER == null ? "" : Build.MANUFACTURER.trim();
            return maker.isEmpty() || maker.equalsIgnoreCase("unknown") ? "Android TV" : maker.substring(0, 1).toUpperCase(java.util.Locale.ROOT) + maker.substring(1) + " TV";
        }
        @JavascriptInterface public String address() {
            ConnectivityManager network = (ConnectivityManager) getSystemService(Context.CONNECTIVITY_SERVICE);
            LinkProperties link = network.getLinkProperties(network.getActiveNetwork());
            if (link != null) for (LinkAddress one : link.getLinkAddresses()) if (one.getAddress() instanceof Inet4Address) return one.getAddress().getHostAddress();
            return "";
        }
        @JavascriptInterface public void keepAwake(boolean is) {
            main.post(() -> { if (is) getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON); else getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON); });
        }
        @JavascriptInterface public void showKeyboard() {
            // The page tells Android about its field a moment after it has the focus.
            main.postDelayed(() -> { if (page != null) { page.requestFocus(); ((InputMethodManager) getSystemService(Context.INPUT_METHOD_SERVICE)).showSoftInput(page, 0); } }, 120);
        }
        @JavascriptInterface public void exit() { main.post(MainActivity.this::finish); }

        /** From 0 to 100, or -1 where the TV leaves it to a receiver. */
        @JavascriptInterface public int getVolume() { return audio.isVolumeFixed() ? -1 : Math.round(audio.getStreamVolume(AudioManager.STREAM_MUSIC) * 100f / most()); }
        @JavascriptInterface public void setVolume(int to) { audio.setStreamVolume(AudioManager.STREAM_MUSIC, Math.round(to * most() / 100f), AudioManager.FLAG_SHOW_UI); }
        @JavascriptInterface public void stepVolume(int way) { audio.adjustStreamVolume(AudioManager.STREAM_MUSIC, way > 0 ? AudioManager.ADJUST_RAISE : AudioManager.ADJUST_LOWER, AudioManager.FLAG_SHOW_UI); }
        @JavascriptInterface public boolean isMute() { return audio.isStreamMute(AudioManager.STREAM_MUSIC); }
        @JavascriptInterface public void setMute(boolean is) { audio.adjustStreamVolume(AudioManager.STREAM_MUSIC, is ? AudioManager.ADJUST_MUTE : AudioManager.ADJUST_UNMUTE, AudioManager.FLAG_SHOW_UI); }
        private int most() { return Math.max(1, audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)); }
    }
}
