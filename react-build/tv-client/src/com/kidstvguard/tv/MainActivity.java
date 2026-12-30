package com.kidstvguard.tv;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.media.projection.MediaProjectionManager;
import android.os.Build;
import android.os.Bundle;
import android.webkit.JavascriptInterface;
import android.webkit.WebSettings;
import android.webkit.WebView;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.Collections;
import java.util.Random;

public class MainActivity extends Activity {

    private static final int REQ_MEDIA_PROJECTION = 1001;
    private WebView webView;

    private String localIp = "127.0.0.1";
    private int pairingCode = 0;
    private boolean streaming = false;
    private boolean locked = false;
    private String statusText = "Idle - Ready to start Screen Guard";
    private String timerText = "No limit active";
    private int aiScore = 100;
    private String aiSummary = "AI Guard ready (Eye-strain, Bedtime & Safety Score)";
    private String parentMessage = "Messages from parent phone will appear here.";

    private final BroadcastReceiver statusReceiver = new BroadcastReceiver() {
        @Override
        public void onReceive(Context context, Intent intent) {
            if (!ScreenCastService.BROADCAST_STATUS.equals(intent.getAction())) return;
            String s = intent.getStringExtra(ScreenCastService.EXTRA_STATUS);
            String t = intent.getStringExtra(ScreenCastService.EXTRA_TIMER_TEXT);
            String a = intent.getStringExtra(ScreenCastService.EXTRA_AI_TEXT);
            String m = intent.getStringExtra(ScreenCastService.EXTRA_MESSAGE);
            if (s != null) {
                statusText = s;
                locked = s.toUpperCase().contains("LOCKED") || s.toLowerCase().contains("stopped by parent");
                streaming = s.toLowerCase().contains("streaming") || locked;
            }
            if (t != null) timerText = t.replace("TV Timer: ", "");
            if (a != null) {
                aiSummary = a;
                try {
                    int idx = a.indexOf("AI Safety: ");
                    if (idx >= 0) {
                        int slash = a.indexOf("/", idx);
                        if (slash > idx) {
                            aiScore = Integer.parseInt(a.substring(idx + 11, slash).trim());
                        }
                    }
                } catch (Exception ignored) {}
            }
            if (m != null && !m.isEmpty()) parentMessage = m;
            pushStateToReact();
        }
    };

    public class AndroidBridge {
        @JavascriptInterface
        public String getStateJson() {
            return buildStateJson();
        }

        @JavascriptInterface
        public void startCasting() {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    MediaProjectionManager mpm = (MediaProjectionManager)
                            getSystemService(Context.MEDIA_PROJECTION_SERVICE);
                    startActivityForResult(mpm.createScreenCaptureIntent(), REQ_MEDIA_PROJECTION);
                }
            });
        }

        @JavascriptInterface
        public void stopCasting() {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    Intent i = new Intent(MainActivity.this, ScreenCastService.class);
                    i.setAction(ScreenCastService.ACTION_STOP);
                    startService(i);
                    streaming = false;
                    locked = false;
                    statusText = "Stopped - Idle";
                    pushStateToReact();
                }
            });
        }
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        localIp = getLocalIp();
        pairingCode = 100000 + new Random().nextInt(899999);

        webView = new WebView(this);
        WebSettings settings = webView.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(true);
        webView.addJavascriptInterface(new AndroidBridge(), "AndroidBridge");
        webView.loadUrl("file:///android_asset/www/index.html");
        setContentView(webView);
    }

    private String buildStateJson() {
        return "{\"ip\":\"" + esc(localIp) + "\"" +
                ",\"port\":" + ScreenCastService.STREAM_PORT +
                ",\"code\":\"" + pairingCode + "\"" +
                ",\"streaming\":" + streaming +
                ",\"locked\":" + locked +
                ",\"status\":\"" + esc(statusText) + "\"" +
                ",\"timerText\":\"" + esc(timerText) + "\"" +
                ",\"aiScore\":" + aiScore +
                ",\"aiSummary\":\"" + esc(aiSummary) + "\"" +
                ",\"message\":\"" + esc(parentMessage) + "\"}";
    }

    private void pushStateToReact() {
        if (webView == null) return;
        final String js = "window.__updateTvState && window.__updateTvState(" + buildStateJson() + ");";
        runOnUiThread(new Runnable() {
            @Override
            public void run() { webView.evaluateJavascript(js, null); }
        });
    }

    private String esc(String s) {
        return s == null ? "" : s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", " ");
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == REQ_MEDIA_PROJECTION && resultCode == RESULT_OK && data != null) {
            Intent svc = new Intent(this, ScreenCastService.class);
            svc.setAction(ScreenCastService.ACTION_START);
            svc.putExtra(ScreenCastService.EXTRA_RESULT_CODE, resultCode);
            svc.putExtra(ScreenCastService.EXTRA_RESULT_DATA, data);
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(svc);
            } else {
                startService(svc);
            }
            streaming = true;
            statusText = "Streaming active on port " + ScreenCastService.STREAM_PORT;
            pushStateToReact();
        } else if (requestCode == REQ_MEDIA_PROJECTION) {
            statusText = "Screen capture permission denied.";
            pushStateToReact();
        }
    }

    @Override
    protected void onStart() {
        super.onStart();
        IntentFilter filter = new IntentFilter(ScreenCastService.BROADCAST_STATUS);
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(statusReceiver, filter, Context.RECEIVER_NOT_EXPORTED);
        } else {
            registerReceiver(statusReceiver, filter);
        }
    }

    @Override
    protected void onStop() {
        super.onStop();
        try { unregisterReceiver(statusReceiver); } catch (Exception ignored) {}
    }

    private String getLocalIp() {
        try {
            for (NetworkInterface ni : Collections.list(NetworkInterface.getNetworkInterfaces())) {
                for (InetAddress addr : Collections.list(ni.getInetAddresses())) {
                    if (!addr.isLoopbackAddress() && addr instanceof Inet4Address) {
                        return addr.getHostAddress();
                    }
                }
            }
        } catch (Exception ignored) {}
        return "127.0.0.1";
    }
}
