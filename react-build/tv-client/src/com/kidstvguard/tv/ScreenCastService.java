package com.kidstvguard.tv;

import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.PixelFormat;
import android.hardware.display.DisplayManager;
import android.hardware.display.VirtualDisplay;
import android.media.Image;
import android.media.ImageReader;
import android.media.projection.MediaProjection;
import android.media.projection.MediaProjectionManager;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URLDecoder;
import java.nio.ByteBuffer;
import java.util.Calendar;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;

public class ScreenCastService extends Service {
    public static final String ACTION_START = "com.kidstvguard.tv.ACTION_START";
    public static final String ACTION_STOP = "com.kidstvguard.tv.ACTION_STOP";
    public static final String EXTRA_RESULT_CODE = "result_code";
    public static final String EXTRA_RESULT_DATA = "result_data";
    public static final int STREAM_PORT = 8080;

    public static final String BROADCAST_STATUS = "com.kidstvguard.tv.STATUS_UPDATE";
    public static final String EXTRA_STATUS = "status";
    public static final String EXTRA_TIMER_TEXT = "timer_text";
    public static final String EXTRA_AI_TEXT = "ai_text";
    public static final String EXTRA_MESSAGE = "message";

    private final AtomicBoolean running = new AtomicBoolean(false);
    private final AtomicReference<byte[]> latestJpeg = new AtomicReference<>(null);
    private final ExecutorService executor = Executors.newCachedThreadPool();
    private final Handler mainHandler = new Handler(Looper.getMainLooper());

    private MediaProjection mediaProjection;
    private VirtualDisplay virtualDisplay;
    private ImageReader imageReader;
    private ServerSocket serverSocket;

    private long sessionStartMs = 0L;
    private long timerEndMs = 0L;
    private boolean isLocked = false;
    private String lastMessage = "";
    private int safetyScore = 100;
    private String aiSummary = "AI Guard initialized";
    private int brightnessPct = 50;
    private int blueLightPct = 33;
    private int frameCount = 0;

    @Override
    public IBinder onBind(Intent intent) { return null; }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && ACTION_START.equals(intent.getAction())) {
            if (!running.getAndSet(true)) {
                sessionStartMs = System.currentTimeMillis();
                startForegroundNotif();
                int code = intent.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED);
                Intent data = intent.getParcelableExtra(EXTRA_RESULT_DATA);
                if (code == Activity.RESULT_OK && data != null) {
                    startProjection(code, data);
                }
                startHttpServer();
                startTimerLoop();
                broadcastUpdate("Streaming active on port " + STREAM_PORT);
            }
        } else if (intent != null && ACTION_STOP.equals(intent.getAction())) {
            stopAll();
        }
        return START_NOT_STICKY;
    }

    private void startForegroundNotif() {
        String channelId = "kidstvguard_cast";
        Notification.Builder nb;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel ch = new NotificationChannel(
                    channelId, "KidsTVGuard", NotificationManager.IMPORTANCE_LOW);
            NotificationManager nm = (NotificationManager) getSystemService(Context.NOTIFICATION_SERVICE);
            nm.createNotificationChannel(ch);
            nb = new Notification.Builder(this, channelId);
        } else {
            nb = new Notification.Builder(this);
        }
        Notification notif = nb
                .setContentTitle("KidsTVGuard TV Active")
                .setContentText("Screen guard & AI monitor on port " + STREAM_PORT)
                .setSmallIcon(android.R.drawable.ic_menu_view)
                .setOngoing(true)
                .build();
        startForeground(101, notif);
    }

    private void startProjection(int resultCode, Intent data) {
        MediaProjectionManager mpm = (MediaProjectionManager)
                getSystemService(Context.MEDIA_PROJECTION_SERVICE);
        mediaProjection = mpm.getMediaProjection(resultCode, data);
        final int w = 960, h = 540;
        int dpi = getResources().getDisplayMetrics().densityDpi;
        imageReader = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 2);
        virtualDisplay = mediaProjection.createVirtualDisplay(
                "KidsTVGuardDisplay", w, h, dpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                imageReader.getSurface(), null, mainHandler);

        imageReader.setOnImageAvailableListener(new ImageReader.OnImageAvailableListener() {
            @Override
            public void onImageAvailable(ImageReader reader) {
                Image img = reader.acquireLatestImage();
                if (img == null) return;
                try {
                    Image.Plane plane = img.getPlanes()[0];
                    ByteBuffer buf = plane.getBuffer();
                    int ps = plane.getPixelStride();
                    int rs = plane.getRowStride();
                    int pad = rs - ps * w;
                    Bitmap bmp = Bitmap.createBitmap(w + pad / ps, h, Bitmap.Config.ARGB_8888);
                    bmp.copyPixelsFromBuffer(buf);
                    Bitmap crop = Bitmap.createBitmap(bmp, 0, 0, w, h);
                    ByteArrayOutputStream out = new ByteArrayOutputStream();
                    crop.compress(Bitmap.CompressFormat.JPEG, 60, out);
                    latestJpeg.set(out.toByteArray());
                    frameCount++;
                    if (frameCount % 15 == 0) analyzeFrame(crop);
                    crop.recycle();
                    bmp.recycle();
                } catch (Exception ignored) {
                } finally {
                    img.close();
                }
            }
        }, mainHandler);
    }

    private void analyzeFrame(Bitmap bmp) {
        int stepX = Math.max(1, bmp.getWidth() / 24);
        int stepY = Math.max(1, bmp.getHeight() / 16);
        long r = 0, g = 0, b = 0, n = 0;
        for (int y = 0; y < bmp.getHeight(); y += stepY) {
            for (int x = 0; x < bmp.getWidth(); x += stepX) {
                int px = bmp.getPixel(x, y);
                r += Color.red(px);
                g += Color.green(px);
                b += Color.blue(px);
                n++;
            }
        }
        float ar = n > 0 ? (float) r / n : 0;
        float ag = n > 0 ? (float) g / n : 0;
        float ab = n > 0 ? (float) b / n : 0;
        float br = (0.299f * ar + 0.587f * ag + 0.114f * ab) / 255f;
        float bl = ab / (ar + ag + ab + 1f);
        brightnessPct = Math.round(br * 100);
        blueLightPct = Math.round(bl * 100);
        int mins = (int) ((System.currentTimeMillis() - sessionStartMs) / 60000L);
        int hour = Calendar.getInstance().get(Calendar.HOUR_OF_DAY);
        boolean bedtime = (hour >= 21 || hour < 6);
        String eye = (mins >= 45 || bl > 0.42f) ? "HIGH" : (mins >= 20 ? "MODERATE" : "LOW");
        safetyScore = Math.max(10, 100 - (bedtime ? 20 : 0) - ("HIGH".equals(eye) ? 20 : ("MODERATE".equals(eye) ? 10 : 0)));
        aiSummary = "Watched " + mins + "m • Eye-strain: " + eye + (bedtime ? " • Bedtime alert" : "");
        broadcastUpdate(isLocked ? "LOCKED by Parent/Timer" : "Streaming active on port " + STREAM_PORT);
    }

    private void startHttpServer() {
        executor.execute(new Runnable() {
            @Override
            public void run() {
                try {
                    serverSocket = new ServerSocket(STREAM_PORT);
                    while (running.get()) {
                        final Socket s = serverSocket.accept();
                        executor.execute(new Runnable() {
                            @Override
                            public void run() { handleClient(s); }
                        });
                    }
                } catch (Exception ignored) {}
            }
        });
    }

    private void handleClient(Socket s) {
        try {
            BufferedReader in = new BufferedReader(new InputStreamReader(s.getInputStream()));
            String req = in.readLine();
            if (req == null) return;
            String[] parts = req.split(" ");
            String path = parts.length >= 2 ? parts[1] : "/";
            OutputStream out = s.getOutputStream();
            if (path.startsWith("/stream")) {
                serveMjpeg(out);
            } else if (path.startsWith("/status")) {
                serveStatus(out);
            } else if (path.startsWith("/command")) {
                handleCommand(path, out);
            } else {
                sendText(out, "text/plain", "KidsTVGuard TV Server Running");
            }
        } catch (Exception ignored) {
        } finally {
            try { s.close(); } catch (Exception ignored) {}
        }
    }

    private void serveMjpeg(OutputStream out) throws Exception {
        out.write(("HTTP/1.1 200 OK\r\nCache-Control: no-cache\r\nConnection: close\r\n" +
                "Content-Type: multipart/x-mixed-replace; boundary=frame\r\n\r\n").getBytes());
        out.flush();
        while (running.get()) {
            byte[] jpeg = latestJpeg.get();
            if (jpeg != null) {
                out.write(("--frame\r\nContent-Type: image/jpeg\r\nContent-Length: " +
                        jpeg.length + "\r\n\r\n").getBytes());
                out.write(jpeg);
                out.write("\r\n".getBytes());
                out.flush();
            }
            Thread.sleep(150);
        }
    }

    private void serveStatus(OutputStream out) throws Exception {
        long rem = timerEndMs > 0 ? Math.max(0, (timerEndMs - System.currentTimeMillis()) / 1000L) : 0;
        String json = "{\"streaming\":" + running.get() +
                ",\"locked\":" + isLocked +
                ",\"timerRemainingSec\":" + rem +
                ",\"safetyScore\":" + safetyScore +
                ",\"brightnessPct\":" + brightnessPct +
                ",\"blueLightPct\":" + blueLightPct +
                ",\"summary\":\"" + esc(aiSummary) + "\"" +
                ",\"message\":\"" + esc(lastMessage) + "\"}";
        sendText(out, "application/json", json);
    }

    private void handleCommand(String path, OutputStream out) throws Exception {
        Map<String, String> params = new HashMap<>();
        int qIdx = path.indexOf('?');
        if (qIdx >= 0) {
            for (String kv : path.substring(qIdx + 1).split("&")) {
                String[] pair = kv.split("=", 2);
                if (pair.length == 2) params.put(pair[0], URLDecoder.decode(pair[1], "UTF-8"));
            }
        }
        String action = params.get("action");
        if ("stop".equals(action)) {
            isLocked = true;
            lastMessage = "TV streaming stopped by parent.";
            broadcastUpdate("Stopped by parent phone");
        } else if ("start".equals(action)) {
            isLocked = false;
            lastMessage = "TV viewing unlocked by parent.";
            broadcastUpdate("Streaming active on port " + STREAM_PORT);
        } else if ("timer".equals(action)) {
            long mins = 30;
            try { mins = Long.parseLong(params.get("minutes")); } catch (Exception ignored) {}
            timerEndMs = System.currentTimeMillis() + mins * 60000L;
            isLocked = false;
            lastMessage = "Parent set a " + mins + "-minute TV timer.";
            broadcastUpdate("Timer active: " + mins + "m");
        } else if ("message".equals(action)) {
            lastMessage = params.get("text") != null ? params.get("text") : "Time for a break!";
            broadcastUpdate("Message received from parent");
        }
        sendText(out, "application/json", "{\"ok\":true}");
    }

    private void startTimerLoop() {
        mainHandler.postDelayed(new Runnable() {
            @Override
            public void run() {
                if (!running.get()) return;
                if (timerEndMs > 0 && System.currentTimeMillis() >= timerEndMs) {
                    timerEndMs = 0;
                    isLocked = true;
                    lastMessage = "Time's up! Please turn off the TV and take a break.";
                    broadcastUpdate("LOCKED - Timer Expired");
                }
                mainHandler.postDelayed(this, 1000);
            }
        }, 1000);
    }

    private void broadcastUpdate(String status) {
        long rem = timerEndMs > 0 ? Math.max(0, (timerEndMs - System.currentTimeMillis()) / 1000L) : 0;
        String timerTxt = rem > 0 ? ("TV Timer: " + (rem / 60) + "m " + (rem % 60) + "s remaining")
                : (isLocked ? "TV Timer: LOCKED" : "TV Timer: No limit active");
        Intent i = new Intent(BROADCAST_STATUS);
        i.putExtra(EXTRA_STATUS, status);
        i.putExtra(EXTRA_TIMER_TEXT, timerTxt);
        i.putExtra(EXTRA_AI_TEXT, "AI Safety: " + safetyScore + "/100 | " + aiSummary);
        i.putExtra(EXTRA_MESSAGE, lastMessage);
        sendBroadcast(i);
    }

    private void sendText(OutputStream out, String type, String body) throws Exception {
        byte[] bytes = body.getBytes("UTF-8");
        out.write(("HTTP/1.1 200 OK\r\nContent-Type: " + type +
                "\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: " + bytes.length +
                "\r\nConnection: close\r\n\r\n").getBytes());
        out.write(bytes);
        out.flush();
    }

    private String esc(String s) {
        return s == null ? "" : s.replace("\\", "\\\\").replace("\"", "\\\"");
    }

    private void stopAll() {
        running.set(false);
        try { if (serverSocket != null) serverSocket.close(); } catch (Exception ignored) {}
        if (virtualDisplay != null) virtualDisplay.release();
        if (imageReader != null) imageReader.close();
        if (mediaProjection != null) mediaProjection.stop();
        stopForeground(true);
        stopSelf();
    }

    @Override
    public void onDestroy() {
        stopAll();
        super.onDestroy();
    }
}
