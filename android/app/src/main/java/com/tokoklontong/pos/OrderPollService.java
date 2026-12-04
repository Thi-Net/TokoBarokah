package com.tokoklontong.pos;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.util.Log;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.HashSet;
import java.util.Iterator;
import java.util.Set;

public class OrderPollService extends Service {
    private static final String TAG = "OrderPoll";
    private static final String CHANNEL_UPDATES = "orders";
    private static final long INTERVAL_MS = 30000;
    private Handler handler;
    private Runnable runnable;
    private boolean knownLoaded = false;
    private int pollFailStreak = 0;
    private volatile boolean stopped = false;

    @Override
    public IBinder onBind(Intent intent) { return null; }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        startForegroundWithSilentNotif();
        handler = new Handler(Looper.getMainLooper());
        runnable = new Runnable() {
            @Override
            public void run() {
                pollOnce();
                handler.postDelayed(this, INTERVAL_MS);
            }
        };
        handler.post(runnable);
        return START_STICKY;
    }

    private void startForegroundWithSilentNotif() {
        NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        if (Build.VERSION.SDK_INT >= 26) {
            NotificationChannel ch = new NotificationChannel(CHANNEL_UPDATES, "Pesanan Online", NotificationManager.IMPORTANCE_HIGH);
            nm.createNotificationChannel(ch);
            NotificationChannel silent = new NotificationChannel("orders_fg", "Monitoring", NotificationManager.IMPORTANCE_MIN);
            nm.createNotificationChannel(silent);
        }
        Notification.Builder nb = Build.VERSION.SDK_INT >= 26
            ? new Notification.Builder(this, "orders_fg")
            : new Notification.Builder(this);
        nb.setContentTitle("KelontongPOS").setContentText("Memantau pesanan online…").setOngoing(true)
          .setSmallIcon(android.R.drawable.ic_dialog_info);
        startForeground(1, nb.build());
    }

    // G4: Supabase Auth password grant; token 1 jam -> re-login saat mendekati kadaluarsa
    private String authLogin(String url, String key, String email, String pass) {
        try {
            HttpURLConnection c = (HttpURLConnection) new URL(url + "/auth/v1/token?grant_type=password").openConnection();
            c.setRequestMethod("POST");
            c.setConnectTimeout(15000); c.setReadTimeout(20000);
            c.setRequestProperty("apikey", key);
            c.setRequestProperty("Content-Type", "application/json");
            c.setDoOutput(true);
            String body = new JSONObject().put("email", email).put("password", pass).toString();
            c.getOutputStream().write(body.getBytes(StandardCharsets.UTF_8));
            if (c.getResponseCode() != 200) return null;
            BufferedReader r = new BufferedReader(new InputStreamReader(c.getInputStream(), StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder(); String line;
            while ((line = r.readLine()) != null) sb.append(line);
            JSONObject d = new JSONObject(sb.toString());
            String tok = d.optString("access_token", "");
            if (tok.isEmpty()) return null;
            getSharedPreferences("kpos", MODE_PRIVATE).edit()
                .putString("auth_token", tok)
                .putLong("auth_token_at", System.currentTimeMillis()).apply();
            return tok;
        } catch (Exception e) { return null; }
    }

    private void pollOnce() {
        SharedPreferences sp = getSharedPreferences("kpos", MODE_PRIVATE);
        final String url = sp.getString("sb_url", "");
        final String key = sp.getString("sb_key", "");
        final String pin = sp.getString("admin_pin", "");
        if (url.isEmpty() || key.isEmpty() || pin.isEmpty()) return;
        // G4: login sebagai akun layanan staf (Supabase Auth) -> access token
        String tok = sp.getString("auth_token", "");
        long tokAt = sp.getLong("auth_token_at", 0);
        boolean tokenFresh = !tok.isEmpty() && (System.currentTimeMillis() - tokAt) < 55 * 60 * 1000L;
        if (!tokenFresh) {
            String email = sp.getString("auth_email", "");
            String pass = sp.getString("auth_pass", "");
            if (email.isEmpty() || pass.isEmpty()) { stopPollingBadPin(); return; }
            tok = authLogin(url, key, email, pass);
            if (tok == null) { runOnUiThreadSafe(new Runnable() { @Override public void run() { stopPollingBadPin(); } }); return; }
        }
        final String bearer = tok;
        new Thread(new Runnable() {
            @Override
            public void run() {
                try {
                    HttpURLConnection c = (HttpURLConnection) new URL(url + "/rest/v1/rpc/shop_admin_orders").openConnection();
                    c.setRequestMethod("POST");
                    c.setConnectTimeout(15000); c.setReadTimeout(20000);
                    c.setRequestProperty("apikey", key);
                    c.setRequestProperty("Authorization", "Bearer " + bearer);
                    c.setRequestProperty("Content-Type", "application/json");
                    c.setDoOutput(true);
                    c.getOutputStream().write(("{\"p_admin_pin\":\"" + pin + "\"}").getBytes(StandardCharsets.UTF_8));
                    int code = c.getResponseCode();
                    // E1 (N1): PIN salah / tidak berwenang -> hentikan polling, hapus PIN basi, minta login ulang
                    if (code == 401 || code == 403) { runOnUiThreadSafe(new Runnable() { @Override public void run() { stopPollingBadPin(); } }); return; }
                    if (code != 200) return;
                    BufferedReader r = new BufferedReader(new InputStreamReader(c.getInputStream(), StandardCharsets.UTF_8));
                    StringBuilder sb = new StringBuilder(); String line;
                    while ((line = r.readLine()) != null) sb.append(line);
                    JSONObject data = new JSONObject(sb.toString());
                    if (!data.optBoolean("ok")) { stopPollingBadPin(); return; }
                    pollFailStreak = 0;
                    JSONArray orders = data.optJSONArray("orders");
                    if (orders == null) return;
                    SharedPreferences prefs = getSharedPreferences("kpos", MODE_PRIVATE);
                    Set<String> known = new HashSet<>(prefs.getStringSet("known_orders", new HashSet<String>()));
                    int newCount = 0;
                    String firstCust = "", firstTotal = "";
                    for (int i = 0; i < orders.length(); i++) {
                        JSONObject o = orders.getJSONObject(i);
                        String id = o.optString("id");
                        if (!known.contains(id)) {
                            newCount++;
                            if (firstCust.isEmpty()) { firstCust = o.optString("customer_id"); firstTotal = String.valueOf(o.optDouble("total", 0)); }
                        }
                    }
                    if (knownLoaded && newCount > 0) {
                        notifyOrders(newCount, firstCust, firstTotal);
                    }
                    Set<String> now = new HashSet<>();
                    for (int i = 0; i < orders.length(); i++) now.add(orders.getJSONObject(i).optString("id"));
                    prefs.edit().putStringSet("known_orders", now).apply();
                    knownLoaded = true;
                } catch (Exception e) {
                    Log.w(TAG, "poll error: " + e.getMessage());
                }
            }
        }).start();
    }

    // E1 (N1): berhenti mem-poll saat PIN ditolak server
    private void runOnUiThreadSafe(Runnable r) {
        Handler h = (handler != null) ? handler : new Handler(Looper.getMainLooper());
        h.post(r);
    }

    private void stopPollingBadPin() {
        pollFailStreak++;
        if (pollFailStreak < 3) return;
        handler.post(new Runnable() { @Override public void run() {
            if (handler != null && runnable != null) handler.removeCallbacks(runnable);
            getSharedPreferences("kpos", MODE_PRIVATE).edit().remove("admin_pin").apply();
            NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
            Notification.Builder nb = Build.VERSION.SDK_INT >= 26
                ? new Notification.Builder(OrderPollService.this, CHANNEL_UPDATES)
                : new Notification.Builder(OrderPollService.this);
            nb.setSmallIcon(android.R.drawable.ic_dialog_info)
              .setContentTitle("Login ulang POS")
              .setContentText("PIN berubah — masuk ulang POS untuk melanjutkan notifikasi pesanan.")
              .setAutoCancel(true);
            nm.notify(2002, nb.build());
            stopSelf();
        }});
    }

    private void notifyOrders(int n, String cust, String total) {
        NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        Notification.Builder nb = Build.VERSION.SDK_INT >= 26
            ? new Notification.Builder(this, CHANNEL_UPDATES)
            : new Notification.Builder(this);
        nb.setSmallIcon(android.R.drawable.ic_dialog_info)
          .setContentTitle("🛒 " + n + " Pesanan Online Baru!")
          .setContentText(cust + " — Rp" + total)
          .setAutoCancel(true);
        nm.notify((int) (System.currentTimeMillis() % 100000), nb.build());
    }

    @Override
    public void onDestroy() {
        if (handler != null && runnable != null) handler.removeCallbacks(runnable);
        scheduleRestart();
        super.onDestroy();
    }

    // Android mematikan service saat app di-swipe recents/force close.
    // Alarm tiap 15 menit (allow-while-idle) membangunkan service lagi,
    // selama kredensial masih tersimpan (user masih pakai fitur ini).
    private void scheduleRestart() {
        try {
            android.app.AlarmManager am = (android.app.AlarmManager) getSystemService(ALARM_SERVICE);
            android.app.PendingIntent pi = android.app.PendingIntent.getBroadcast(this, 1001,
                new Intent(this, AlarmReceiver.class),
                android.app.PendingIntent.FLAG_UPDATE_CURRENT | android.app.PendingIntent.FLAG_IMMUTABLE);
            long trigger = android.os.SystemClock.elapsedRealtime() + 15 * 60 * 1000L;
            if (Build.VERSION.SDK_INT >= 23) {
                am.setExactAndAllowWhileIdle(android.app.AlarmManager.ELAPSED_REALTIME_WAKEUP, trigger, pi);
            } else {
                am.setExact(android.app.AlarmManager.ELAPSED_REALTIME_WAKEUP, trigger, pi);
            }
        } catch (Exception e) { }
    }
}
