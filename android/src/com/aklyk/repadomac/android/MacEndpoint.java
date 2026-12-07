package com.aklyk.repadomac.android;

import java.util.Locale;
import java.util.Objects;

final class MacEndpoint {
    private static final int DEFAULT_PORT = 19778;
    final String host;
    final int port;

    MacEndpoint(String host, int port) {
        this.host = host.toLowerCase(Locale.ROOT);
        this.port = port;
    }

    static MacEndpoint parse(String address) {
        if (address == null) return null;
        String[] parts = address.trim().split(":", -1);
        if (parts.length > 2 || !parts[0].matches("[A-Za-z0-9][A-Za-z0-9.-]{0,252}")) return null;
        int port = DEFAULT_PORT;
        if (parts.length == 2) {
            if (!parts[1].matches("[0-9]{1,5}")) return null;
            port = Integer.parseInt(parts[1]);
            if (port < 1 || port > 65535) return null;
        }
        return new MacEndpoint(parts[0], port);
    }

    @Override public boolean equals(Object other) {
        if (!(other instanceof MacEndpoint)) return false;
        MacEndpoint endpoint = (MacEndpoint) other;
        return port == endpoint.port && host.equals(endpoint.host);
    }

    @Override public int hashCode() { return Objects.hash(host, port); }

    @Override public String toString() { return port == DEFAULT_PORT ? host : host + ":" + port; }
}
