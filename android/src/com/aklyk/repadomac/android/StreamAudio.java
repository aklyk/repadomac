package com.aklyk.repadomac.android;

import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioTimestamp;
import android.media.AudioTrack;
import android.os.Process;
import android.util.Log;
import java.io.Closeable;
import java.nio.ByteBuffer;
import java.util.concurrent.ArrayBlockingQueue;

/** Plays the Mac's 24 kHz mono PCM and publishes the playback clock for timed pictures. */
final class StreamAudio implements Closeable {
    private static final int RATE = 24_000;
    private static final int MAX_FRAMES = 4_096;
    private static final long NS_PER_SECOND = 1_000_000_000L;

    private static final class Clock {
        final int timestamp;
        final long nanoTime;

        Clock(int timestamp, long nanoTime) {
            this.timestamp = timestamp;
            this.nanoTime = nanoTime;
        }
    }

    private final int primingFrames;
    private final ArrayBlockingQueue<byte[]> packets = new ArrayBlockingQueue<>(8);
    private final Thread worker = new Thread(this::play, "repadomac-pcm");
    private volatile Clock clock;
    private volatile boolean closed;

    StreamAudio(boolean wifi) {
        primingFrames = RATE * (wifi ? 70 : 40) / 1_000;
        worker.start();
    }

    void receive(byte[] packet) {
        if (closed || packet.length <= 4 || packet.length > 4 + 2 * MAX_FRAMES || (packet.length & 1) != 0) return;
        if (!packets.offer(packet)) {
            packets.clear();
            packets.offer(packet);
        }
    }

    long videoTime(int timestamp) {
        Clock current = clock;
        if (current == null || System.nanoTime() - current.nanoTime > 250_000_000L) return 0;
        int ticks = timestamp - current.timestamp;
        return current.nanoTime + ticks * NS_PER_SECOND / RATE;
    }

    @Override public void close() {
        closed = true;
        clock = null;
        packets.clear();
        worker.interrupt();
    }

    private void play() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO);
        AudioTrack track = null;
        try {
            int minimum = AudioTrack.getMinBufferSize(RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT);
            if (minimum <= 0) throw new IllegalStateException("PCM format unavailable");
            track = new AudioTrack.Builder()
                .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(RATE).setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                .setTransferMode(AudioTrack.MODE_STREAM)
                .setBufferSizeInBytes(Math.max(minimum, primingFrames * 4))
                .build();
            if (track.getState() != AudioTrack.STATE_INITIALIZED) throw new IllegalStateException("Audio output unavailable");
            render(track);
        } catch (InterruptedException stopped) {
            Thread.currentThread().interrupt();
        } catch (RuntimeException error) {
            if (!closed) Log.w(StreamViewer.TAG, "PCM playback unavailable", error);
        } finally {
            clock = null;
            if (track != null) track.release();
        }
    }

    private void render(AudioTrack track) throws InterruptedException {
        AudioTimestamp playback = new AudioTimestamp();
        boolean playing = false;
        int origin = 0, expected = 0;
        long written = 0;
        int underruns = track.getUnderrunCount();
        while (!closed) {
            byte[] packet = packets.take();
            int timestamp = ByteBuffer.wrap(packet).getInt();
            int gap = timestamp - expected;
            int currentUnderruns = track.getUnderrunCount();
            if (written == 0 || gap < -RATE / 20 || gap > RATE / 20 || currentUnderruns != underruns) {
                if (playing) track.pause();
                track.flush();
                clock = null;
                origin = timestamp;
                written = 0;
                playing = false;
            }
            underruns = currentUnderruns;
            expected = timestamp + (packet.length - 4) / 2;
            int offset = 4;
            while (offset < packet.length && !closed) {
                int count = track.write(packet, offset, packet.length - offset, AudioTrack.WRITE_NON_BLOCKING);
                if (count < 0) throw new IllegalStateException("AudioTrack write failed: " + count);
                offset += count;
                written += count / 2;
                if (!playing && (written >= primingFrames || count == 0)) {
                    track.play();
                    playing = true;
                }
                if (count == 0) Thread.sleep(3);
            }
            if (playing && track.getTimestamp(playback)) {
                clock = new Clock(origin + (int) playback.framePosition, playback.nanoTime);
            }
        }
    }
}
