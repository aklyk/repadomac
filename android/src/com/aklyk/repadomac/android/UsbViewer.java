package com.aklyk.repadomac.android;

import android.media.MediaCodec;
import android.media.MediaFormat;
import android.os.Handler;
import android.os.HandlerThread;
import android.util.Log;
import android.view.Surface;
import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.Locale;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.TimeUnit;

final class UsbViewer implements Closeable {
    static final String TAG = "RePadoMacBench";
    private static final int PORT = 19777;
    private static final int MAX_RECORD = 1_000_005;
    private static final String DECODER = "OMX.Nvidia.h264.decode";
    private static final byte[] START_CODE = {0, 0, 0, 1};

    interface Listener {
        void format(int width, int height);
        void stats(int width, int height, double fps);
        void status(String message);
    }

    private final Surface surface;
    private final String deviceId;
    private final Listener listener;
    private final Thread worker = new Thread(this::receive, "repadomac-usb");
    private volatile boolean closed;
    private volatile ServerSocket server;
    private volatile Socket connection;

    UsbViewer(Surface surface, String deviceId, Listener listener) {
        this.surface = surface;
        this.deviceId = deviceId;
        this.listener = listener;
    }

    void start() { worker.start(); }

    @Override public void close() {
        closed = true;
        closeQuietly(connection);
        closeQuietly(server);
        worker.interrupt();
    }

    private void receive() {
        try (ServerSocket listenerSocket = new ServerSocket()) {
            server = listenerSocket;
            listenerSocket.setReuseAddress(true);
            listenerSocket.bind(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), PORT));
            Log.i(TAG, "Waiting on loopback:" + PORT);
            while (!closed) {
                try (Socket peer = listenerSocket.accept()) {
                    connection = peer;
                    if (!closed) receiveSession(peer);
                } catch (EOFException ignored) {
                    Log.i(TAG, "USB peer disconnected");
                } catch (Exception failure) {
                    if (!closed) Log.w(TAG, "USB session ended", failure);
                } finally {
                    connection = null;
                    if (!closed) listener.status("Waiting for RePadoMac over USB");
                }
            }
        } catch (IOException failure) {
            if (!closed) {
                Log.e(TAG, "Could not listen on USB", failure);
                listener.status("Could not start USB listener");
            }
        } finally {
            server = null;
        }
    }

    private void receiveSession(Socket peer) throws IOException, InterruptedException {
        peer.setTcpNoDelay(true);
        DataInputStream input = new DataInputStream(new BufferedInputStream(peer.getInputStream(), 65_536));
        DataOutputStream output = new DataOutputStream(new BufferedOutputStream(peer.getOutputStream()));
        byte[] greeting = ("2 " + deviceId).getBytes(StandardCharsets.US_ASCII);
        output.writeByte('I');
        output.writeInt(greeting.length);
        output.write(greeting);
        output.flush();
        Decoder decoder = null;
        boolean ready = false;
        boolean haveKeyframe = false;
        try {
            while (!closed) {
                int type = input.readUnsignedByte();
                int size = input.readInt();
                if (size < 0 || size > MAX_RECORD) throw new IOException("Invalid record size");
                byte[] body = new byte[size];
                input.readFully(body);
                if (!ready) {
                    if (type != 'J') throw new IOException("Unexpected USB handshake");
                    ready = true;
                } else if (type == 'H') {
                    if (decoder != null) decoder.close();
                    decoder = new Decoder(peer, output, new VideoFormat(body));
                    haveKeyframe = false;
                } else if (type == 'V' && size > 5 && decoder != null) {
                    ByteBuffer payload = ByteBuffer.wrap(body);
                    int sequence = payload.getInt();
                    int flags = payload.get() & 255;
                    int offset = (flags & 2) != 0 ? 13 : 5;
                    if (size <= offset) throw new IOException("Empty video sample");
                    if (!haveKeyframe && (flags & 1) == 0) {
                        acknowledge(output, sequence);
                        continue;
                    }
                    haveKeyframe = true;
                    decoder.receive(new Frame(body, offset, sequence, (flags & 1) != 0));
                }
            }
        } finally {
            if (decoder != null) decoder.close();
        }
    }

    private static void acknowledge(DataOutputStream output, int sequence) throws IOException {
        synchronized (output) {
            output.writeByte('A');
            output.writeInt(4);
            output.writeInt(sequence);
            output.flush();
        }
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
        private final DataOutputStream output;
        private final VideoFormat format;
        private final HandlerThread codecThread = new HandlerThread("repadomac-decoder");
        private final Handler handler;
        private final MediaCodec codec;
        private final ArrayBlockingQueue<Frame> frames = new ArrayBlockingQueue<>(8);
        private final ArrayDeque<Integer> buffers = new ArrayDeque<>();
        private volatile boolean stopped;
        private long submitted, decoded, rendered, bytes, renderDelayUs;
        private long intervalStartNs = System.nanoTime();
        private long lastPts;

        Decoder(Socket peer, DataOutputStream output, VideoFormat format) throws IOException {
            this.peer = peer;
            this.output = output;
            this.format = format;
            codec = MediaCodec.createByCodecName(DECODER);
            codecThread.start();
            handler = new Handler(codecThread.getLooper());
            try {
                MediaFormat video = MediaFormat.createVideoFormat("video/avc", format.width, format.height);
                video.setByteBuffer("csd-0", format.sps);
                video.setByteBuffer("csd-1", format.pps);
                video.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, MAX_RECORD + 64);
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
                listener.format(format.width, format.height);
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
                    acknowledge(output, frame.sequence);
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
            listener.stats(format.width, format.height, fps);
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
