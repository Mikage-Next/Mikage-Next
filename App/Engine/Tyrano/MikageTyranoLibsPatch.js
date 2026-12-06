// SPDX-License-Identifier: GPL-3.0-or-later
// Appended by Mikage to the game's own tyrano/libs.js as it is served (the
// file on disk is untouched), so it runs right after libs.js defines its
// helpers and before the engine starts. Saves in the PC-only "file" mode
// (written next to the exe through Electron) go to web storage instead,
// which the Mikage bridge keeps in the game's savedata folder.
;(function () {
    var $ = window.jQuery;
    if (!$ || $.__mikagePatched) return;
    $.__mikagePatched = true;
    var web = function (type) { return type === "file" ? "webstorage" : type; };
    ["setStorage", "getStorage", "removeStorage"].forEach(function (name) {
        var original = $[name];
        if (typeof original !== "function") return;
        $[name] = function (key, value, type) {
            if (name === "setStorage") return original.call(this, key, value, web(type));
            return original.call(this, key, web(value));
        };
    });
})();
