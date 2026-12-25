/* 微信远程共享：本地输入法（IME）中文输入支持
 *
 * 背景：Xpra 5.0.9 HTML5 客户端只把 keydown/keyup 转成 key-action 包发给服务端，
 *       完全没有 composition 事件处理（keyCode=229 直接 return），因此本地
 *       fcitx / 微软拼音 / Android IME 的中文组合输入无法到达 :101 上的微信。
 *
 * 做法：包一层 XpraClient.prototype.do_init_keyboard，在页面放一个视觉上透明、
 *       但对浏览器可见的 textarea 常驻承接本地 IME 组合：
 *       - 英文、回车、删除、方向键、微信快捷键照常转发给 Xpra 键盘处理器
 *       - 组合中的按键不发给远端，交给本地输入法组字
 *       - compositionend 得到中文后，经 Xpra 剪贴板通道 clipboard-token 推送到 :101
 *         的 CLIPBOARD，再模拟 Ctrl+V 让微信粘贴
 *       - 用 focusin/blur 守护保持 textarea 焦点，避免点击画布后输入法失效
 *       - 不新增端口、不改动 Xpra 源码，随 HTML5 客户端一起分发
 */
(function () {
  if (typeof XpraClient === "undefined" || window.__wechat_ime_init) return;
  window.__wechat_ime_init = true;

  var origInit = XpraClient.prototype.do_init_keyboard;
  XpraClient.prototype.do_init_keyboard = function () {
    var ret = origInit.apply(this, arguments);
    if (!this.__wechat_ime_ready) {
      this.__wechat_ime_ready = true;
      setupWechatIME(this);
    }
    return ret;
  };

  function setupWechatIME(client) {
    var ta = document.createElement("textarea");
    ta.id = "wechat-ime-input";
    ta.setAttribute("autocomplete", "off");
    ta.setAttribute("autocorrect", "off");
    ta.setAttribute("autocapitalize", "off");
    ta.setAttribute("spellcheck", "false");
    ta.setAttribute("aria-label", "微信远程中文输入");
    // 不用 opacity:0：部分 WebView 对近零透明的输入框不激活 IME 候选窗。
    // 改为文字/背景/光标全透明但几何可见，并放在微信输入框附近使候选窗就近弹出。
    ta.style.cssText = "position:fixed;left:58%;top:82%;width:200px;height:28px;" +
      "color:transparent;background:transparent;caret-color:transparent;" +
      "border:0;outline:0;padding:0;margin:0;resize:none;pointer-events:none;" +
      "font-size:16px;z-index:9997;";
    document.body.appendChild(ta);

    var composing = false;
    var lastCommit = 0;

    function isShellField(el) {
      return el && (el.tagName === "INPUT" || el.tagName === "PASSWORD" ||
        el.tagName === "SELECT" || el.getAttribute("contenteditable") === "true" ||
        el === ta);
    }

    function commit(text) {
      text = (text || "").replace(/\r/g, "");
      if (!text || !client.connected || !client.clipboard_enabled) return;
      lastCommit = performance.now();
      try {
        client.send_clipboard_token(Utilities.StringToUint8(text));
      } catch (e) {
        return;
      }
      var wid = client.focused_wid;
      if (!wid || typeof PACKET_TYPES === "undefined") return;
      // 等剪贴板 token 到达服务端并成为 :101 的 CLIPBOARD owner 后再发 Ctrl+V
      var delay = (typeof CLIPBOARD_EVENT_DELAY !== "undefined" ? CLIPBOARD_EVENT_DELAY : 100) + 100;
      function key(keyname, keycode, pressed, mods) {
        return [PACKET_TYPES.key_action, wid, keyname, pressed, mods, keycode, keyname, keycode, 0];
      }
      var keys = [
        key("Control_L", 37, true, []),
        key("v", 55, true, ["control"]),
        key("v", 55, false, ["control"]),
        key("Control_L", 37, false, [])
      ];
      setTimeout(function () {
        if (!client.connected || client.focused_wid !== wid) return;
        for (var i = 0; i < keys.length; i++) client.send(keys[i]);
      }, delay);
    }

    ta.addEventListener("compositionstart", function () { composing = true; });
    ta.addEventListener("compositionend", function (e) {
      composing = false;
      var text = (e && e.data) || ta.value;
      ta.value = "";
      if (text) commit(text);
    });
    ta.addEventListener("input", function () {
      if (composing) return;
      var text = ta.value;
      ta.value = "";
      // 纯 ASCII 已由 keydown 走 Xpra 原生转发；这里只提交非 ASCII 文本
      // （直接粘贴中文、手写、语音、部分 Android IME 不走 compositionend 的情况）
      if (text && /[^\x00-\x7F]/.test(text) &&
          performance.now() - lastCommit > 50 && !window.__wechat_ime_pasting) commit(text);
    });

    document.addEventListener("paste", function () {
      window.__wechat_ime_pasting = true;
      setTimeout(function () { window.__wechat_ime_pasting = false; }, 120);
    }, true);

    function isDisabled(e) {
      var k = (e.key || "").toLowerCase();
      var code = e.code || e.key || "";
      var c = e.ctrlKey || e.metaKey;
      if (e.metaKey) return true;
      if (c && e.altKey) return true;
      if (c && ["w","n","t","q","r","p","s","u","j","l","o","0","-","=","+","[","]"].indexOf(k) >= 0) return true;
      // Ctrl+V 交给 Xpra 原生 paste 监听（把本地剪贴板同步到远端），避免双重粘贴
      if (c && !e.altKey && k === "v") return true;
      if (c && e.shiftKey && ["i","j","c","b","n","t","p","s","m","delete"].indexOf(k) >= 0) return true;
      if (["F5","F11","F12"].indexOf(code) >= 0) return true;
      if (e.altKey && ["ArrowLeft","ArrowRight","Tab","F4"].indexOf(code) >= 0) return true;
      return false;
    }

    // 在捕获阶段先于 Xpra 的 document 监听处理 textarea 事件
    var guard = function (e) {
      if (e.target !== ta) return;
      if (e.isComposing || e.keyCode === 229 || e.key === "Process") {
        // 本地 IME 组字中：不转发远端，也不 preventDefault（避免打断候选框）
        e.stopImmediatePropagation();
        return;
      }
      if (isDisabled(e)) {
        if (e.ctrlKey && !e.metaKey && (e.key || "").toLowerCase() === "v") return;
        e.preventDefault();
        e.stopImmediatePropagation();
        return;
      }
      var pressed = e.type === "keydown";
      var r = client._keyb_process(pressed, e);
      e.stopImmediatePropagation();
      if (!r) e.preventDefault();
    };
    document.addEventListener("keydown", guard, true);
    document.addEventListener("keyup", guard, true);

    function focusIME() {
      if (!client.connected) return;
      var a = document.activeElement;
      if (a && isShellField(a) && a !== ta) return;
      try { ta.focus({ preventScroll: true }); } catch (e) { ta.focus(); }
    }
    document.addEventListener("pointerdown", function (e) {
      if (e.target && e.target.closest && e.target.closest("input, button, a, select")) return;
      setTimeout(focusIME, 30);
    }, true);
    document.addEventListener("focusin", function (e) {
      if (isShellField(e.target)) return;
      setTimeout(focusIME, 0);
    }, true);
    ta.addEventListener("blur", function (e) {
      if (isShellField(e.relatedTarget)) return;
      setTimeout(focusIME, 0);
    });
    var timer = setInterval(function () {
      if (!client.connected) return;
      clearInterval(timer);
      focusIME();
    }, 300);
  }
})();
