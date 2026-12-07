package com.aklyk.repadomac.android;

import android.content.Context;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Handler;
import android.os.Looper;
import java.net.Inet4Address;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Consumer;

/** Publishes Bonjour addresses. The stream handshake authenticates the paired Mac. */
final class MacDiscovery implements NsdManager.DiscoveryListener {
    private static final String SERVICE = "_ips-h264._tcp.";
    private final NsdManager manager;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final Consumer<List<MacEndpoint>> publish;
    private final Map<String, NsdServiceInfo> services = new LinkedHashMap<>();
    private final Map<String, MacEndpoint> resolved = new LinkedHashMap<>();
    private final ArrayDeque<NsdServiceInfo> pending = new ArrayDeque<>();
    private boolean running;
    private boolean resolving;
    private boolean closed;

    MacDiscovery(Context context, Consumer<List<MacEndpoint>> publish) {
        manager = context.getSystemService(NsdManager.class);
        this.publish = publish;
    }

    void start() {
        if (manager == null || running || closed) return;
        manager.discoverServices(SERVICE, NsdManager.PROTOCOL_DNS_SD, this);
        running = true;
    }

    void stop() {
        closed = true;
        ui.removeCallbacksAndMessages(null);
        if (running) {
            try { manager.stopServiceDiscovery(this); }
            catch (IllegalArgumentException alreadyStopped) {
                // Android may already have removed the listener after a discovery failure.
            }
        }
        running = false;
    }

    @Override public void onDiscoveryStarted(String type) {}
    @Override public void onDiscoveryStopped(String type) {}
    @Override public void onStopDiscoveryFailed(String type, int error) {}
    @Override public void onStartDiscoveryFailed(String type, int error) {
        ui.post(() -> {
            running = false;
            if (!closed) ui.postDelayed(this::start, 3_000);
        });
    }

    @Override public void onServiceFound(NsdServiceInfo service) {
        ui.post(() -> {
            if (closed) return;
            String name = service.getServiceName();
            if (services.containsKey(name)) return;
            services.put(name, service);
            pending.addLast(service);
            resolveNext();
        });
    }

    @Override public void onServiceLost(NsdServiceInfo service) {
        ui.post(() -> {
            if (closed) return;
            String name = service.getServiceName();
            services.remove(name);
            if (resolved.remove(name) != null) publish.accept(new ArrayList<>(resolved.values()));
        });
    }

    private void resolveNext() {
        if (closed || resolving || pending.isEmpty()) return;
        NsdServiceInfo service = pending.removeFirst();
        String name = service.getServiceName();
        if (services.get(name) != service) {
            resolveNext();
            return;
        }
        resolving = true;
        manager.resolveService(service, new NsdManager.ResolveListener() {
            @Override public void onResolveFailed(NsdServiceInfo ignored, int error) {
                ui.post(() -> {
                    if (closed) return;
                    resolving = false;
                    ui.postDelayed(() -> {
                        if (!closed && services.get(name) == service) {
                            pending.addLast(service);
                            resolveNext();
                        }
                    }, 3_000);
                    resolveNext();
                });
            }

            @Override public void onServiceResolved(NsdServiceInfo info) {
                ui.post(() -> {
                    if (closed) return;
                    resolving = false;
                    if (services.get(name) == service && info.getHost() instanceof Inet4Address && info.getPort() > 0) {
                        resolved.put(name, new MacEndpoint(info.getHost().getHostAddress(), info.getPort()));
                        publish.accept(new ArrayList<>(resolved.values()));
                    }
                    resolveNext();
                });
            }
        });
    }
}
