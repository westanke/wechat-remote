package com.wechatremote.shell;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.graphics.Color;
import android.net.Uri;
import android.net.http.SslError;
import android.os.Build;
import android.os.Bundle;
import android.view.KeyEvent;
import android.view.View;
import android.view.Window;
import android.view.WindowManager;
import android.webkit.DownloadListener;
import android.webkit.SslErrorHandler;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.webkit.ValueCallback;
import android.widget.Toast;

public class MainActivity extends Activity {
    private static final String PRIV_URL = "__PRIV_URL__";
    private static final String LAN_URL  = "__LAN_URL__";
    private static final int FILE_CHOOSER_REQ = 1001;

    private WebView web;
    private ValueCallback<Uri[]> filePathCallback;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        getWindow().setStatusBarColor(Color.parseColor("#F5F6F8"));
        getWindow().setNavigationBarColor(Color.parseColor("#F5F6F8"));
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);

        web = new WebView(this);
        web.setBackgroundColor(Color.parseColor("#F5F6F8"));
        setContentView(web);

        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setDatabaseEnabled(true);
        s.setAllowFileAccess(false);
        s.setAllowContentAccess(true);
        s.setSupportZoom(false);
        s.setBuiltInZoomControls(false);
        s.setMediaPlaybackRequiresUserGesture(false);
        s.setCacheMode(WebSettings.LOAD_DEFAULT);
        s.setUserAgentString(s.getUserAgentString() + " WeChatRemote/1.0.3");

        web.setWebViewClient(new WebViewClient() {
            @Override
            public void onReceivedSslError(WebView view, SslErrorHandler handler, SslError error) {
                String host = "";
                try { host = Uri.parse(error.getUrl()).getHost(); } catch (Exception ignored) {}
                // 仅对自建服务的两个地址放行自签证书
                if ("__PRIV_HOST__".equals(host) || "__LAN_HOST__".equals(host)) {
                    handler.proceed();
                } else {
                    handler.cancel();
                    Toast.makeText(MainActivity.this, "证书不受信任：" + host, Toast.LENGTH_SHORT).show();
                }
            }

            @Override
            public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest req) {
                Uri uri = req.getUrl();
                String scheme = uri.getScheme();
                if ("wechatremote".equals(scheme)) {
                    return true;
                }
                if ("http".equals(scheme) || "https".equals(scheme)) {
                    String host = uri.getHost();
                    if ("__PRIV_HOST__".equals(host) || "__LAN_HOST__".equals(host)) {
                        return false;
                    }
                }
                try {
                    startActivity(new Intent(Intent.ACTION_VIEW, uri));
                } catch (Exception ignored) {}
                return true;
            }

            @Override
            public void onReceivedError(WebView view, WebResourceRequest req, android.webkit.WebResourceError err) {
                if (req.isForMainFrame() && PRIV_URL.equals(req.getUrl().toString())) {
                    view.loadUrl(LAN_URL);
                }
            }
        });

        web.setWebChromeClient(new WebChromeClient() {
            @Override
            public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback,
                                             FileChooserParams params) {
                if (filePathCallback != null) filePathCallback.onReceiveValue(null);
                filePathCallback = callback;
                Intent intent = new Intent(Intent.ACTION_GET_CONTENT);
                intent.addCategory(Intent.CATEGORY_OPENABLE);
                intent.setType("*/*");
                intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
                try {
                    startActivityForResult(Intent.createChooser(intent, "选择图片或文件"), FILE_CHOOSER_REQ);
                    return true;
                } catch (ActivityNotFoundException e) {
                    filePathCallback = null;
                    return false;
                }
            }
        });
        web.setDownloadListener((url, userAgent, contentDisposition, mimetype, contentLength) -> {
            try {
                startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url)));
            } catch (Exception ignored) {
                Toast.makeText(MainActivity.this, "请在浏览器中打开下载地址", Toast.LENGTH_SHORT).show();
            }
        });

        web.loadUrl(PRIV_URL);
        hideBars();
    }

    private void hideBars() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            getWindow().getInsetsController().hide(
                    android.view.WindowInsets.Type.statusBars() | android.view.WindowInsets.Type.navigationBars());
            getWindow().getInsetsController().setSystemBarsBehavior(
                    android.view.WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
        } else {
            getWindow().getDecorView().setSystemUiVisibility(
                    View.SYSTEM_UI_FLAG_FULLSCREEN
                    | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                    | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                    | View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                    | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                    | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
        }
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        if (web != null && intent != null && "wechatremote".equals(intent.getScheme())) {
            web.loadUrl(PRIV_URL);
        }
    }

    @Override
    public void onBackPressed() {
        // 退回后台而非退出，保持 WSS 连接不断
        moveTaskToBack(true);
    }

    @Override
    protected void onResume() {
        super.onResume();
        hideBars();
    }

    // 快捷键仲裁：浏览器/系统保留、无法透传给远端微信的组合直接吞掉，
    // 既不触发本地行为，也不发送半截按键；微信自己的组合键交给 WebView 转发。
    private static boolean isDisabledShortcut(KeyEvent e) {
        boolean ctrl = e.isCtrlPressed();
        boolean meta = e.isMetaPressed();
        boolean alt = e.isAltPressed();
        boolean shift = e.isShiftPressed();
        int code = e.getKeyCode();
        if (meta) return true;                       // Win / Cmd 系统键
        if (ctrl && alt) return true;                // Ctrl+Alt+* 系统 / Xpra 保留
        if (ctrl && !shift) {
            switch (code) {
                case KeyEvent.KEYCODE_W: case KeyEvent.KEYCODE_N: case KeyEvent.KEYCODE_T:
                case KeyEvent.KEYCODE_Q: case KeyEvent.KEYCODE_R: case KeyEvent.KEYCODE_P:
                case KeyEvent.KEYCODE_S: case KeyEvent.KEYCODE_U: case KeyEvent.KEYCODE_J:
                case KeyEvent.KEYCODE_L: case KeyEvent.KEYCODE_O: case KeyEvent.KEYCODE_0:
                case KeyEvent.KEYCODE_MINUS: case KeyEvent.KEYCODE_EQUALS:
                case KeyEvent.KEYCODE_LEFT_BRACKET: case KeyEvent.KEYCODE_RIGHT_BRACKET:
                    return true;
            }
        }
        if (ctrl && shift) {
            switch (code) {
                case KeyEvent.KEYCODE_I: case KeyEvent.KEYCODE_J: case KeyEvent.KEYCODE_C:
                case KeyEvent.KEYCODE_B: case KeyEvent.KEYCODE_N: case KeyEvent.KEYCODE_T:
                case KeyEvent.KEYCODE_P: case KeyEvent.KEYCODE_S: case KeyEvent.KEYCODE_M:
                case KeyEvent.KEYCODE_DEL:
                    return true;
            }
        }
        if (code == KeyEvent.KEYCODE_F5 || code == KeyEvent.KEYCODE_F11 || code == KeyEvent.KEYCODE_F12) {
            return true;
        }
        return alt && (code == KeyEvent.KEYCODE_DPAD_LEFT || code == KeyEvent.KEYCODE_DPAD_RIGHT
                || code == KeyEvent.KEYCODE_TAB || code == KeyEvent.KEYCODE_F4);
    }

    @Override
    public boolean dispatchKeyEvent(KeyEvent event) {
        if (isDisabledShortcut(event)) return true;
        return super.dispatchKeyEvent(event);
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode != FILE_CHOOSER_REQ || filePathCallback == null) return;
        Uri[] results = null;
        if (resultCode == RESULT_OK && data != null) {
            if (data.getClipData() != null) {
                int n = data.getClipData().getItemCount();
                results = new Uri[n];
                for (int i = 0; i < n; i++) results[i] = data.getClipData().getItemAt(i).getUri();
            } else if (data.getData() != null) {
                results = new Uri[]{ data.getData() };
            }
        }
        filePathCallback.onReceiveValue(results);
        filePathCallback = null;
    }
}
