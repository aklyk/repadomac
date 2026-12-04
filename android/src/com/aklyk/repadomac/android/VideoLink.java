package com.aklyk.repadomac.android;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.Mac;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;

final class VideoLink {
    static final int MAX_RECORD = 1_000_005;
    static final int WIFI_PORT = 19780;
    static final byte[] EMPTY = new byte[0];
    private static final int IV_BYTES = 16;
    private static final int TAG_BYTES = 32;
    private static final SecureRandom RANDOM = new SecureRandom();

    static final class Record {
        final int type;
        final byte[] data;

        Record(int type, byte[] data) {
            this.type = type;
            this.data = data;
        }

        String text() { return new String(data, StandardCharsets.US_ASCII); }
    }

    private final DataInputStream input;
    private final DataOutputStream output;
    private Channel channel;

    VideoLink(Socket socket) throws IOException {
        socket.setTcpNoDelay(true);
        input = new DataInputStream(new BufferedInputStream(socket.getInputStream(), 65_536));
        output = new DataOutputStream(new BufferedOutputStream(socket.getOutputStream()));
    }

    String[] pairUSB(String deviceId) throws IOException {
        send('I', ascii("2 " + deviceId));
        Record response = readRaw(256);
        String[] parts = response.text().split(" ", -1);
        if (response.type != 'J' || parts.length != 2 || !validHex(parts[0], 64)) {
            throw new IOException("Unexpected USB handshake");
        }
        return parts;
    }

    void authenticate(String deviceId, String storedKey) throws IOException {
        if (!validHex(storedKey, 64)) throw new IOException("Pair over USB first");
        try {
            byte[] key = new byte[32];
            for (int i = 0; i < key.length; i++) {
                key[i] = (byte) Integer.parseInt(storedKey.substring(i * 2, i * 2 + 2), 16);
            }
            byte[] random = new byte[16];
            RANDOM.nextBytes(random);
            String clientNonce = hex(random);
            send('Q', ascii("2 " + deviceId + " " + clientNonce));
            Record challenge = readRaw(256);
            String[] parts = challenge.text().split(" ", -1);
            if (challenge.type != 'P' || parts.length != 2 || !validHex(parts[0], 32)
                    || !validHex(parts[1], 64)) {
                throw new IOException("Unexpected Wi-Fi handshake");
            }
            String nonces = ":" + clientNonce + ":" + parts[0];
            byte[] serverProof = ascii(hex(mac(key).doFinal(ascii("ips-h264/2/server" + nonces))));
            if (!MessageDigest.isEqual(serverProof, ascii(parts[1]))) {
                throw new IOException("Mac could not be authenticated");
            }
            send('B', ascii(hex(mac(key).doFinal(ascii("ips-h264/2/client" + nonces)))));
            channel = new Channel(key, nonces);
        } catch (GeneralSecurityException error) {
            throw new IOException("Could not initialize Wi-Fi encryption", error);
        }
    }

    Record receive() throws IOException {
        Record record = readRaw(MAX_RECORD + (channel == null ? 0 : 64));
        return channel == null ? record : channel.open(record);
    }

    synchronized void send(int type, byte[] data) throws IOException {
        if (channel != null) {
            data = channel.seal(type, data);
            type = 'E';
        }
        output.writeByte(type);
        output.writeInt(data.length);
        output.write(data);
        output.flush();
    }

    private Record readRaw(int limit) throws IOException {
        int type = input.readUnsignedByte();
        int size = input.readInt();
        if (size < 0 || size > limit) throw new IOException("Invalid record size");
        byte[] data = new byte[size];
        input.readFully(data);
        return new Record(type, data);
    }

    // Same per-direction keys and authenticated counters as the existing Mac/iPad transport.
    private static final class Channel {
        private final SecretKeySpec sendKey, receiveKey;
        private final Mac sendMac, receiveMac;
        private final Cipher encrypt, decrypt;
        private long outgoing, incoming;

        Channel(byte[] key, String nonces) throws GeneralSecurityException {
            Mac derive = mac(key);
            sendKey = new SecretKeySpec(derive.doFinal(ascii("ips-h264/2/ipad-aes" + nonces)), "AES");
            receiveKey = new SecretKeySpec(derive.doFinal(ascii("ips-h264/2/mac-aes" + nonces)), "AES");
            sendMac = mac(derive.doFinal(ascii("ips-h264/2/ipad-mac" + nonces)));
            receiveMac = mac(derive.doFinal(ascii("ips-h264/2/mac-mac" + nonces)));
            encrypt = Cipher.getInstance("AES/CBC/PKCS5Padding");
            decrypt = Cipher.getInstance("AES/CBC/PKCS5Padding");
        }

        byte[] seal(int type, byte[] data) throws IOException {
            try {
                byte[] iv = new byte[IV_BYTES];
                RANDOM.nextBytes(iv);
                encrypt.init(Cipher.ENCRYPT_MODE, sendKey, new IvParameterSpec(iv));
                byte[] plain = new byte[data.length + 1];
                plain[0] = (byte) type;
                System.arraycopy(data, 0, plain, 1, data.length);
                byte[] packet = new byte[IV_BYTES + encrypt.getOutputSize(plain.length) + TAG_BYTES];
                System.arraycopy(iv, 0, packet, 0, IV_BYTES);
                int length = IV_BYTES + encrypt.doFinal(plain, 0, plain.length, packet, IV_BYTES);
                byte[] tag = tag(sendMac, outgoing++, packet, length);
                System.arraycopy(tag, 0, packet, length, TAG_BYTES);
                return packet;
            } catch (GeneralSecurityException error) {
                throw new IOException("Could not seal Wi-Fi record", error);
            }
        }

        Record open(Record record) throws IOException {
            byte[] body = record.data;
            if (record.type != 'E' || body.length < 64 || body.length % 16 != 0) {
                throw new IOException("Invalid encrypted Wi-Fi record");
            }
            int length = body.length - TAG_BYTES;
            byte[] expected = tag(receiveMac, incoming, body, length);
            if (!MessageDigest.isEqual(expected, Arrays.copyOfRange(body, length, body.length))) {
                throw new IOException("Wi-Fi record failed authentication");
            }
            try {
                decrypt.init(Cipher.DECRYPT_MODE, receiveKey, new IvParameterSpec(body, 0, IV_BYTES));
                byte[] plain = decrypt.doFinal(body, IV_BYTES, length - IV_BYTES);
                if (plain.length == 0) throw new IOException("Missing Wi-Fi record type");
                incoming++;
                return new Record(plain[0] & 255, Arrays.copyOfRange(plain, 1, plain.length));
            } catch (GeneralSecurityException error) {
                throw new IOException("Could not open Wi-Fi record", error);
            }
        }
    }

    private static byte[] tag(Mac mac, long counter, byte[] data, int length) {
        mac.update(ByteBuffer.allocate(Long.BYTES).putLong(counter).array());
        mac.update(data, 0, length);
        return mac.doFinal();
    }

    private static Mac mac(byte[] key) throws GeneralSecurityException {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(key, "HmacSHA256"));
        return mac;
    }

    private static byte[] ascii(String text) { return text.getBytes(StandardCharsets.US_ASCII); }

    private static boolean validHex(String value, int length) {
        return value != null && value.length() == length && value.matches("[0-9a-f]+");
    }

    private static String hex(byte[] data) {
        StringBuilder text = new StringBuilder(data.length * 2);
        for (byte value : data) {
            text.append(Character.forDigit((value & 255) >>> 4, 16));
            text.append(Character.forDigit(value & 15, 16));
        }
        return text.toString();
    }
}
