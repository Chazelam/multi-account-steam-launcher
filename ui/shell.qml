import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

// Own game launcher for multi-account-steam-launcher.
// Multi-source check: catalog comes only from `steam.py --list --json`
// (games curated in config.py, per-game account included, installed flag
// from appmanifests). Launching calls `steam.py <config-key>` -- never
// `steam -applaunch`/`steam://` directly, so the account switch in
// Steam.launch_game() always runs.
// Layout: Steam-like shelves -- Favorites / user categories / All games
// rows, each horizontally scrollable; selection is one flat index across rows.
// Daemon mode: starts hidden, SUPER+G toggles via IPC (see toggle.sh).
ShellRoot {
    id: root

    // shellPath(), not resolvedUrl(): "../" escapes the config root and
    // resolvedUrl yields a qs:/ URL that python cannot open.
    readonly property string steamPy: Quickshell.shellPath("../steam.py")
    readonly property string sgdbPy: Quickshell.shellPath("sgdb.py")
    readonly property string gamepadPy: Quickshell.shellPath("gamepad.py")
    readonly property string statePy: Quickshell.shellPath("state.py")

    // ── Keybinds (ui/keys.json overrides ui/keys.example.json; defaults
    //    below mirror the example so a missing file changes nothing) ──
    readonly property string keysJsonPath: Quickshell.shellPath("keys.json")
    readonly property string keysExamplePath: Quickshell.shellPath("keys.example.json")
    readonly property var defaultKeybinds: ({
        keyboard: { favorite: "Alt+F", categories: "Alt+A", newCategory: "Alt+N",
                    covers: ["Ctrl+C", "F2"], filterAccount: "Tab",
                    close: "Escape", confirm: "Return",
                    deleteCategory: ["Delete", "Backspace"] }
    })
    property var keybinds: defaultKeybinds
    property bool keysFallback: false
    property int keysRetryTicks: 0
    // evdev scan code per bindable key name (layout-independent).
    readonly property var scanCodes: ({
        A: 30, B: 48, C: 46, D: 32, E: 18, F: 33, G: 34, H: 35, I: 23, J: 36,
        K: 37, L: 38, M: 50, N: 49, O: 24, P: 25, Q: 16, R: 19, S: 31, T: 20,
        U: 22, V: 47, W: 17, X: 45, Y: 21, Z: 44,
        "1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 8, "8": 9, "9": 10, "0": 11,
        Escape: 1, Tab: 15, Space: 57, Return: 28, Backspace: 14, Delete: 111,
        Up: 103, Down: 108, Left: 105, Right: 106,
        F1: 59, F2: 60, F3: 61, F4: 62, F5: 63, F6: 64, F7: 65, F8: 66,
        F9: 67, F10: 68, F11: 87, F12: 88,
        Minus: 12, Equal: 13, Slash: 53, Backslash: 43, Semicolon: 39,
        Apostrophe: 40, Comma: 51, Dot: 52
    })
    readonly property var qtKeys: ({
        Escape: Qt.Key_Escape, Tab: Qt.Key_Tab, Space: Qt.Key_Space,
        Return: Qt.Key_Return, Backspace: Qt.Key_Backspace, Delete: Qt.Key_Delete,
        Up: Qt.Key_Up, Down: Qt.Key_Down, Left: Qt.Key_Left, Right: Qt.Key_Right,
        F1: Qt.Key_F1, F2: Qt.Key_F2, F3: Qt.Key_F3, F4: Qt.Key_F4, F5: Qt.Key_F5,
        F6: Qt.Key_F6, F7: Qt.Key_F7, F8: Qt.Key_F8, F9: Qt.Key_F9,
        F10: Qt.Key_F10, F11: Qt.Key_F11, F12: Qt.Key_F12
    })
    function kb(name) {
        const k = root.keybinds ? root.keybinds.keyboard : null
        const v = k ? k[name] : undefined
        return v !== undefined ? v : root.defaultKeybinds.keyboard[name]
    }
    function kbAny(event, name) {
        const v = root.kb(name)
        const specs = Array.isArray(v) ? v : [v]
        return specs.some(s => root.matchBind(event, s))
    }
    // spec: "Alt+F" | "Ctrl+C" | "F2" | "Tab" (modifiers any of Alt/Ctrl/Shift/Meta).
    function matchBind(event, spec) {
        if (!spec || typeof spec !== "string") return false
        const parts = spec.split("+")
        const keyName = parts.pop()
        let mods = 0
        for (const p of parts) {
            if (p === "Alt") mods |= Qt.AltModifier
            else if (p === "Ctrl") mods |= Qt.ControlModifier
            else if (p === "Shift") mods |= Qt.ShiftModifier
            else if (p === "Meta") mods |= Qt.MetaModifier
        }
        if ((event.modifiers & mods) !== mods) return false
        if (mods === 0 && (event.modifiers & (Qt.AltModifier | Qt.ControlModifier | Qt.MetaModifier))) return false
        const code = root.scanCodes[keyName]
        // nativeScanCode is the evdev code on some platforms, xkb keycode
        // (evdev + 8) on Wayland; accept either, then the Qt.Key fallback.
        if (code !== undefined && (event.nativeScanCode === code || event.nativeScanCode === code + 8)) return true
        const qk = root.qtKeys[keyName]
        if (qk !== undefined && event.key === qk) return true
        if (keyName === "Return" && (event.nativeScanCode === 96 || event.key === Qt.Key_Enter)) return true
        const qk2 = Qt["Key_" + keyName.toUpperCase()]
        return qk2 !== undefined && event.key === qk2
    }

    function bindLabel(name) {
        const v = root.kb(name)
        const specs = Array.isArray(v) ? v : [v]
        return specs.map(s => s === "Return" ? "Enter" : s === "Escape" ? "Esc" : s).join(" / ")
    }
    function hintText() {
        return "↑↓←→ · " + root.bindLabel("confirm") + " launch · type to search · "
            + root.bindLabel("filterAccount") + " filter · " + root.bindLabel("favorite") + " fav · "
            + root.bindLabel("categories") + " categories · " + root.bindLabel("covers") + " covers · "
            + root.bindLabel("close") + " close"
    }

    // ── Appearance parameters (tweak here, no other place needed) ──
    readonly property real selectedScale: 1.12    // card zoom when selected/hovered
    readonly property int animMs: 160             // selection animation duration, ms
    readonly property int selectedBorder: 4       // border width of selected card, px
    readonly property int cardW: 184              // card width, px
    readonly property int cardH: 280              // card height, px
    readonly property int cardGap: 16             // gap between cards, px

    property bool launcherVisible: false
    property bool loading: false
    property var games: []        // full catalog from steam.py
    property var filtered: []     // installed + account/search filters applied
    property var shelves: []      // [{title, items, start}] derived from filtered
    property var flatGames: []    // shelves concatenated; selected indexes this
    property string query: ""
    property string accountFilter: "" // "" = all, "proton" = proton-only, else account alias
    property string currentAlias: ""
    property int selected: 0
    property int iconVersion: 0   // bumped per catalog load; busts Image cache

    // ── User categories (ui/state.json via catalog) ──
    property var categories: []   // [{name, games:[ids]}]
    property bool catPickOpen: false
    property var catGame: null    // game being assigned in the picker
    property int catPickSelected: 0
    property bool catNameOpen: false
    property bool catNameForAssign: false
    property string catNameText: ""
    property string catError: ""

    // ── SteamGridDB variant picker ──
    property bool chooserOpen: false
    property bool loadingVariants: false
    property var chooserGame: null
    property var variants: []
    property int chooserSelected: 0
    property string chooserError: ""
    property bool coverImportOpen: false
    property string coverImportKind: "url"   // "url" | "file"
    property string coverImportText: ""
    property string coverImportError: ""

    function accountLabels() {
        const labels = [""]
        for (const g of games) {
            const label = g.kind === "proton" ? "proton" : g.account
            if (label && labels.indexOf(label) < 0) labels.push(label)
        }
        return labels
    }

    function rebuildShelves() {
        // Newest (most recently played) first; never-played last, by title.
        const byNovelty = (a, b) => (b.last_played - a.last_played)
            || a.title.localeCompare(b.title)
        const byTitle = (a, b) => a.title.localeCompare(b.title)
        const favs = filtered.filter(g => g.favorite).sort(byTitle)
        const inCategory = {}
        const catShelves = categories.map(c => ({
            title: c.name,
            items: filtered.filter(g => c.games.indexOf(g.id) >= 0).sort(byNovelty)
        }))
        catShelves.forEach(s => s.items.forEach(g => inCategory[g.id] = true))
        const rest = filtered.filter(g => !g.favorite && !inCategory[g.id])
            .sort(byNovelty)

        const out = []
        let start = 0
        const pushShelf = (title, items) => {
            if (items.length === 0) return
            out.push({ title: title, items: items, start: start })
            start += items.length
        }
        pushShelf("Favorites", favs)
        catShelves.forEach(s => pushShelf(s.title, s.items))
        pushShelf("All games", rest)
        shelves = out
        flatGames = []
        shelves.forEach(s => flatGames = flatGames.concat(s.items))
        if (selected >= flatGames.length)
            selected = Math.max(0, flatGames.length - 1)
    }

    function applyFilter() {
        // Not-installed games are hidden entirely (catalog carries the flag).
        let result = games.filter(g => g.installed)
        if (accountFilter === "proton")
            result = result.filter(g => g.kind === "proton")
        else if (accountFilter !== "")
            result = result.filter(g => g.account === accountFilter)
        if (query !== "")
            result = result.filter(g =>
                g.title.toLowerCase().indexOf(query.toLowerCase()) >= 0 ||
                g.id.toLowerCase().indexOf(query.toLowerCase()) >= 0)
        filtered = result
        rebuildShelves()
    }

    function selectedGame() {
        return flatGames[selected]
    }


    property bool launchToastVisible: false
    property string launchToastText: ""
    property string launchingId: ""
    property int launchDots: 0

    Timer {
        id: toastDotsTimer
        interval: 400; running: root.launchToastVisible; repeat: true
        onTriggered: root.launchDots = (root.launchDots + 1) % 4
    }
    Timer {
        id: toastHideTimer
        interval: 8000; repeat: false
        onTriggered: { root.launchToastVisible = false; root.launchingId = "" }
    }
    function launch(game) {
        if (!game) return
        if (root.launchToastVisible && root.launchingId === game.id) return
        root.launchingId = game.id
        root.launchToastText = "Launching " + game.title
        root.launchDots = 0
        root.launchToastVisible = true
        toastHideTimer.restart()
        Quickshell.execDetached(["python3", root.steamPy, game.id])
        root.launcherVisible = false
    }

    // Flat navigation across shelves: left/right walk the concatenated
    // list (wrapping), up/down keep the column in the neighbouring shelf.
    function moveAction(action) {
        if (flatGames.length === 0 || shelves.length === 0) return
        if (action === "left") {
            selected = selected > 0 ? selected - 1 : flatGames.length - 1
            return
        }
        if (action === "right") {
            selected = selected < flatGames.length - 1 ? selected + 1 : 0
            return
        }
        let si = 0
        for (let i = 0; i < shelves.length; i++) {
            const s = shelves[i]
            if (selected >= s.start && selected < s.start + s.items.length) si = i
        }
        const shelf = shelves[si]
        const col = selected - shelf.start
        if (action === "up" && si > 0) {
            const prev = shelves[si - 1]
            selected = prev.start + Math.min(col, prev.items.length - 1)
        } else if (action === "down" && si < shelves.length - 1) {
            const next = shelves[si + 1]
            selected = next.start + Math.min(col, next.items.length - 1)
        }
    }

    function toggleFavorite() {
        const game = selectedGame()
        if (!game || favProcess.running) return
        favProcess.command = ["python3", root.statePy, "toggle-fav", game.id]
        favProcess.running = true
    }

    // ── Categories ──
    function catPickItems() {
        const items = categories.map(c => ({ name: c.name, isNew: false }))
        items.push({ name: "+ New category…", isNew: true })
        return items
    }

    function openCatPick() {
        const game = selectedGame()
        if (!game) return
        catGame = game
        catError = ""
        catPickSelected = 0
        catPickOpen = true
    }

    function closeCatPick() { catPickOpen = false }

    function openCatName(forAssign) {
        catNameForAssign = forAssign
        catNameText = ""
        catError = ""
        catNameOpen = true
    }

    function closeCatName() { catNameOpen = false }

    function submitCatName() {
        const name = catNameText.trim()
        if (name === "") { catError = "Enter a category name"; return }
        closeCatName()
        const next = catNameForAssign && catGame
            ? ["toggle-category-game", name, catGame.id] : null
        stateCommand(["create-category", name], next)
        catPickOpen = false
    }

    function confirmCatPick() {
        const items = catPickItems()
        const item = items[catPickSelected]
        if (!item) return
        if (item.isNew) { openCatName(true); return }
        closeCatPick()
        if (catGame) stateCommand(["toggle-category-game", item.name, catGame.id], null)
    }

    function deleteSelectedCategory() {
        const items = catPickItems()
        const item = items[catPickSelected]
        if (!item || item.isNew) return
        closeCatPick()
        stateCommand(["delete-category", item.name], null)
    }

    // Sequential state.py runner: nextArgs (if any) runs right after args.
    property var stateQueue: []
    function stateCommand(args, nextArgs) {
        root.stateQueue.push({ args: args, next: nextArgs })
        if (!catProcess.running) root.startNextState()
    }

    function startNextState() {
        const job = root.stateQueue[0]
        if (!job) return
        catProcess.command = ["python3", root.statePy].concat(job.args)
        catProcess.running = true
    }

    function openChooser() {
        const game = selectedGame()
        if (!game || variantsProcess.running) return
        chooserGame = game
        chooserOpen = true
        chooserError = ""
        variants = []
        chooserSelected = 0
        loadingVariants = true
        variantsProcess.command = ["python3", root.sgdbPy, "list", game.id, game.appid || "", game.title]
        variantsProcess.running = true
    }

    function closeChooser() {
        chooserOpen = false
        loadingVariants = false
        coverImportOpen = false
    }

    function chooseVariant() {
        const v = variants[chooserSelected]
        if (!v || downloadProcess.running || importProcess.running) return
        if (v.special) { openCoverImport(v.special); return }
        chooserError = ""
        downloadProcess.command = ["python3", root.sgdbPy, "download", chooserGame.id, v.url]
        downloadProcess.running = true
    }

    function openCoverImport(kind) {
        coverImportKind = kind
        coverImportText = ""
        coverImportError = ""
        coverImportOpen = true
    }

    function closeCoverImport() { coverImportOpen = false }

    function submitCoverImport() {
        if (importProcess.running || !chooserGame) return
        const text = coverImportText.trim()
        if (!text) {
            coverImportError = coverImportKind === "url" ? "Enter an image URL" : "Enter a local image file path"
            return
        }
        coverImportError = ""
        importProcess.command = ["python3", root.sgdbPy,
            coverImportKind === "url" ? "save-url" : "save-file", chooserGame.id, text]
        importProcess.running = true
    }

    // Estimated columns for chooser gamepad moves (root level has no grid).
    function estColumns(cellW) {
        const w = Quickshell.screens.length > 0 ? Quickshell.screens[0].width : 1920
        return Math.max(1, Math.floor((w - 64) / cellW))
    }

    function moveChooser(action) {
        const cols = estColumns(190)
        if (action === "left") chooserSelected = Math.max(0, chooserSelected - 1)
        else if (action === "right") chooserSelected = Math.min(variants.length - 1, chooserSelected + 1)
        else if (action === "up") chooserSelected = Math.max(0, chooserSelected - cols)
        else if (action === "down") chooserSelected = Math.min(variants.length - 1, chooserSelected + cols)
    }

    function padAction(action) {
        if (!root.launcherVisible) {
            // Guide chord ("launch" in keys.json: Home+A / Start+A) opens
            // the menu. It must never launch a game directly.
            if (action === "launch") root.launcherVisible = true
            return
        }
        if (root.catNameOpen) {
            if (action === "back") root.closeCatName()
            else if (action === "confirm") {
                if (root.catNameText.trim() === "")
                    root.catNameText = "Category " + (root.categories.length + 1)
                root.submitCatName()
            }
            return
        }
        if (root.catPickOpen) {
            const n = root.catPickItems().length
            if (action === "back") root.closeCatPick()
            else if (action === "confirm") root.confirmCatPick()
            else if (action === "up") root.catPickSelected = Math.max(0, root.catPickSelected - 1)
            else if (action === "down") root.catPickSelected = Math.min(n - 1, root.catPickSelected + 1)
            return
        }
        if (root.coverImportOpen) {
            if (action === "back") root.closeCoverImport()
            else if (action === "confirm") root.submitCoverImport()
            return
        }
        if (root.chooserOpen) {
            if (action === "back") root.closeChooser()
            else if (action === "confirm" || action === "launch") root.chooseVariant()
            else root.moveChooser(action)
            return
        }
        if (action === "launch") root.launcherVisible = false
        else if (action === "confirm") root.launch(root.selectedGame())
        else if (action === "back") root.launcherVisible = false
        else if (action === "covers") root.openChooser()
        else if (action === "favorite") root.toggleFavorite()
        else if (action === "categories") root.openCatPick()
        else root.moveAction(action)
    }

    IpcHandler {
        target: "launcher"
        function toggle(): void { root.launcherVisible = !root.launcherVisible }
        // NOTE: not "show" -- the IPC dispatcher in this quickshell build
        // resolves show() to QWindow::show and the window never re-maps.
        function open(): void { root.launcherVisible = true }
        function hide(): void { root.launcherVisible = false }
    }

    Process {
        id: keysProcess
        command: ["cat", root.keysJsonPath]
        running: true
        property string output: ""

        stdout: SplitParser {
            onRead: data => keysProcess.output += data
        }

        stderr: SplitParser {
            onRead: data => console.error("keys.json:", data)
        }

        onExited: {
            let ok = false
            try {
                const parsed = JSON.parse(keysProcess.output)
                if (parsed && parsed.keyboard) { root.keybinds = parsed; ok = true }
            } catch (e) {}
            keysProcess.output = ""
            if (!ok && !root.keysFallback) {
                root.keysFallback = true
                keysProcess.command = ["cat", root.keysExamplePath]
                keysProcess.running = true
            }
        }
    }

// Hot-reload keybinds: edits to ui/keys.json apply without restarting the daemon.
Timer {
    interval: 2000; running: true; repeat: true
    onTriggered: {
        if (keysProcess.running) return
        if (root.keysFallback) {
            // keys.json invalid/missing: retry rarely instead of cat-ing
            // (and logging the error) every 2s; still picks up a later fix.
            if (++root.keysRetryTicks < 15) return
            root.keysRetryTicks = 0
        }
        root.keysFallback = false
        keysProcess.command = ["cat", root.keysJsonPath]
        keysProcess.running = true
    }
}

    Process {
        id: gamesProcess
        command: ["python3", root.steamPy, "--list", "--json"]
        property string output: ""

        stdout: SplitParser {
            onRead: data => gamesProcess.output += data
        }

        stderr: SplitParser {
            onRead: data => console.error("steam.py --list --json:", data)
        }

        onExited: {
            root.loading = false
            try {
                const result = JSON.parse(gamesProcess.output)
                root.games = result.games || []
                const cur = (result.accounts || []).find(a => a.current)
                root.currentAlias = cur ? cur.name : ""
                root.categories = result.categories || []
                root.iconVersion++
                root.applyFilter()
            } catch (e) {
                console.error("Failed to parse games JSON:", e)
            }
            gamesProcess.output = ""
        }
    }

    Process {
        id: favProcess
        running: false

        stdout: SplitParser {
            onRead: data => {}
        }

        stderr: SplitParser {
            onRead: data => console.error("state.py toggle-fav:", data)
        }

        onExited: root.reload()
    }

    Process {
        id: catProcess
        running: false
        property string output: ""

        stdout: SplitParser {
            onRead: data => catProcess.output += data
        }

        stderr: SplitParser {
            onRead: data => console.error("state.py:", data)
        }

        onExited: {
            try {
                const result = JSON.parse(catProcess.output)
                if (result.error) root.catError = result.error
            } catch (e) {}
            catProcess.output = ""
            const job = root.stateQueue.shift()
            if (job && job.next) {
                root.stateQueue.unshift({ args: job.next, next: null })
                root.startNextState()
            } else if (root.stateQueue.length > 0) {
                root.startNextState()
            } else {
                root.reload()
            }
        }
    }

    Process {
        id: variantsProcess
        running: false
        property string output: ""

        stdout: SplitParser {
            onRead: data => variantsProcess.output += data
        }

        stderr: SplitParser {
            onRead: data => console.error("sgdb.py list:", data)
        }

        onExited: {
            root.loadingVariants = false
            try {
                const result = JSON.parse(variantsProcess.output)
                if (result.error) root.chooserError = result.error
                root.variants = (result.variants || []).concat([
                    {special: "url", thumb: "", url: ""},
                    {special: "file", thumb: "", url: ""}])
            } catch (e) {
                root.chooserError = "Failed to parse sgdb.py output"
            }
            variantsProcess.output = ""
        }
    }

    Process {
        id: downloadProcess
        running: false
        property string output: ""

        stdout: SplitParser {
            onRead: data => downloadProcess.output += data
        }

        stderr: SplitParser {
            onRead: data => console.error("sgdb.py download:", data)
        }

        onExited: {
            try {
                const result = JSON.parse(downloadProcess.output)
                if (result.error || !result.path) {
                    root.chooserError = result.error || "Download failed"
                } else {
                    root.closeChooser()
                    root.reload(true)
                }
            } catch (e) {
                root.chooserError = "Failed to download cover"
            }
            downloadProcess.output = ""
        }
    }

    Process {
        id: importProcess
        running: false
        property string output: ""

        stdout: SplitParser {
            onRead: data => importProcess.output += data
        }

        stderr: SplitParser {
            onRead: data => console.error("sgdb.py import:", data)
        }

        onExited: {
            try {
                const result = JSON.parse(importProcess.output)
                if (result.error || !result.path) {
                    root.coverImportError = result.error || "Import failed"
                } else {
                    root.closeCoverImport()
                    root.closeChooser()
                    root.reload(true)
                }
            } catch (e) {
                root.coverImportError = "Failed to import cover"
            }
            importProcess.output = ""
        }
    }

    Process {
        id: gamepadProcess
        command: ["python3", root.gamepadPy]
        running: true

        stdout: SplitParser {
            onRead: data => {
                try {
                    const evt = JSON.parse(data)
                    if (evt.type === "action") root.padAction(evt.action)
                } catch (e) {}
            }
        }

        stderr: SplitParser {
            onRead: data => console.error("gamepad.py:", data)
        }
    }

    function reload(force) {
        root.loading = true
        if (gamesProcess.running) {
            if (!force) return
            // A catalog run started before a cover download would serve the
            // old icon; restart it so the fresh cache file is picked up.
            gamesProcess.running = false
            Qt.callLater(() => gamesProcess.running = true)
        } else {
            gamesProcess.running = true
        }
    }

    // Shared card face for shelf rows.
    component GameCard: Rectangle {
        id: card
        required property var game
        required property int flatIndex
        signal cardPressed(int idx)
        readonly property bool sel: flatIndex === root.selected
        width: root.cardW
        height: root.cardH
        clip: true
        color: "#1a222c"
        border.width: sel ? root.selectedBorder : (hoverArea.containsMouse ? 2 : 1)
        border.color: sel ? "#ffffff" : (hoverArea.containsMouse ? "#8fb8dd" : "#3a4756")
        scale: sel ? root.selectedScale : 1.0
        transformOrigin: Item.Center
        z: sel ? 5 : 1

        Behavior on scale {
            NumberAnimation { duration: root.animMs; easing.type: Easing.OutCubic }
        }

        Image {
            anchors.fill: parent
            visible: game.icon !== null && status === Image.Ready
            // cache:false + version query: a re-picked cover overwrites the
            // same cache path, and Qt's image cache would serve the old one.
            cache: false
            source: game.icon ? "file://" + game.icon + "?v=" + root.iconVersion : ""
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
        }

        Rectangle {
            anchors.fill: parent
            visible: !game.icon
            color: "#232f3d"
        }

        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 68
            color: "#b3000000"
        }

        Column {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 10
            spacing: 2

            Text {
                width: parent.width
                text: game.title
                color: "#ffffff"
                font.pixelSize: 16
                font.bold: true
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
            }

            Text {
                text: game.kind === "proton"
                    ? "proton · no account"
                    : game.kind + " · " + (game.account || "?")
                color: card.sel ? "#d7e6f5" : "#9aa7b4"
                font.pixelSize: 13
            }
        }

        Text {
            visible: game.favorite
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: 8
            text: "★"
            color: "#ffd75e"
            font.pixelSize: 20
            style: Text.Outline
            styleColor: "#000000"
        }

        MouseArea {
            id: hoverArea
            anchors.fill: parent
            hoverEnabled: true
            onEntered: root.selected = flatIndex
            onPressed: card.cardPressed(flatIndex)
            onClicked: root.selected = flatIndex
            onDoubleClicked: root.launch(game)
        }
    }

    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: win
            required property var modelData
            screen: modelData
            visible: root.launcherVisible
            color: "#990b0f14"
            implicitWidth: screen.width
            implicitHeight: screen.height
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "steam-launcher"
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
            WlrLayershell.exclusionMode: ExclusionMode.Ignore

            anchors.top: true
            anchors.left: true
            anchors.right: true
            anchors.bottom: true
            Item {
                id: rootItem
                anchors.fill: parent
                focus: true

                function grabFocus() {
                    forceActiveFocus()
                }

                Component.onCompleted: grabFocus()

                Connections {
                    target: root
                    function onLauncherVisibleChanged() {
                        if (root.launcherVisible) {
                            root.reload(false)
                            // Focus grab must land after the layer surface maps;
                            // a single callLater races the compositor.
                            Qt.callLater(() => Qt.callLater(rootItem.grabFocus))
                        }
                    }
                    function onChooserSelectedChanged() {
                        if (root.variants.length > 0)
                            chooserGrid.positionViewAtIndex(root.chooserSelected, GridView.Contain)
                    }
                    function onCatNameOpenChanged() {
                        if (root.catNameOpen)
                            Qt.callLater(() => catNameInput.forceActiveFocus())
                        else
                            Qt.callLater(() => rootItem.grabFocus())
                    }
                    function onCoverImportOpenChanged() {
                        if (root.coverImportOpen)
                            Qt.callLater(() => coverImportInput.forceActiveFocus())
                        else
                            Qt.callLater(() => rootItem.grabFocus())
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    onPressed: rootItem.grabFocus()
                    onClicked: root.launcherVisible = false
                }

                Keys.onPressed: event => {
                    // Binds come from ui/keys.json (kbAny/matchBind above):
                    // physical evdev scan codes, layout-independent.
                    if (root.catNameOpen) {
                        if (root.kbAny(event, "close")) root.closeCatName()
                        else if (root.kbAny(event, "confirm")) root.submitCatName()
                        else return
                        event.accepted = true
                        return
                    }
                    if (root.coverImportOpen) {
                        if (root.kbAny(event, "close")) root.closeCoverImport()
                        else if (root.kbAny(event, "confirm")) root.submitCoverImport()
                        else return
                        event.accepted = true
                        return
                    }
                    if (root.catPickOpen) {
                        const cn = root.catPickItems().length
                        if (root.kbAny(event, "close")) root.closeCatPick()
                        else if (root.kbAny(event, "confirm")) root.confirmCatPick()
                        else if (event.key === Qt.Key_Up) root.catPickSelected = Math.max(0, root.catPickSelected - 1)
                        else if (event.key === Qt.Key_Down) root.catPickSelected = Math.min(cn - 1, root.catPickSelected + 1)
                        else if (root.kbAny(event, "deleteCategory")) root.deleteSelectedCategory()
                        else return
                        event.accepted = true
                        return
                    }
                    if (root.chooserOpen) {
                        const ccols = Math.max(1, Math.floor(chooserGrid.width / 190))
                        if (root.kbAny(event, "close")) root.closeChooser()
                        else if (root.kbAny(event, "confirm")) root.chooseVariant()
                        else if (event.key === Qt.Key_Left) root.chooserSelected = Math.max(0, root.chooserSelected - 1)
                        else if (event.key === Qt.Key_Right) root.chooserSelected = Math.min(root.variants.length - 1, root.chooserSelected + 1)
                        else if (event.key === Qt.Key_Up) root.chooserSelected = Math.max(0, root.chooserSelected - ccols)
                        else if (event.key === Qt.Key_Down) root.chooserSelected = Math.min(root.variants.length - 1, root.chooserSelected + ccols)
                        else return
                        event.accepted = true
                        return
                    }
                    if (root.kbAny(event, "close")) {
                        if (root.query !== "") { root.query = ""; root.applyFilter() }
                        else root.launcherVisible = false
                    } else if (root.kbAny(event, "confirm")) {
                        root.launch(root.selectedGame())
                    } else if (event.key === Qt.Key_Left) {
                        root.moveAction("left")
                    } else if (event.key === Qt.Key_Right) {
                        root.moveAction("right")
                    } else if (event.key === Qt.Key_Up) {
                        root.moveAction("up")
                    } else if (event.key === Qt.Key_Down) {
                        root.moveAction("down")
                    } else if (event.key === Qt.Key_Backspace) {
                        root.query = root.query.slice(0, -1)
                        root.selected = 0
                        root.applyFilter()
                    } else if (root.kbAny(event, "filterAccount")) {
                        const labels = root.accountLabels()
                        const next = labels[(labels.indexOf(root.accountFilter) + 1) % labels.length]
                        root.accountFilter = next
                        root.selected = 0
                        root.applyFilter()
                    } else if (root.kbAny(event, "covers")) {
                        root.openChooser()
                    } else if (root.kbAny(event, "favorite")) {
                        root.toggleFavorite()
                    } else if (root.kbAny(event, "categories")) {
                        root.openCatPick()
                    } else if (root.kbAny(event, "newCategory")) {
                        root.catGame = null
                        root.openCatName(false)
                    } else if (event.text.length === 1 && event.modifiers === Qt.NoModifier) {
                        root.query += event.text
                        root.selected = 0
                        root.applyFilter()
                    } else {
                        return
                    }
                    event.accepted = true
                }

                Column {
                    anchors.fill: parent
                    anchors.margins: 32
                    anchors.bottomMargin: hintBar.implicitHeight + 16
                    spacing: 16

                    Text {
                        id: titleText
                        width: parent.width
                        text: "Games"
                        color: "#ffffff"
                        font.pixelSize: 28
                        font.bold: true
                    }

                    Text {
                        id: statusText
                        width: parent.width
                        text: root.filtered.length + " games · current account: "
                            + (root.currentAlias || "?")
                            + " · filter: " + (root.accountFilter || "all")
                            + (root.games.length > root.filtered.length && root.query === "" && root.accountFilter === ""
                                ? " · " + (root.games.length - root.games.filter(g => g.installed).length) + " not installed hidden" : "")
                            + (root.query !== "" ? " · search: " + root.query : "")
                            + (root.loading ? " · loading…" : "")
                        color: "#9aa7b4"
                        font.pixelSize: 15
                    }

                    Flickable {
                        id: shelfFlick
                        width: parent.width
                        height: Math.max(0, parent.height - titleText.implicitHeight
                            - statusText.implicitHeight - 2 * parent.spacing)
                        contentWidth: width
                        contentHeight: shelfColumn.implicitHeight
                        clip: true
                        flickableDirection: Flickable.VerticalFlick
                        boundsBehavior: Flickable.StopAtBounds

                        Column {
                            id: shelfColumn
                            width: parent.width
                            spacing: 26

                            Repeater {
                                model: root.shelves

                                delegate: Item {
                                    id: shelfItem
                                    required property var modelData
                                    width: shelfColumn.width
                                    height: 358

                                    Text {
                                        id: shelfTitle
                                        text: modelData.title + "  ·  " + modelData.items.length
                                        color: "#ffffff"
                                        font.pixelSize: 19
                                        font.bold: true
                                    }

                                    Flickable {
                                        id: rowFlick
                                        anchors.top: shelfTitle.bottom
                                        anchors.topMargin: 10
                                        width: parent.width
                                        height: root.cardH + 36
                                        contentWidth: row.implicitWidth
                                        contentHeight: height
                                        clip: true
                                        flickableDirection: Flickable.HorizontalFlick
                                        boundsBehavior: Flickable.StopAtBounds

                                        Row {
                                            id: row
                                            y: 18
                                            spacing: root.cardGap

                                            Repeater {
                                                model: modelData.items

                                                delegate: GameCard {
                                                    required property var modelData
                                                    required property int index
                                                    game: modelData
                                                    flatIndex: shelfItem.modelData.start + index
                                                    onCardPressed: idx => {
                                                        root.selected = idx
                                                        rootItem.grabFocus()
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    // Keep the selected card/shelf in view.
                                    Connections {
                                        target: root
                                        function onSelectedChanged() {
                                            const s = shelfItem.modelData
                                            if (root.selected < s.start || root.selected >= s.start + s.items.length)
                                                return
                                            const col = root.selected - s.start
                                            const x = col * (root.cardW + root.cardGap)
                                            if (x < rowFlick.contentX)
                                                rowFlick.contentX = x
                                            else if (x + root.cardW > rowFlick.contentX + rowFlick.width)
                                                rowFlick.contentX = x + root.cardW - rowFlick.width + 24
                                            const maxX = Math.max(0, rowFlick.contentWidth - rowFlick.width)
                                            rowFlick.contentX = Math.max(0, Math.min(rowFlick.contentX, maxX))
                                            if (shelfItem.y < shelfFlick.contentY)
                                                shelfFlick.contentY = shelfItem.y
                                            else if (shelfItem.y + shelfItem.height > shelfFlick.contentY + shelfFlick.height)
                                                shelfFlick.contentY = shelfItem.y + shelfItem.height - shelfFlick.height
                                        }
                                    }
                                }
                            }
                        }
                    }

                }
                Text {
                    id: hintBar
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.leftMargin: 32
                    anchors.rightMargin: 32
                    anchors.bottomMargin: 8
                    text: root.hintText()
                    color: "#b6c1ce"
                    font.pixelSize: 14
                    opacity: 1.0
                }

                Text {
                    anchors.centerIn: parent
                    visible: !root.loading && root.flatGames.length === 0 && !root.chooserOpen
                    text: "No installed games"
                    color: "#9aa7b4"
                    font.pixelSize: 20
                }

                // ── Category assignment picker overlay ──
                Item {
                    anchors.fill: parent
                    visible: root.catPickOpen
                    z: 22

                    Rectangle { anchors.fill: parent; color: "#d90b0f14" }

                    Column {
                        anchors.centerIn: parent
                        width: 640
                        spacing: 14

                        Text {
                            width: parent.width
                            text: "Categories for " + (root.catGame ? root.catGame.title : "")
                            color: "#ffffff"
                            font.pixelSize: 24
                            font.bold: true
                        }

                        Text {
                            width: parent.width
                            visible: root.catError !== ""
                            text: root.catError
                            color: "#e58a8a"
                            font.pixelSize: 15
                            wrapMode: Text.Wrap
                        }

                        Repeater {
                            model: root.catPickItems()

                            delegate: Rectangle {
                                required property var modelData
                                required property int index
                                readonly property bool sel: index === root.catPickSelected
                                width: 640
                                height: 56
                                radius: 14
                                color: sel ? "#2a3a4d" : "#161e28"
                                border.width: sel ? 3 : 1
                                border.color: sel ? "#ffffff" : "#3a4756"
                                scale: sel ? 1.04 : 1.0
                                transformOrigin: Item.Center
                                z: sel ? 5 : 1

                                Behavior on scale {
                                    NumberAnimation { duration: root.animMs; easing.type: Easing.OutCubic }
                                }

                                Text {
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.leftMargin: 18
                                    text: modelData.name
                                    color: "#ffffff"
                                    font.pixelSize: 19
                                    font.bold: sel
                                }

                                Text {
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.rightMargin: 18
                                    visible: !modelData.isNew && root.catGame
                                        && root.categories.some(c => c.name === modelData.name
                                            && c.games.indexOf(root.catGame.id) >= 0)
                                    text: "✓"
                                    color: "#ffd75e"
                                    font.pixelSize: 22
                                    font.bold: true
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onEntered: root.catPickSelected = index
                                    onPressed: rootItem.grabFocus()
                                    onClicked: root.catPickSelected = index
                                    onDoubleClicked: root.confirmCatPick()
                                }
                            }
                        }

                        Text {
                            text: "↑↓ navigate · Enter toggle game in category · Del delete category · Esc back"
                            color: "#71808f"
                            font.pixelSize: 13
                        }
                    }
                }

                // ── New category name overlay ──
                Item {
                    anchors.fill: parent
                    visible: root.catNameOpen
                    z: 23

                    Rectangle { anchors.fill: parent; color: "#d90b0f14" }

                    Column {
                        anchors.centerIn: parent
                        width: 560
                        spacing: 14

                        Text {
                            width: parent.width
                            text: "New category name"
                            color: "#ffffff"
                            font.pixelSize: 24
                            font.bold: true
                        }

                        Text {
                            width: parent.width
                            visible: root.catError !== ""
                            text: root.catError
                            color: "#e58a8a"
                            font.pixelSize: 15
                            wrapMode: Text.Wrap
                        }

                        Rectangle {
                            width: parent.width
                            height: 58
                            radius: 12
                            color: "#161e28"
                            border.width: 2
                            border.color: "#ffffff"

                            TextInput {
                                id: catNameInput
                                anchors.fill: parent
                                anchors.margins: 14
                                verticalAlignment: Text.AlignVCenter
                                color: "#ffffff"
                                font.pixelSize: 20
                                clip: true
                                onTextChanged: root.catNameText = text
                                Keys.onPressed: event => {
                                    if (root.kbAny(event, "confirm")) { root.submitCatName(); event.accepted = true }
                                    else if (root.kbAny(event, "close")) { root.closeCatName(); event.accepted = true }
                                }
                            }
                        }

                        Text {
                            text: "Enter create · Esc cancel"
                            color: "#71808f"
                            font.pixelSize: 13
                        }
                    }
                }

                // ── SteamGridDB variant picker overlay ──
                Item {
                    anchors.fill: parent
                    visible: root.chooserOpen
                    z: 20

                    Rectangle {
                        anchors.fill: parent
                        color: "#d90b0f14"
                    }

                    Column {
                        anchors.fill: parent
                        anchors.margins: 32
                        spacing: 16

                        Text {
                            width: parent.width
                            text: "Covers for " + (root.chooserGame ? root.chooserGame.title : "")
                                + (root.variants.length > 2 ? " · " + (root.variants.length - 2) : "")
                            color: "#ffffff"
                            font.pixelSize: 24
                            font.bold: true
                        }

                        Text {
                            width: parent.width
                            visible: root.chooserError !== ""
                            text: root.chooserError
                            color: "#e58a8a"
                            font.pixelSize: 15
                            wrapMode: Text.Wrap
                        }

                        Text {
                            visible: root.loadingVariants
                            text: "Loading variants from SteamGridDB…"
                            color: "#9aa7b4"
                            font.pixelSize: 15
                        }

                        GridView {
                            id: chooserGrid
                            width: parent.width
                            height: parent.height - 150
                            cellWidth: 190
                            cellHeight: 286
                            clip: true
                            model: root.variants
                            keyNavigationEnabled: false
                            focus: false

                            delegate: Rectangle {
                                id: chooserCard
                                required property var modelData
                                required property int index
                                readonly property bool sel: index === root.chooserSelected
                                width: 176
                                height: 264
                                clip: true
                                color: "#1a222c"
                                border.width: sel ? root.selectedBorder : (hoverArea2.containsMouse ? 2 : 1)
                                border.color: sel ? "#ffffff" : (hoverArea2.containsMouse ? "#8fb8dd" : "#3a4756")
                                scale: sel ? root.selectedScale : 1.0
                                transformOrigin: Item.Center
                                z: sel ? 5 : 1

                                Behavior on scale {
                                    NumberAnimation { duration: root.animMs; easing.type: Easing.OutCubic }
                                }

                                Image {
                                    anchors.fill: parent
                                    cache: false
                                    source: modelData.thumb || modelData.url || ""
                                    fillMode: Image.PreserveAspectCrop
                                    asynchronous: true
                                }

                                Text {
                                    anchors.centerIn: parent
                                    visible: !!modelData.special
                                    text: modelData.special === "url" ? "+ URL\nimage link" : "+ File\nlocal path"
                                    color: "#cfe3f5"
                                    font.pixelSize: 20
                                    font.bold: true
                                    horizontalAlignment: Text.AlignHCenter
                                }

                                MouseArea {
                                    id: hoverArea2
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onEntered: root.chooserSelected = index
                                    onPressed: rootItem.grabFocus()
                                    onClicked: root.chooserSelected = index
                                    onDoubleClicked: root.chooseVariant()
                                }
                            }
                        }

                        Text {
                            text: "↑↓←→ navigate · " + root.bindLabel("confirm") + " save cover · +URL/+File tiles import your own · " + root.bindLabel("close") + " back"
                            height: 16
                            verticalAlignment: Text.AlignVCenter
                            color: "#4f5a66"
                            font.pixelSize: 11
                            opacity: 0.85
                        }
                    }
                }

                // ── Cover import (URL / local file) overlay ──
                Item {
                    anchors.fill: parent
                    visible: root.coverImportOpen
                    z: 24

                    Rectangle { anchors.fill: parent; color: "#d90b0f14" }

                    Column {
                        anchors.centerIn: parent
                        width: 640
                        spacing: 14

                        Text {
                            width: parent.width
                            text: root.coverImportKind === "url" ? "Cover from URL" : "Cover from file"
                            color: "#ffffff"
                            font.pixelSize: 24
                            font.bold: true
                        }

                        Text {
                            width: parent.width
                            visible: root.coverImportError !== ""
                            text: root.coverImportError
                            color: "#e58a8a"
                            font.pixelSize: 15
                            wrapMode: Text.Wrap
                        }

                        Rectangle {
                            width: parent.width
                            height: 58
                            radius: 12
                            color: "#161e28"
                            border.width: 2
                            border.color: "#ffffff"

                            TextInput {
                                id: coverImportInput
                                anchors.fill: parent
                                anchors.margins: 14
                                verticalAlignment: Text.AlignVCenter
                                color: "#ffffff"
                                font.pixelSize: 18
                                clip: true
                                onTextChanged: root.coverImportText = text
                                Keys.onPressed: event => {
                                    if (root.kbAny(event, "confirm")) { root.submitCoverImport(); event.accepted = true }
                                    else if (root.kbAny(event, "close")) { root.closeCoverImport(); event.accepted = true }
                                }
                            }
                        }

                        Text {
                            text: (root.coverImportKind === "url"
                                ? "Paste a direct image link (jpg/png/webp) · "
                                : "Path to a local image file, ~/ works · ")
                                + "Enter import · Esc cancel"
                            color: "#71808f"
                            font.pixelSize: 13
                        }
                    }
                }
            }
        }
    }

    // Launch toast: its own overlay panel, stays visible after the launcher hides.
    Variants {
        model: Quickshell.screens

        PanelWindow {
            required property var modelData
            screen: modelData
            visible: root.launchToastVisible
            color: "transparent"
            implicitWidth: screen.width
            implicitHeight: 52
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "steam-launcher-toast"
            exclusionMode: ExclusionMode.Ignore
            anchors.top: true
            anchors.left: true
            anchors.right: true

            Item {
                anchors.fill: parent
                Rectangle {
                    anchors.centerIn: parent
                    width: toastLabel.implicitWidth + 28
                    height: 38
                    color: "#161e28"
                    border.color: "#3a4756"
                    border.width: 1
                    Text {
                        id: toastLabel
                        anchors.centerIn: parent
                        text: root.launchToastText + ".".repeat(root.launchDots)
                        color: "#e8eef4"
                        font.pixelSize: 14
                    }
                }
            }
        }
    }
}
