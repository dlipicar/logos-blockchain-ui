import QtQuick

// Watches the running blockchain node via `blockchain_ui_backend`
// (`refreshOverview()` + reactive `view_state_changed_event` properties) and
// synthesizes `infoJson` / `timeInfoJson` and sync/staleness telemetry in the
// exact shape consumed by NodeDashboardView, LeaderRewardsView, ExplorerView,
// and MiningView.
Item {
    id: root

    // --- Input ---
    property var backend: null
    // True once the view module replica is ready (logosd owns node lifecycle).
    property bool running: false

    // --- Output ---
    readonly property string infoJson: d.infoJson
    readonly property string error: d.error
    readonly property string timeInfoJson: d.timeInfoJson

    readonly property bool synced: d.synced
    readonly property bool modeOnline: d.modeOnline
    readonly property bool hasBeenOnline: d.hasBeenOnline

    readonly property bool stale: d.retryMs >= d.staleAfterMs && !d.progressFresh
    readonly property int nextPollSeconds: d.nextPollSeconds
    readonly property int silentSeconds: d.silentSeconds

    readonly property bool genesisPending: d.genesisUnixMs > 0 && d.genesisUnixMs > Date.now()
    readonly property double genesisUnixMs: d.genesisUnixMs

    readonly property bool stalled:
        root.running && !d.synced && d.retryMs === 0 && d.progressStalled
    readonly property bool streamEnded: false

    // True once at least one overview poll succeeded or backend reported non-offline syncMode.
    readonly property bool hasAnswered: d.hasAnswered

    // --- API ---
    function nodeProvedAlive() {
        d.noteProgress()
        if (d.retryMs === 0 || !root.running)
            return
        d.retryMs = 0
        d.nextPollSeconds = 0
        if (statusTimer.running)
            statusTimer.restart()
    }

    function pollNow() {
        d.poll()
    }

    QtObject {
        id: d

        property bool hasAnswered: false
        property string error: ""
        property bool synced: false
        property bool hasBeenOnline: false
        property int offlineReadings: 0
        readonly property int syncedDropReadings: 3

        readonly property int pollBaseMs: synced ? 12000 : 4000
        readonly property int pollMaxMs: 64 * 1000
        readonly property int retryBaseMs: 2000
        readonly property int staleAfterMs: 16000
        property int retryMs: 0
        property int nextPollSeconds: 0
        property double lastOkAt: 0
        property int silentSeconds: 0

        property double lastProgressAt: 0
        property string heightSeen: ""
        property bool progressFresh: false
        property bool progressStalled: false

        readonly property int progressFreshMs: 90000
        readonly property int progressStallMs: 600000

        readonly property string syncMode:
            root.backend && root.backend.syncMode ? String(root.backend.syncMode) : "offline"

        readonly property bool modeOnline: syncMode === "online"

        readonly property double genesisUnixMs: {
            const raw = root.backend && root.backend.genesisTime ? Number(root.backend.genesisTime) : 0
            if (!isFinite(raw) || raw <= 0)
                return 0
            // `time_info.genesis_time` may be Unix seconds (< 1e12) or ms.
            return raw < 1000000000000 ? raw * 1000 : raw
        }

        // Synthesize upstream `get_cryptarchia_info` JSON shape reactively from backend replica.
        readonly property string infoJson: {
            if (!root.backend || (syncMode === "offline" && !d.hasAnswered))
                return ""
            const obj = {
                mode: syncMode === "online" ? "Online"
                    : syncMode === "bootstrapping" ? "Bootstrapping"
                    : syncMode === "other" ? "Other" : "Offline",
                slot: String(root.backend.tipSlot || "0"),
                height: String(root.backend.tipHeight || "0"),
                tip: String(root.backend.tipHash || ""),
                lib: String(root.backend.libHash || ""),
                lib_slot: String(root.backend.libSlot || "0")
            }
            return JSON.stringify(obj)
        }

        // Synthesize upstream `get_time_info` JSON shape reactively from backend replica.
        readonly property string timeInfoJson: {
            if (!root.backend || !d.hasAnswered)
                return ""
            const obj = {
                current_epoch: Number(root.backend.currentEpoch || 0),
                current_slot: String(root.backend.currentSlot || "0"),
                genesis_time_unix_ms: d.genesisUnixMs
            }
            return JSON.stringify(obj)
        }

        function formatErr(err) {
            if (!err) return "request failed"
            if (typeof err === "string") return err
            const f = err.failure || err.error || err
            if (typeof f === "string") return f
            if (f && f.detail && typeof f.detail === "object") {
                const dmsg = f.detail.detail || f.detail.message || f.detail.code
                if (dmsg) return String(dmsg)
            }
            const msg = (f && ((typeof f.detail === "string" && f.detail) || f.message || f.reason || f.code))
                     || ((typeof err.detail === "string" && err.detail) || err.message || err.reason || err.code)
            if (msg) return String(msg)
            try {
                const j = JSON.stringify(err)
                if (j && j !== "{}") return j
            } catch (e) {}
            return "request failed"
        }

        function noteProgress() {
            d.lastProgressAt = Date.now()
        }

        function applySyncReading() {
            if (d.modeOnline) {
                d.offlineReadings = 0
                d.synced = true
                d.hasBeenOnline = true
                return
            }
            d.offlineReadings += 1
            if (!d.synced || d.offlineReadings >= d.syncedDropReadings)
                d.synced = false
        }

        function reset() {
            d.hasAnswered = false
            d.error = ""
            d.synced = false
            d.hasBeenOnline = false
            d.offlineReadings = 0
            d.retryMs = 0
            d.nextPollSeconds = 0
            d.lastProgressAt = 0
            d.lastOkAt = 0
            d.silentSeconds = 0
            d.heightSeen = ""
            d.progressFresh = false
            d.progressStalled = false
        }

        function onPollSuccess(res) {
            if (res && res.failure) {
                d.onPollFailure(d.formatErr(res))
                return
            }
            d.hasAnswered = true
            d.error = ""
            d.retryMs = 0
            d.nextPollSeconds = 0
            d.lastOkAt = Date.now()
            d.silentSeconds = 0
            d.applySyncReading()

            const h = (res && res.tipHeight !== undefined)
                ? String(res.tipHeight)
                : (root.backend ? String(root.backend.tipHeight || "") : "")
            if (h.length > 0 && h !== d.heightSeen) {
                d.heightSeen = h
                d.noteProgress()
            }
            d.scheduleNext()
        }

        function onPollFailure(message) {
            d.error = d.formatErr(message)
            d.retryMs = d.retryMs === 0
                ? d.retryBaseMs
                : Math.min(d.retryMs * 2, d.pollMaxMs)
            d.nextPollSeconds = Math.ceil(d.retryMs / 1000)
            d.scheduleNext()
        }

        function scheduleNext() {
            if (root.running)
                statusTimer.restart()
        }

        function poll() {
            if (!root.running || !root.backend)
                return
            const call = root.backend.refreshOverview()
            if (!call || typeof call.then !== "function")
                return
            call.then(
                function(result) { d.onPollSuccess(result) },
                function(err) { d.onPollFailure(err) }
            )
        }
    }

    // Track reactive updates pushed by `view_state_changed_event` even between polls.
    Connections {
        target: root.backend
        enabled: root.backend !== null
        ignoreUnknownSignals: true
        function onSyncModeChanged() {
            if (d.syncMode !== "offline") {
                d.hasAnswered = true
                d.applySyncReading()
            }
        }
        function onTipHeightChanged() {
            const h = root.backend ? String(root.backend.tipHeight || "") : ""
            if (h.length > 0 && h !== d.heightSeen) {
                d.heightSeen = h
                d.noteProgress()
            }
        }
    }

    onRunningChanged: {
        d.reset()
        if (root.running) {
            d.lastOkAt = Date.now()
            if (d.syncMode !== "offline") {
                d.hasAnswered = true
                d.applySyncReading()
            }
            d.poll()
        } else {
            statusTimer.stop()
        }
    }

    Timer {
        id: statusTimer
        repeat: false
        interval: d.retryMs > 0 ? d.retryMs : d.pollBaseMs
        onTriggered: d.poll()
    }

    Timer {
        interval: 1000
        repeat: true
        running: root.running
        onTriggered: {
            const since = Date.now() - d.lastProgressAt
            d.progressFresh = d.lastProgressAt > 0 && since < d.progressFreshMs
            d.progressStalled = d.lastProgressAt > 0 && since > d.progressStallMs
            d.silentSeconds = d.lastOkAt > 0
                ? Math.max(0, Math.floor((Date.now() - d.lastOkAt) / 1000))
                : 0
        }
    }

    Timer {
        interval: 1000
        repeat: true
        running: root.stale
        onTriggered: {
            if (d.nextPollSeconds > 0)
                d.nextPollSeconds -= 1
        }
    }
}
