package dev.moulik.bloom.tv;

import android.content.Context;
import android.hardware.display.DisplayManager;
import android.media.MediaCodecInfo;
import android.media.MediaCodecList;
import android.view.Display;
import androidx.annotation.OptIn;
import androidx.media3.common.AudioAttributes;
import androidx.media3.common.C;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.audio.AudioCapabilities;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.Locale;
import java.util.Set;
import org.json.JSONException;
import org.json.JSONObject;

/** What this TV plays by itself, in Jellyfin's names. */
@OptIn(markerClass = UnstableApi.class)
final class Abilities {
    private static final String[][] VIDEO = { { "video/avc", "h264" }, { "video/hevc", "hevc" }, { "video/x-vnd.on2.vp8", "vp8" }, { "video/x-vnd.on2.vp9", "vp9" }, { "video/av01", "av1" }, { "video/mpeg2", "mpeg2video" }, { "video/mp4v-es", "mpeg4" }, { "video/wvc1", "vc1" } };
    private static final String[][] AUDIO = { { "audio/mp4a-latm", "aac" }, { "audio/mpeg", "mp3" }, { "audio/mpeg-l2", "mp2" }, { "audio/vorbis", "vorbis" }, { "audio/opus", "opus" }, { "audio/flac", "flac" }, { "audio/ac3", "ac3" }, { "audio/eac3", "eac3" }, { "audio/vnd.dts", "dts,dca" }, { "audio/true-hd", "truehd" } };
    /** The list takes a while to go through, and never changes. */
    private static Set<String> decoders;

    private static synchronized Set<String> decoders() {
        if (decoders != null) return decoders;
        Set<String> all = new HashSet<>();
        for (MediaCodecInfo one : new MediaCodecList(MediaCodecList.REGULAR_CODECS).getCodecInfos()) if (!one.isEncoder()) for (String type : one.getSupportedTypes()) all.add(type.toLowerCase(Locale.ROOT));
        return decoders = all;
    }

    static String of(Context context) {
        Set<String> video = new LinkedHashSet<>(), audio = new LinkedHashSet<>();
        for (String[] one : VIDEO) if (decoders().contains(one[0])) video.add(one[1]);
        for (String[] one : AUDIO) if (decoders().contains(one[0])) audio.add(one[1]);
        // The player reads these itself.
        audio.add("pcm_s16le");
        audio.add("pcm_s24le");
        // A receiver or soundbar can come and go, so this is asked each time.
        AudioCapabilities outside = AudioCapabilities.getCapabilities(context, AudioAttributes.DEFAULT, null);
        if (outside.supportsEncoding(C.ENCODING_AC3)) audio.add("ac3");
        if (outside.supportsEncoding(C.ENCODING_E_AC3)) audio.add("eac3");
        if (outside.supportsEncoding(C.ENCODING_DTS)) audio.add("dts,dca");
        if (outside.supportsEncoding(C.ENCODING_DOLBY_TRUEHD)) audio.add("truehd");
        int width = 1920;
        Display display = ((DisplayManager) context.getSystemService(Context.DISPLAY_SERVICE)).getDisplay(Display.DEFAULT_DISPLAY);
        for (Display.Mode mode : display.getSupportedModes()) width = Math.max(width, mode.getPhysicalWidth());
        StringBuilder stream = new StringBuilder();
        for (String name : new String[] { "ac3", "eac3" }) if (audio.contains(name)) stream.append(name).append(',');
        try {
            return new JSONObject().put("video", String.join(",", video)).put("audio", String.join(",", audio)).put("width", width >= 3840 ? 3840 : 1920).put("streamAudio", stream + "aac,mp3").toString();
        } catch (JSONException e) { throw new IllegalStateException(e); }
    }
}
