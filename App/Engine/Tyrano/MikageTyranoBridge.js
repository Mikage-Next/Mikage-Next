// SPDX-License-Identifier: GPL-3.0-or-later
// Mikage host bridge for TyranoScript games. Injected at document start into
// every frame of the game's page, after `window.__mikageSaves` (the game's
// saved storage, keyed as the game stored it). It runs before any of the
// game's own scripts. The game's engine (tyrano/) is the game's own copy and
// is never shipped by Mikage.
(function () {
    "use strict";
    if (window.__mikage) return;

    var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mikage;
    function post(message) {
        try { if (handler) handler.postMessage(message); } catch (e) { /* host gone */ }
    }

    // ---- Storage --------------------------------------------------------
    // Every save goes through localStorage (the "file" mode is turned into
    // "webstorage" by the libs.js patch). The values live in this map,
    // preloaded from the save files, and each change is mirrored to the host,
    // which writes one file per key into the game's savedata folder.
    var saved = window.__mikageSaves || {};
    delete window.__mikageSaves;
    var store = Object.create(null);
    Object.keys(saved).forEach(function (key) { store[key] = String(saved[key]); });

    var local = null;
    try { local = window.localStorage; } catch (e) { local = null; }
    var proto = window.Storage && window.Storage.prototype;
    if (proto) {
        var original = {
            getItem: proto.getItem, setItem: proto.setItem, removeItem: proto.removeItem,
            clear: proto.clear, key: proto.key
        };
        var isLocal = function (storage) { return local === null || storage === local; };
        proto.getItem = function (key) {
            if (!isLocal(this)) return original.getItem.call(this, key);
            key = String(key);
            return Object.prototype.hasOwnProperty.call(store, key) ? store[key] : null;
        };
        proto.setItem = function (key, value) {
            if (!isLocal(this)) return original.setItem.call(this, key, value);
            key = String(key);
            value = String(value);
            if (store[key] === value) return;
            store[key] = value;
            post({ op: "set", key: key, value: value });
        };
        proto.removeItem = function (key) {
            if (!isLocal(this)) return original.removeItem.call(this, key);
            key = String(key);
            if (!Object.prototype.hasOwnProperty.call(store, key)) return;
            delete store[key];
            post({ op: "remove", key: key });
        };
        proto.clear = function () {
            if (!isLocal(this)) return original.clear.call(this);
            store = Object.create(null);
            post({ op: "clear" });
        };
        proto.key = function (index) {
            if (!isLocal(this)) return original.key.call(this, index);
            var keys = Object.keys(store);
            return index >= 0 && index < keys.length ? keys[index] : null;
        };
    }

    // ---- Window, fullscreen, errors -------------------------------------
    // [close] calls window.close(): leave the game the way the menu's Quit does.
    window.close = function () { post({ op: "quit" }); };
    var noFullscreen = function () { return Promise.resolve(); };
    if (window.Element) {
        Element.prototype.requestFullscreen = noFullscreen;
        Element.prototype.webkitRequestFullscreen = noFullscreen;
        Element.prototype.webkitRequestFullScreen = noFullscreen;
    }

    var logged = 0;
    function log(level, parts) {
        if (logged >= 200) return;
        logged += 1;
        var text = Array.prototype.map.call(parts, function (part) {
            if (part instanceof Error) return part.name + ": " + part.message;
            if (typeof part === "object") { try { return JSON.stringify(part); } catch (e) { return String(part); } }
            return String(part);
        }).join(" ");
        post({ op: "log", level: level, message: text.slice(0, 2000) });
    }
    ["error", "warn"].forEach(function (level) {
        var original = console[level];
        console[level] = function () {
            log(level, arguments);
            return original.apply(console, arguments);
        };
    });
    window.addEventListener("error", function (event) {
        log("error", [event.message + " (" + (event.filename || "") + ":" + (event.lineno || 0) + ")"]);
    });
    window.addEventListener("unhandledrejection", function (event) {
        log("error", ["unhandled rejection: " + (event.reason && event.reason.message || event.reason)]);
    });

    // ---- Page look --------------------------------------------------------
    // The page must lay out at the view's size. Without a viewport tag (PC
    // releases often have none) WebKit lays out 980 CSS px wide and scales
    // the result, so TyranoScript fits the game to the wrong window and it
    // shows zoomed and off-center. The tag goes in before the page's own
    // markup is parsed, and any viewport tag of the page is overridden.
    var viewportContent = "width=device-width,initial-scale=1,minimum-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover";
    function addViewport() {
        var root = document.head || document.documentElement;
        if (!root) return false;
        var meta = document.createElement("meta");
        meta.name = "viewport";
        meta.content = viewportContent;
        meta.setAttribute("data-mikage", "1");
        root.insertBefore(meta, root.firstChild);
        return true;
    }
    function fixViewports() {
        var changed = false;
        Array.prototype.forEach.call(document.querySelectorAll("meta[name=viewport]"), function (meta) {
            if (meta.content !== viewportContent) { meta.content = viewportContent; changed = true; }
        });
        if (!document.querySelector("meta[name=viewport]")) changed = addViewport() || changed;
        // Let the engine fit the game again if the size changed under it.
        if (changed) setTimeout(function () { window.dispatchEvent(new Event("resize")); }, 0);
    }
    addViewport();

    function addStyle() {
        var root = document.head || document.documentElement;
        if (!root) return false;
        var style = document.createElement("style");
        style.textContent = "html,body{background:#000;margin:0;overflow:hidden;" +
            "-webkit-user-select:none;user-select:none;-webkit-touch-callout:none;" +
            "-webkit-tap-highlight-color:rgba(0,0,0,0);-webkit-text-size-adjust:100%;}";
        root.appendChild(style);
        return true;
    }
    document.addEventListener("DOMContentLoaded", function () {
        fixViewports();
        addStyle();
    });

    // ---- Engine controls ---------------------------------------------------
    // TyranoScript 5.0x starts with is_auto/is_skip as {} and tests them
    // with == true, so only a real true counts as on.
    function on(value) { return value === true; }
    function kag() { return window.TYRANO && window.TYRANO.kag && window.TYRANO.kag.stat ? window.TYRANO.kag : null; }
    function keyMouse(k) { return k && k.key_mouse ? k.key_mouse : null; }
    function menuOpen() {
        try { return !!window.jQuery && jQuery(".layer_menu").css("display") !== "none"; } catch (e) { return false; }
    }
    function remodalOpen() {
        try { return !!window.jQuery && jQuery(".remodal-wrapper").hasClass("remodal-is-opened"); } catch (e) { return false; }
    }
    // [l][p][s][text] waits: the moments the game's own menu can open.
    function canShowMenu(k) {
        var km = keyMouse(k);
        try {
            if (km && km.util && typeof km.util.canShowMenu === "function") return !!km.util.canShowMenu();
        } catch (e) { /* fall through */ }
        if (remodalOpen() || k.stat.is_wait) return false;
        try {
            return k.layer.layer_event.css("display") !== "none" || !!k.stat.is_strong_stop;
        } catch (e) { return false; }
    }
    function hasStorage(k, suffix) {
        var id = (k.config && k.config.projectID) || "";
        return Object.prototype.hasOwnProperty.call(store, id + suffix);
    }

    // Bits match GameControlState in the app.
    var AUTO = 1, SKIP = 2, CAN_AUTO = 1 << 8, CAN_SKIP = 1 << 9, CAN_QSAVE = 1 << 10,
        CAN_QLOAD = 1 << 11, CAN_BACKLOG = 1 << 12, CAN_SAVE = 1 << 13, CAN_LOAD = 1 << 14;
    function controls() {
        var k = kag();
        if (!k) return 0;
        var bits = 0;
        if (on(k.stat.is_auto)) bits |= AUTO;
        if (on(k.stat.is_skip)) bits |= SKIP;
        var open = menuOpen() || remodalOpen();
        if (!open) {
            bits |= CAN_AUTO | CAN_SKIP;
            if (canShowMenu(k)) {
                bits |= CAN_BACKLOG | CAN_LOAD;
                // The engine refuses saves while text is still being drawn.
                if (!busy(k)) bits |= CAN_QSAVE | CAN_SAVE;
                if (hasStorage(k, "_tyrano_quick_save")) bits |= CAN_QLOAD;
            }
        }
        return bits;
    }

    // V6 has a key_mouse method per action. V4/V5 route theirs through _role, which
    // refuses silently once a game has run [stop_keyconfig] (common in games
    // with their own UI), so there the bridge does what a [button role=...]
    // does, which ignores the key config.
    var methods = { 1: "auto", 2: "skip", 3: "qsave", 4: "qload", 5: "backlog", 6: "save", 7: "load" };
    // Waiting for a click at [l] or [p]: starting auto or skip may go on.
    function clickWait(k) {
        try {
            return k.layer.layer_event.css("display") !== "none" && !on(k.stat.is_strong_stop) &&
                !on(k.stat.is_adding_text) && !on(k.stat.is_wait);
        } catch (e) { return false; }
    }
    function busy(k) { return on(k.stat.is_adding_text) || on(k.stat.is_wait); }
    function runRole(k, command) {
        var menu = k.menu;
        if (command === 1) {
            if (on(k.stat.is_auto)) k.ftag.startTag("autostop", { next: "false" });
            else if (clickWait(k)) k.ftag.startTag("autostart", {});
            // Mid-text or at [s]: [p] picks the flag up without moving the script on.
            else k.stat.is_auto = true;
            return true;
        }
        if (command === 2) {
            if (on(k.stat.is_skip)) k.stat.is_skip = false;
            else if (clickWait(k)) k.ftag.startTag("skipstart", {});
            else k.stat.is_skip = true;
            return true;
        }
        if (!menu || menuOpen()) return false;
        if ((command === 3 || command === 6) && busy(k)) return false;
        k.stat.is_skip = false;
        if (on(k.stat.is_auto)) k.ftag.startTag("autostop", { next: "false" });
        switch (command) {
        case 3: menu.setQuickSave(); return true;
        case 4: return menu.loadQuickSave() !== false;
        case 5: menu.displayLog(); return true;
        case 6: menu.displaySave(); return true;
        case 7: menu.displayLoad(); return true;
        }
        return false;
    }
    function run(command) {
        var k = kag();
        if (!k) return false;
        var name = methods[command];
        if (!name) return false;
        var km = keyMouse(k), ok = false;
        try {
            // kag.setSkip marks V6; V5's key_mouse methods exist too but go
            // through the gated _role and return nothing.
            if (typeof k.setSkip === "function" && km && typeof km[name] === "function") ok = km[name]() !== false;
            else ok = runRole(k, command);
        } catch (e) {
            log("error", ["mikage.run " + command + ": " + (e && e.message)]);
        }
        log("info", ["mikage.run " + name + " " + (ok ? "ok" : "refused") +
            " keyconfig=" + k.stat.enable_keyconfig + " adding=" + on(k.stat.is_adding_text) +
            " wait=" + on(k.stat.is_wait) + " strongStop=" + on(k.stat.is_strong_stop)]);
        return ok;
    }

    // Held Ctrl: skip read and unread text alike until released.
    var holding = false;
    function setControlSkip(held) {
        var k = kag();
        if (!k) return false;
        var km = keyMouse(k);
        try {
            if (held) {
                if (holding) return true;
                holding = true;
                if (km && typeof km.holdskip === "function") { km.holdskip(); return true; }
                if (typeof k.setSkip === "function") { k.setSkip(true); return true; }
                // V4/V5: at a click wait the script has to be moved on as
                // well, as Ctrl does there; otherwise [p] picks the flag up.
                if (on(k.stat.is_skip)) return true;
                if (clickWait(k)) k.ftag.startTag("skipstart", {}); else k.stat.is_skip = true;
                return true;
            }
            if (!holding) return true;
            holding = false;
            if (km) km.is_holding_skip = false;
            if (km && km.util && typeof km.util.clearHoldingSkip === "function") km.util.clearHoldingSkip();
            if (typeof k.setSkip === "function") k.setSkip(false); else k.stat.is_skip = false;
            return true;
        } catch (e) {
            log("error", ["mikage.controlSkip: " + (e && e.message)]);
            return false;
        }
    }

    // Back = the game's own right click (hide the message window by
    // default). Not Esc: some games bind Esc to quitting.
    function back() {
        var k = kag();
        var km = keyMouse(k);
        try {
            if (menuOpen()) {
                if (km && typeof km.close === "function") { km.close(); return true; }
                if (window.jQuery) { jQuery(".layer_menu .menu_close").first().click(); return true; }
            }
            if (remodalOpen() && window.jQuery) { jQuery(".remodal-is-opened .remodal-cancel").first().click(); return true; }
        } catch (e) { /* fall back to a right click */ }
        var target = document.body || document.documentElement;
        if (!target) return false;
        var x = window.innerWidth / 2, y = window.innerHeight / 2;
        ["mousedown", "mouseup"].forEach(function (type) {
            target.dispatchEvent(new MouseEvent(type, {
                bubbles: true, cancelable: true, view: window,
                clientX: x, clientY: y, screenX: x, screenY: y, button: 2, buttons: type === "mousedown" ? 2 : 0
            }));
        });
        return true;
    }

    // Trackpad cursor: mouse events at a point in CSS pixels.
    var hovered = null;
    function mouse(type, target, x, y, buttons) {
        target.dispatchEvent(new MouseEvent(type, {
            bubbles: type !== "mouseenter" && type !== "mouseleave", cancelable: true, view: window,
            clientX: x, clientY: y, screenX: x, screenY: y, button: 0, buttons: buttons
        }));
    }
    function pointer(phase, x, y) {
        var target = document.elementFromPoint(x, y) || document.body;
        if (!target) return false;
        if (target !== hovered) {
            if (hovered) { mouse("mouseout", hovered, x, y, 0); mouse("mouseleave", hovered, x, y, 0); }
            mouse("mouseover", target, x, y, 0);
            mouse("mouseenter", target, x, y, 0);
            hovered = target;
        }
        switch (phase) {
        case 0: mouse("mousemove", target, x, y, 0); break;
        case 1: mouse("mousedown", target, x, y, 1); break;
        case 2: mouse("mouseup", target, x, y, 0); mouse("click", target, x, y, 0); break;
        case 3: mouse("contextmenu", target, x, y, 2); break;
        default: break;
        }
        return true;
    }

    // Pause sound and video while the app is in the background.
    var pausedVideos = [];
    function setForeground(active) {
        try {
            if (window.Howler && Howler.ctx) {
                if (active) Howler.ctx.resume(); else Howler.ctx.suspend();
            }
        } catch (e) { /* no audio yet */ }
        if (!active) {
            pausedVideos = Array.prototype.filter.call(document.querySelectorAll("video"), function (video) {
                if (video.paused) return false;
                video.pause();
                return true;
            });
        } else {
            pausedVideos.forEach(function (video) { try { video.play(); } catch (e) { /* gone */ } });
            pausedVideos = [];
        }
        return true;
    }

    // Frames per second, for the stats HUD.
    var frames = 0, fps = 0, since = 0;
    function tick(now) {
        frames += 1;
        if (!since) since = now;
        if (now - since >= 1000) { fps = frames * 1000 / (now - since); frames = 0; since = now; }
        window.requestAnimationFrame(tick);
    }
    if (window === window.top) window.requestAnimationFrame(tick);

    // ---- Resume after the page's process dies ---------------------------
    // iOS can kill the web page's process (mostly for memory) at any time.
    // The host then loads the page again, which would put the player back
    // on the title screen. So now and then, at a moment the game's own quick
    // save would be allowed, the bridge takes the same snapshot a quick save
    // takes (without a thumbnail) and hands it to the host, which keeps it
    // in memory only. After a reload the host passes it back as
    // window.__mikageResume, and the bridge loads it once the engine waits.
    var resumeData = window.__mikageResume || null;
    delete window.__mikageResume;
    var readySince = 0, lastSnap = 0, lastSnapText = "";
    var SNAP_EVERY = window.__mikageSnapEvery || 15000;
    function animating() {
        try {
            return !!window.jQuery && jQuery(".tyrano-anim:animated, .chara-mod-animation").length > 0;
        } catch (e) { return true; }
    }
    function stable(k) {
        return !menuOpen() && !remodalOpen() && !on(k.stat.is_skip) && !busy(k) && canShowMenu(k);
    }
    function takeSnapshot(k, now) {
        var menu = k.menu;
        if (!menu || typeof menu.snapSave !== "function" || !stable(k) || animating()) return;
        lastSnap = now;
        var previous = menu.snap, data = null;
        try {
            // "false": no thumbnail, so the callback runs right away.
            menu.snapSave(k.stat.current_save_str || "", function () { data = menu.snap; }, "false");
        } catch (e) {
            log("warn", ["mikage.snapshot: " + (e && e.message)]);
        }
        // The game's own menu keeps its snapshot in menu.snap; leave it as it was.
        menu.snap = previous;
        if (!data) return;
        var text;
        try { text = JSON.stringify(data); } catch (e) { return; }
        if (text === lastSnapText) return;
        lastSnapText = text;
        post({ op: "resume", value: text });
    }
    function tryResume(k, now) {
        if (!readySince) readySince = now;
        // Let the boot scripts set the game up first, then load at the
        // first wait (a title screen, a splash's click wait).
        if (now - readySince < 1500 || menuOpen() || remodalOpen() || busy(k) || !canShowMenu(k)) {
            // A game that never waits: give up after a minute.
            if (now - readySince > 60000) { resumeData = null; post({ op: "resumed", ok: false }); }
            return;
        }
        var data = resumeData;
        resumeData = null;
        var ok = false;
        try {
            k.stat.is_skip = false;
            if (on(k.stat.is_auto)) k.stat.is_auto = false;
            k.menu.loadGameData(window.jQuery ? jQuery.extend(true, {}, JSON.parse(data)) : JSON.parse(data));
            ok = true;
        } catch (e) {
            log("error", ["mikage.resume: " + (e && e.message)]);
        }
        lastSnap = now;
        post({ op: "resumed", ok: ok });
    }
    function keepResumable() {
        var k = kag();
        if (!k || !k.menu) return;
        var now = Date.now();
        if (resumeData) { tryResume(k, now); return; }
        if (now - lastSnap >= SNAP_EVERY) takeSnapshot(k, now);
    }

    // What the page holds, for the diagnostics log: sounds (decoded audio
    // is the usual memory hog), media and image elements, DOM size.
    function memoryText() {
        var howls = 0, decodedSeconds = 0;
        try {
            if (window.Howler && Howler._howls) {
                howls = Howler._howls.length;
                Howler._howls.forEach(function (howl) {
                    if (howl._webAudio && howl._state === "loaded") decodedSeconds += howl._duration || 0;
                });
            }
        } catch (e) { /* older Howler */ }
        var count = function (selector) { try { return document.querySelectorAll(selector).length; } catch (e) { return -1; } };
        var imagePixels = 0;
        try {
            Array.prototype.forEach.call(document.images, function (img) { imagePixels += (img.naturalWidth || 0) * (img.naturalHeight || 0); });
        } catch (e) { /* none */ }
        return " howls=" + howls + " decodedAudioSec=" + Math.round(decodedSeconds) +
            " img=" + count("img") + " imgMpx=" + Math.round(imagePixels / 1e6) +
            " video=" + count("video") + " audio=" + count("audio") + " canvas=" + count("canvas") +
            " nodes=" + count("*") + " snap=" + Math.round(lastSnapText.length / 1024) + "k";
    }

    function describe() {
        var k = kag();
        if (!k) return "engine not ready";
        var s = k.stat;
        var base = document.getElementById("tyrano_base");
        var box = base ? base.getBoundingClientRect() : null;
        return "auto=" + on(s.is_auto) + " skip=" + on(s.is_skip) + " strongStop=" + !!s.is_strong_stop +
            " wait=" + !!s.is_wait + " adding=" + !!s.is_adding_text + " menu=" + menuOpen() +
            " remodal=" + remodalOpen() + " storage=" + (k.config && k.config.configSave) +
            " version=" + (k.version || (k.config && k.config.config_version) || "?") +
            " window=" + window.innerWidth + "x" + window.innerHeight +
            " base=" + (box ? Math.round(box.left) + "," + Math.round(box.top) + " " + Math.round(box.width) + "x" + Math.round(box.height) : "none") +
            " scenario=" + (s.current_scenario || "") + ":" + (s.current_line != null ? s.current_line : "") +
            memoryText();
    }

    // The host reads this twice a second; one call returns everything.
    function status() {
        try { keepResumable(); } catch (e) { /* never break the status call */ }
        var k = kag();
        var size = null;
        if (k && k.config) {
            var w = parseInt(k.config.scWidth, 10), h = parseInt(k.config.scHeight, 10);
            if (w > 0 && h > 0) size = [w, h];
        }
        return { controls: controls(), fps: fps, size: size, ready: !!k };
    }

    window.__mikage = {
        run: run, status: status, setControlSkip: setControlSkip, back: back,
        pointer: pointer, setForeground: setForeground, describe: describe
    };
})();
