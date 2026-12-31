package dev.moulik.bloom.tv;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.Gravity;
import android.view.SurfaceView;
import android.widget.FrameLayout;
import androidx.annotation.OptIn;
import androidx.media3.common.AudioAttributes;
import androidx.media3.common.C;
import androidx.media3.common.Format;
import androidx.media3.common.MediaItem;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.Player;
import androidx.media3.common.TrackSelectionOverride;
import androidx.media3.common.Tracks;
import androidx.media3.common.VideoSize;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.datasource.DefaultDataSource;
import androidx.media3.datasource.DefaultHttpDataSource;
import androidx.media3.exoplayer.DefaultRenderersFactory;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.ForwardingAudioSink;
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.MissingResourceException;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** The one video there is. All of it runs on the main thread, except asking where the video is. */
@OptIn(markerClass = UnstableApi.class)
final class Film implements Player.Listener {
    interface Listener { void hear(int id, String news); }

    private final Context context;
    private final FrameLayout root;
    private final SurfaceView screen;
    private final Listener listener;
    private final Handler main = new Handler(Looper.getMainLooper());
    private ExoPlayer player;
    private int id, serial;
    private boolean isAsleep;
    private String picture = "Fit";
    private volatile long audioDelayUs;

    /** Where it was, when that was, and whether it's moving. The page asks many times a second, from its own thread. */
    private static final class Place { final int id; final long at, when; final float rate; Place(int id, long at, float rate) { this.id = id; this.at = at; this.rate = rate; when = SystemClock.elapsedRealtime(); } }
    private volatile Place place = new Place(0, 0, 0);
    private final Runnable look = new Runnable() { @Override public void run() { if (player != null) { mark(); main.postDelayed(this, 250); } } };

    Film(Context context, FrameLayout root, SurfaceView screen, Listener listener) { this.context = context; this.root = root; this.screen = screen; this.listener = listener; }

    void open(int id, String url, long start) {
        close();
        this.id = id;
        serial = 0;
        picture = "Fit";
        audioDelayUs = 0;
        DefaultHttpDataSource.Factory http = new DefaultHttpDataSource.Factory().setAllowCrossProtocolRedirects(true).setConnectTimeoutMs(15000).setReadTimeoutMs(30000);
        // The audio sink is the playback clock. Advance the picture against it to
        // hear the sound later, without modifying the samples sent to a receiver.
        DefaultRenderersFactory renderers = new DefaultRenderersFactory(context) {
            @Override protected AudioSink buildAudioSink(Context context, boolean floatOutput, boolean playbackParams) {
                return new ForwardingAudioSink(super.buildAudioSink(context, floatOutput, playbackParams)) {
                    @Override public long getCurrentPositionUs(boolean ended) {
                        long position = super.getCurrentPositionUs(ended);
                        return position == CURRENT_POSITION_NOT_SET ? position : position + audioDelayUs;
                    }
                };
            }
        };
        player = new ExoPlayer.Builder(context, renderers.setEnableDecoderFallback(true))
            .setMediaSourceFactory(new DefaultMediaSourceFactory(new DefaultDataSource.Factory(context, http)))
            .setAudioAttributes(new AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(), true)
            .build();
        // The page draws the subtitles.
        player.setTrackSelectionParameters(player.getTrackSelectionParameters().buildUpon().setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true).build());
        player.setVideoSurfaceView(screen);
        player.addListener(this);
        if (start > 0) player.setMediaItem(MediaItem.fromUri(url), start); else player.setMediaItem(MediaItem.fromUri(url));
        mark();
        if (!isAsleep) player.prepare();
        main.postDelayed(look, 250);
    }
    void play(int id, boolean is) { if (player != null && id == this.id) player.setPlayWhenReady(is); }
    void speed(int id, float rate) {
        if (player == null || id != this.id || !(rate >= 0.25f && rate <= 4f)) return;
        player.setPlaybackSpeed(rate);
        mark();
    }
    void audioDelay(int id, double seconds) {
        if (player != null && id == this.id && Math.abs(seconds) <= 5) audioDelayUs = Math.round(seconds * 1000000);
    }
    void picture(int id, String mode) {
        if (player == null || id != this.id) return;
        picture = mode;
        onVideoSizeChanged(player.getVideoSize());
    }
    void seek(int id, int serial, long to) {
        if (player == null || id != this.id) return;
        this.serial = serial;
        int before = player.getPlaybackState();
        player.seekTo(to);
        mark();
        // Nothing more would come of it when the player had no need to load anything.
        if (before == Player.STATE_READY && player.getPlaybackState() == Player.STATE_READY) tell("ready", null);
    }
    void close(int id) { if (id == this.id) close(); }
    void close() {
        main.removeCallbacks(look);
        ExoPlayer old = player;
        player = null;
        if (old != null) { old.removeListener(this); old.release(); }
    }
    void sleep() { isAsleep = true; if (player != null) { mark(); player.stop(); } }
    void wake() { if (isAsleep && player != null) player.prepare(); isAsleep = false; }

    double position(int id) {
        Place now = place;
        if (now.id != id) return 0;
        return now.at + (SystemClock.elapsedRealtime() - now.when) * (double) now.rate;
    }
    private void mark() { if (player != null) place = new Place(id, player.getCurrentPosition(), player.isPlaying() ? player.getPlaybackParameters().speed : 0); }

    private List<Tracks.Group> sounds() {
        List<Tracks.Group> list = new ArrayList<>();
        if (player != null) for (Tracks.Group group : player.getCurrentTracks().getGroups()) if (group.getType() == C.TRACK_TYPE_AUDIO) list.add(group);
        return list;
    }
    void pickAudio(int id, int at) {
        List<Tracks.Group> list = sounds();
        if (player == null || id != this.id || at >= list.size()) return;
        player.setTrackSelectionParameters(player.getTrackSelectionParameters().buildUpon().setOverrideForType(new TrackSelectionOverride(list.get(at).getMediaTrackGroup(), 0)).build());
    }

    @Override public void onPlaybackStateChanged(int state) {
        mark();
        if (state == Player.STATE_READY) tell("ready", null);
        else if (state == Player.STATE_BUFFERING) tell("waiting", null);
        else if (state == Player.STATE_ENDED) tell("ended", null);
    }
    @Override public void onIsPlayingChanged(boolean is) { mark(); if (is) tell("playing", null); }
    @Override public void onPositionDiscontinuity(Player.PositionInfo from, Player.PositionInfo to, int reason) { mark(); }
    @Override public void onTracksChanged(Tracks tracks) { tell("tracks", null); }
    @Override public void onPlayerError(PlaybackException error) {
        if (error.errorCode == PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW) { player.seekToDefaultPosition(); player.prepare(); return; }
        tell("error", error.getErrorCodeName());
    }
    /** Fit and Fill keep the picture's shape. Fill lets the edges go off screen. */
    @Override public void onVideoSizeChanged(VideoSize size) {
        if (size.width == 0 || size.height == 0 || root.getWidth() == 0) return;
        float shape = size.width * size.pixelWidthHeightRatio / size.height, all = (float) root.getWidth() / root.getHeight();
        boolean byWidth = "Fill".equals(picture) ? shape < all : shape >= all;
        int width = byWidth || "Stretch".equals(picture) ? root.getWidth() : Math.round(root.getHeight() * shape);
        int height = !byWidth || "Stretch".equals(picture) ? root.getHeight() : Math.round(root.getWidth() / shape);
        screen.setLayoutParams(new FrameLayout.LayoutParams(width, height, Gravity.CENTER));
    }

    /** The player shortens “spa” to “es”, and Jellyfin has the long one. */
    private static String language(String code) {
        if (code == null) return "";
        try { return Locale.forLanguageTag(code).getISO3Language(); } catch (MissingResourceException e) { return code; }
    }
    private void tell(String name, String words) {
        try {
            JSONObject news = new JSONObject().put("name", name).put("serial", serial);
            if (words != null) news.put("words", words);
            if (player != null && player.getDuration() != C.TIME_UNSET) news.put("duration", player.getDuration());
            if (name.equals("ready") || name.equals("tracks")) {
                JSONArray list = new JSONArray();
                for (Tracks.Group group : sounds()) { Format format = group.getTrackFormat(0); list.put(new JSONObject().put("language", language(format.language)).put("enabled", group.isSelected())); }
                news.put("tracks", list);
            }
            listener.hear(id, news.toString());
        } catch (JSONException e) { throw new IllegalStateException(e); }
    }
}
