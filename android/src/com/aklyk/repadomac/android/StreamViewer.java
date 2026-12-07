package com.aklyk.repadomac.android;

import android.content.SharedPreferences;
import android.media.MediaCodec;
import android.media.MediaFormat;
import android.os.Handler;
import android.os.HandlerThread;
import android.util.Log;
import android.view.Surface;
import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.EOFException;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.Locale;
import java.util.Objects;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

final class StreamViewer implements Closeable {
    static final String TAG = "RePadoMacBench";
    static final String PAIRING_KEY = "pairingKey";
    static final String PAIRED_HOST = "pairedHost";
    private static final int PORT = 19777;
    private static final String DECODER = "OMX.Nvidia.h264.decode";
    private static final byte[] START_CODE = {0, 0, 0, 1};

    interface Listener {
        void format(int width, int height, boolean wifi);
        void stats(int width, int height, double fps, boolean wifi);
        void status(String message);
    }

    private final Surface surface;
    private final String deviceId;
    private final SharedPreferences preferences;
    private final Listener listener;
    private final Thread worker = new Thread(this::receive, "repadomac-stream");
    private final ThreadPoolExecutor controlWriter = new ThreadPoolExecutor(1, 1, 0, TimeUnit.MILLISECONDS,
        new ArrayBlockingQueue<>(64), task -> new Thread(task, "repadomac-input"));
    private volatile boolean closed;
    private volatile String wifiHost;
    private volatile Controls controls;
    private ServerSocket server;
    private Socket connection;

    StreamViewer(Surface surface, String deviceId, SharedPreferences preferences, String wifiHost, Listener listener) {
        this.surface = surface;
        this.deviceId = deviceId;
        this.preferences = preferences;
        this.wifiHost = wifiHost;
        this.listener = listener;
    }

    void start() { worker.start(); }

    void sendControl(int kind, byte[] payload) {
        Controls target = controls;
        if (target == null) return;
        try {
            controlWriter.execute(() -> {
                if (controls != target) return;
                try {
                    target.link.send(kind, payload);
                } catch (IOException failure) {
                    closeQuietly(target.peer);
                }
            });
        } catch (RejectedExecutionException full) {
            // End the session to let the Mac release any button already held.
            closeQuietly(target.peer);
        }
    }

    synchronized void selectHost(String host) {
        if (closed || Objects.equals(wifiHost, host)) return;
        wifiHost = host;
        controls = null;
        closeQuietly(connection);
        closeQuietly(server);
    }

    @Override public synchronized void close() {
        closed = true;
        controls = null;
        closeQuietly(connection);
        closeQuietly(server);
        worker.interrupt();
        controlWriter.shutdownNow();
    }

    private static final class Controls {
        final Socket peer;
        final VideoLink link;

        Controls(Socket peer, VideoLink link) {
            this.peer = peer;
            this.link = link;
        }
    }

    private void receive() {
        while (!closed) {
            String host = wifiHost;
            boolean wifi = host != null;
            String label = wifi ? "Wi-Fi" : "USB";
            listener.status("Waiting for RePadoMac over " + label);
            try (Socket peer = wifi ? new Socket() : acceptUSB()) {
                synchronized (this) {
                    if (closed || !Objects.equals(wifiHost, host)) continue;
                    connection = peer;
                }
                if (wifi) peer.connect(new InetSocketAddress(host, VideoLink.WIFI_PORT), 3_000);
                peer.setSoTimeout(8_000);
                receiveSession(peer, wifi);
            } catch (EOFException ignored) {
                if (!closed) Log.i(TAG, label + " peer disconnected");
            } catch (InterruptedException stopped) {
                Thread.currentThread().interrupt();
                return;
            } catch (IOException | RuntimeException error) {
                if (!closed && Objects.equals(wifiHost, host)) {
                    Log.w(TAG, label + " session ended", error);
                }
            } finally {
                synchronized (this) { connection = null; }
            }
            if (!closed && Objects.equals(wifiHost, host)) {
                try { Thread.sleep(wifi ? 1_000 : 200); }
                catch (InterruptedException stopped) { Thread.currentThread().interrupt(); return; }
            }
        }
    }

    private Socket acceptUSB() throws IOException {
        try (ServerSocket listenerSocket = new ServerSocket()) {
            synchronized (this) {
                if (closed || wifiHost != null) throw new IOException("USB session cancelled");
                server = listenerSocket;
            }
            listenerSocket.setReuseAddress(true);
            listenerSocket.bind(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), PORT));
            Log.i(TAG, "Waiting on loopback:" + PORT);
            return listenerSocket.accept();
        } finally {
            synchronized (this) { server = null; }
        }
    }

    private void receiveSession(Socket peer, boolean wifi) throws IOException, InterruptedException {
        VideoLink link = new VideoLink(peer);
        if (wifi) {
            link.authenticate(deviceId, preferences.getString(PAIRING_KEY, null));
            Log.i(TAG, "Authenticated Mac over Wi-Fi");
        } else {
            String[] pairing = link.pairUSB(deviceId);
            SharedPreferences.Editor editor = preferences.edit().putString(PAIRING_KEY, pairing[0]);
            if (!pairing[1].equals("-")) editor.putString(PAIRED_HOST, pairing[1]);
            editor.apply();
        }
        link.send('c', new byte[]{1});
        synchronized (this) {
            if (closed || peer.isClosed()) return;
            controls = new Controls(peer, link);
        }
        Decoder decoder = null;
        byte[] configuration = null;
        boolean haveKeyframe = false;
        try {
            while (!closed) {
                VideoLink.Record record = link.receive();
                byte[] body = record.data;
                int size = body.length;
                if (record.type == 'N') {
                    link.send('N', VideoLink.EMPTY);
                } else if (record.type == 'H') {
                    if (decoder == null || !Arrays.equals(body, configuration)) {
                        if (decoder != null) decoder.close();
                        decoder = new Decoder(peer, link, new VideoFormat(body), wifi);
                        configuration = body;
                    }
                    haveKeyframe = false;
                } else if (record.type == 'V' && size > 5 && decoder != null) {
                    ByteBuffer payload = ByteBuffer.wrap(body);
                    int sequence = payload.getInt();
                    int flags = payload.get() & 255;
                    int offset = (flags & 2) != 0 ? 13 : 5;
                    if (size <= offset) throw new IOException("Empty video sample");
                    if (!haveKeyframe && (flags & 1) == 0) {
                        acknowledge(link, sequence);
                        continue;
                    }
                    haveKeyframe = true;
                    decoder.receive(new Frame(body, offset, sequence, (flags & 1) != 0));
                }
            }
        } finally {
            controls = null;
            if (decoder != null) decoder.close();
        }
    }

    private static void acknowledge(VideoLink link, int sequence) throws IOException {
        link.send('A', ByteBuffer.allocate(Integer.BYTES).putInt(sequence).array());
    }

    private static void closeQuietly(Closeable resource) {
        if (resource != null) {
            try { resource.close(); } catch (IOException ignored) {}
        }
    }

    private static final class Frame {
        final byte[] data;
        final int offset, sequence;
        final boolean keyframe;
        final long receivedUs = System.nanoTime() / 1_000L;

        Frame(byte[] data, int offset, int sequence, boolean keyframe) {
            this.data = data;
            this.offset = offset;
            this.sequence = sequence;
            this.keyframe = keyframe;
        }
    }

    private static final class VideoFormat {
        final int width, height, lengthBytes;
        final ByteBuffer sps, pps;

        VideoFormat(byte[] config) throws IOException {
            if (config.length < 11 || config[4] != 1) throw new IOException("Invalid AVC configuration");
            ByteBuffer reader = ByteBuffer.wrap(config);
            width = reader.getShort() & 65535;
            height = reader.getShort() & 65535;
            if (width < 64 || height < 64 || width > 2048 || height > 1536) {
                throw new IOException("Unsupported frame size");
            }
            reader.position(8);
            lengthBytes = (reader.get() & 3) + 1;
            sps = parameterSets(reader, reader.get() & 31);
            if (!reader.hasRemaining()) throw new IOException("AVC PPS is missing");
            pps = parameterSets(reader, reader.get() & 255);
        }

        private static ByteBuffer parameterSets(ByteBuffer data, int count) throws IOException {
            if (count < 1) throw new IOException("AVC parameter sets are missing");
            ByteArrayOutputStream nalUnits = new ByteArrayOutputStream();
            for (int i = 0; i < count; i++) {
                if (data.remaining() < 2) throw new IOException("Truncated AVC configuration");
                int length = data.getShort() & 65535;
                if (length == 0 || length > data.remaining()) throw new IOException("Invalid AVC parameter size");
                byte[] bytes = new byte[length];
                data.get(bytes);
                nalUnits.write(START_CODE, 0, START_CODE.length);
                nalUnits.write(bytes, 0, bytes.length);
            }
            return ByteBuffer.wrap(nalUnits.toByteArray());
        }

        void copySample(Frame frame, ByteBuffer out) throws IOException {
            ByteBuffer in = ByteBuffer.wrap(frame.data, frame.offset, frame.data.length - frame.offset);
            while (in.hasRemaining()) {
                if (in.remaining() < lengthBytes) throw new IOException("Truncated AVC sample");
                int length = 0;
                for (int i = 0; i < lengthBytes; i++) length = (length << 8) | (in.get() & 255);
                if (length <= 0 || length > in.remaining() || out.remaining() < 4 + length) {
                    throw new IOException("Invalid AVC NAL size");
                }
                out.put(START_CODE);
                out.put(frame.data, in.position(), length);
                in.position(in.position() + length);
            }
        }
    }

    private final class Decoder implements Closeable {
        private final Socket peer;
        private final VideoLink link;
        private final VideoFormat format;
        private final boolean wifi;
        private final HandlerThread codecThread = new HandlerThread("repadomac-decoder");
        private final Handler handler;
        private final MediaCodec codec;
        private final ArrayBlockingQueue<Frame> frames = new ArrayBlockingQueue<>(8);
        private final ArrayDeque<Integer> buffers = new ArrayDeque<>();
        private volatile boolean stopped;
        private long submitted, decoded, rendered, bytes, renderDelayUs;
        private long intervalStartNs = System.nanoTime();
        private long lastPts;

        Decoder(Socket peer, VideoLink link, VideoFormat format, boolean wifi) throws IOException {
            this.peer = peer;
            this.link = link;
            this.format = format;
            this.wifi = wifi;
            codec = MediaCodec.createByCodecName(DECODER);
            codecThread.start();
            handler = new Handler(codecThread.getLooper());
            try {
                MediaFormat video = MediaFormat.createVideoFormat("video/avc", format.width, format.height);
                video.setByteBuffer("csd-0", format.sps);
                video.setByteBuffer("csd-1", format.pps);
                video.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, VideoLink.MAX_RECORD + 64);
                codec.setCallback(new MediaCodec.Callback() {
                    @Override public void onInputBufferAvailable(MediaCodec current, int index) {
                        if (stopped) return;
                        buffers.addLast(index);
                        pump();
                    }

                    @Override public void onOutputBufferAvailable(MediaCodec current, int index,
                                                                  MediaCodec.BufferInfo info) {
                        if (stopped) return;
                        boolean picture = (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0;
                        if (picture) decoded++;
                        current.releaseOutputBuffer(index, picture);
                    }

                    @Override public void onError(MediaCodec current, MediaCodec.CodecException failure) {
                        fail(failure);
                    }

                    @Override public void onOutputFormatChanged(MediaCodec current, MediaFormat actual) {
                        Log.i(TAG, "Decoder output " + actual);
                    }
                }, handler);
                codec.configure(video, surface, null, 0);
                codec.setOnFrameRenderedListener((current, pts, timeNs) -> {
                    if (stopped) return;
                    rendered++;
                    renderDelayUs += Math.max(0, timeNs / 1_000L - pts);
                }, handler);
                codec.start();
                listener.format(format.width, format.height, wifi);
                Log.i(TAG, "Decoder " + codec.getName() + " " + format.width + "x" + format.height);
                handler.postDelayed(this::report, 1_000);
            } catch (RuntimeException failure) {
                close();
                throw failure;
            }
        }

        void receive(Frame frame) throws InterruptedException, IOException {
            if (stopped || !frames.offer(frame, 2, TimeUnit.SECONDS)) {
                throw new IOException("Decoder input stalled");
            }
            handler.post(this::pump);
        }

        private void pump() {
            while (!stopped && !buffers.isEmpty()) {
                Frame frame = frames.poll();
                if (frame == null) return;
                int index = buffers.removeFirst();
                try {
                    ByteBuffer buffer = codec.getInputBuffer(index);
                    if (buffer == null) throw new IOException("Missing AVC input buffer");
                    buffer.clear();
                    format.copySample(frame, buffer);
                    lastPts = Math.max(lastPts + 1, frame.receivedUs);
                    codec.queueInputBuffer(index, 0, buffer.position(), lastPts,
                        frame.keyframe ? MediaCodec.BUFFER_FLAG_KEY_FRAME : 0);
                    submitted++;
                    bytes += frame.data.length + 5;
                    acknowledge(link, frame.sequence);
                } catch (IOException | RuntimeException failure) {
                    fail(failure);
                    return;
                }
            }
        }

        private void report() {
            if (stopped) return;
            long now = System.nanoTime();
            double elapsed = (now - intervalStartNs) / 1e9;
            double fps = rendered / elapsed;
            double delay = rendered > 0 ? renderDelayUs / (double) rendered / 1_000 : 0;
            Log.i(TAG, String.format(Locale.US,
                "sample %dx%d seconds=%.3f submitted=%d decoded=%d rendered=%d fps=%.2f mbps=%.2f render_ms=%.2f",
                format.width, format.height, elapsed, submitted, decoded, rendered, fps, bytes * 8 / elapsed / 1e6, delay));
            listener.stats(format.width, format.height, fps, wifi);
            submitted = decoded = rendered = bytes = renderDelayUs = 0;
            intervalStartNs = now;
            handler.postDelayed(this::report, 1_000);
        }

        private void fail(Exception failure) {
            if (stopped) return;
            Log.e(TAG, "Decoder error", failure);
            closeQuietly(peer);
        }

        @Override public void close() {
            if (stopped) return;
            stopped = true;
            handler.removeCallbacksAndMessages(null);
            handler.post(codec::release);
            codecThread.quitSafely();
            try { codecThread.join(2_000); } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
            }
        }
    }
}
