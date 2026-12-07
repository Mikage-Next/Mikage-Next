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
                bits |= CAN_QSAVE | CAN_BACKLOG | CAN_SAVE | CAN_LOAD;
                if (hasStorage(k, "_tyrano_quick_save")) bits |= CAN_QLOAD;
            }
        }
        return bits;
    }

    // Roles of the game's own key config / menu buttons, which open the
    // game's own screens. V6 has a method per action; V4/V5 have _role.
    var roles = { 1: ["auto", "auto"], 2: ["skip", "skip"], 3: ["qsave", "quicksave"], 4: ["qload", "quickload"],
                  5: ["backlog", "backlog"], 6: ["save", "save"], 7: ["load", "load"] };
    function run(command) {
        var k = kag();
        if (!k) return false;
        var role = roles[command];
        if (!role) return false;
        var km = keyMouse(k);
        try {
            if (km && typeof km[role[0]] === "function") return km[role[0]]() !== false;
            if (km && typeof km._role === "function") { km._role(role[1]); return true; }
            var menu = k.menu;
            switch (command) {
            case 1:
                if (typeof k.setAuto === "function") { k.setAuto(!on(k.stat.is_auto)); return true; }
                return false;
            case 2:
                if (typeof k.setSkip === "function") { k.setSkip(!on(k.stat.is_skip)); return true; }
                return false;
            case 3: if (menu && menu.setQuickSave) { menu.setQuickSave(); return true; } return false;
            case 4: if (menu && menu.loadQuickSave) { menu.loadQuickSave(); return true; } return false;
            case 5: if (menu && menu.displayLog) { menu.displayLog(); return true; } return false;
            case 6: if (menu && menu.displaySave) { menu.displaySave(); return true; } return false;
            case 7: if (menu && menu.displayLoad) { menu.displayLoad(); return true; } return false;
            }
        } catch (e) {
            log("error", ["mikage.run " + command + ": " + (e && e.message)]);
        }
        return false;
    }

    // Held Ctrl: skip read and unread text alike until released.
    var holding = false;
    function setControlSkip(on) {
        var k = kag();
        if (!k) return false;
        var km = keyMouse(k);
        try {
            if (on) {
                if (holding) return true;
                holding = true;
                if (km && typeof km.holdskip === "function") { km.holdskip(); return true; }
                if (typeof k.setSkip === "function") { k.setSkip(true); return true; }
                k.stat.is_skip = true;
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

    function key(type, name, code) {
        var event = new KeyboardEvent(type, { key: name, code: name, bubbles: true, cancelable: true });
        // jQuery and the engine read keyCode/which, which a constructed event
        // leaves at 0.
        try {
            Object.defineProperty(event, "keyCode", { get: function () { return code; } });
            Object.defineProperty(event, "which", { get: function () { return code; } });
        } catch (e) { /* read-only in this WebKit */ }
        (document.activeElement || document.body || document).dispatchEvent(event);
    }
    // Back: close the game's menu when one is open, else what the game binds
    // to Esc (usually its menu or hiding the message window).
    function back() {
        var k = kag();
        var km = keyMouse(k);
        try {
            if (menuOpen()) {
                if (km && typeof km.close === "function") { km.close(); return true; }
                if (window.jQuery) { jQuery(".menu_close").first().click(); return true; }
            }
        } catch (e) { /* fall back to Esc */ }
        key("keydown", "Escape", 27);
        key("keyup", "Escape", 27);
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
            " scenario=" + (s.current_scenario || "") + ":" + (s.current_line != null ? s.current_line : "");
    }

    // The host reads this twice a second; one call returns everything.
    function status() {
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
