import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "BlockchainBackendEnums.js" as BlockchainBackend
import "Units.js" as Units

// Authentic Logos Blockchain UI adapted to `blockchain_ui_backend` over
// `LogosQmlBridge` v2 on `logos-core-nim` (`logosd` manages the node lifecycle).
Rectangle {
    id: root

    readonly property string moduleName: "blockchain_ui"
    readonly property var backend: typeof logos !== "undefined" && logos
        ? logos.module(moduleName) : null

    property bool ready: false
    property bool everReady: false
    onReadyChanged: if (root.ready) root.everReady = true

    // Four reactive CborListSource models from `blockchain_ui_backend`.
    readonly property var accountsModel: typeof logos !== "undefined" && logos
        ? logos.model(moduleName, "accounts", true) : null
    readonly property var blockModel: typeof logos !== "undefined" && logos
        ? logos.model(moduleName, "blocks", true) : null
    readonly property var rawClaimsModel: typeof logos !== "undefined" && logos
        ? logos.model(moduleName, "claims", true) : null
    readonly property var pendingSpendsModel: typeof logos !== "undefined" && logos
        ? logos.model(moduleName, "pending_spends", true) : null

    // Reactive properties from `blockchain_ui_backend` replica (never undefined).
    readonly property string syncMode:
        (backend && backend.syncMode) ? String(backend.syncMode) : "offline"
    readonly property string chainId:
        (backend && backend.chainId) ? String(backend.chainId) : ""
    readonly property string peerId:
        (backend && backend.peerId) ? String(backend.peerId) : ""
    readonly property string nodeVersion:
        (backend && backend.nodeVersion) ? String(backend.nodeVersion) : ""
    readonly property string nodeCommit:
        (backend && backend.nodeCommit) ? String(backend.nodeCommit) : ""
    readonly property string forkDigestHex:
        (backend && backend.forkDigestHex) ? String(backend.forkDigestHex) : ""
    readonly property int peersTotal:
        (backend && backend.peersTotal !== undefined) ? Number(backend.peersTotal) : -1
    readonly property int connectionsTotal:
        (backend && backend.connectionsTotal !== undefined) ? Number(backend.connectionsTotal) : -1
    readonly property int discoveredPeers:
        (backend && backend.discoveredPeers !== undefined) ? Number(backend.discoveredPeers) : 0
    readonly property bool powMiningActive:
        Boolean(backend && backend.powMiningActive)
    readonly property bool powRewardsEnabled:
        Boolean(backend && backend.powRewardsEnabled)
    readonly property bool powAutoClaimArmed:
        Boolean(backend && backend.powAutoClaimArmed)
    readonly property int powClaimableTickets:
        (backend && backend.powClaimableTickets) ? Number(backend.powClaimableTickets) : 0
    readonly property string blendDeclarationState:
        (backend && backend.blendDeclarationState) ? String(backend.blendDeclarationState) : "not-declared"
    readonly property bool blendIsCore:
        Boolean(backend && backend.blendIsCore)
    readonly property string blendEpochPeersHealthy:
        (backend && backend.blendEpochPeersHealthy) ? String(backend.blendEpochPeersHealthy) : "0"
    readonly property string blendMinimumStake:
        (backend && backend.blendMinimumStake) ? String(backend.blendMinimumStake) : "0"
    readonly property bool remoteMode:
        Boolean(backend && backend.remoteMode)
    readonly property bool canSpend:
        backend ? Boolean(backend.canSpend) : false
    readonly property bool canManageKeys:
        backend ? Boolean(backend.canManageKeys) : false
    readonly property bool canPowMine:
        backend ? Boolean(backend.canPowMine) : false
    readonly property bool pendingNextStartKeyBanner:
        Boolean(backend && backend.pendingNextStartKeyBanner)
    readonly property bool uncertainSpendBanner:
        Boolean(backend && backend.uncertainSpendBanner)
    readonly property string lastError:
        (backend && backend.lastError) ? _d.formatErr(backend.lastError) : ""

    // Derived upstream BlockchainStatus enum from `logosd`-managed `syncMode`.
    readonly property int nodeStatus: {
        if (!root.ready || !root.backend)
            return -1
        if (root.syncMode === "online" || root.syncMode === "bootstrapping" || root.syncMode === "other")
            return BlockchainBackend.Running
        if (monitor.hasAnswered)
            return BlockchainBackend.Running
        if (root.lastError.length > 0 || monitor.error.length > 0)
            return BlockchainBackend.Error
        return BlockchainBackend.Starting
    }

    readonly property bool nodeRunning:
        root.ready && root.backend !== null
        && root.nodeStatus === BlockchainBackend.Running

    readonly property int blendRole: {
        if (!root.nodeRunning)
            return BlockchainBackend.Unknown
        if (root.blendIsCore)
            return BlockchainBackend.Core
        if (monitor.modeOnline || root.blendDeclarationState !== "not-declared")
            return BlockchainBackend.Edge
        return BlockchainBackend.Unknown
    }

    // In Basecamp on logos-core-nim, `logosd` manages the blockchain node
    // lifecycle & config, so we never trap the user in OnboardingFlow.
    property bool setupOpen: false
    readonly property bool hasConfig: root.ready && root.backend !== null

    Connections {
        target: typeof logos !== "undefined" && logos ? logos : null
        ignoreUnknownSignals: true

        function onViewModuleReadyChanged(mod, isReady) {
            if (mod !== root.moduleName)
                return
            root.ready = isReady && root.backend !== null
            if (root.ready)
                _d.refreshAll()
        }

        function onViewModuleCrashed(mod) {
            if (mod !== root.moduleName)
                return
            root.ready = false
            stopFailedToast.show(qsTr("Backend disconnected"),
                                 qsTr("blockchain_ui_backend stopped unexpectedly."))
        }
    }

    Component.onCompleted: {
        root.ready = root.backend !== null
            && typeof logos !== "undefined" && logos
            && logos.isViewModuleReady(root.moduleName)
        if (root.ready)
            _d.refreshAll()
    }

    // Clipboard handled in GUI process via hidden TextEdit.
    function copyText(text) {
        clipboardHelper.text = text || ""
        clipboardHelper.selectAll()
        clipboardHelper.copy()
        clipboardHelper.deselect()
        clipboardHelper.text = ""
    }

    TextEdit {
        id: clipboardHelper
        visible: false
    }

    LogosToast {
        id: keystoreBackupToast
        z: 1
        width: Math.min(560, root.width - 2 * Theme.spacing.xxlarge)
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Theme.spacing.large
        severity: LogosNotice.Success
    }

    LogosToast {
        id: stopFailedToast
        z: 1
        width: Math.min(560, root.width - 2 * Theme.spacing.xxlarge)
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Theme.spacing.large
        duration: 10000
    }

    // Node status monitor driven by `refreshOverview()` + reactive replica updates.
    NodeStatusMonitor {
        id: monitor
        backend: root.backend
        running: root.ready
    }

    readonly property string nodeOffReason: {
        if (!root.ready || !root.backend)
            return qsTr("Connecting to the blockchain backend…")
        if (root.nodeStatus === BlockchainBackend.Error)
            return root.lastError.length > 0
                ? root.lastError
                : (monitor.error.length > 0 ? monitor.error : qsTr("Blockchain node is unreachable."))
        if (root.nodeStatus === BlockchainBackend.Starting)
            return qsTr("Connecting to the managed blockchain node…")
        if (root.nodeRunning)
            return monitor.synced ? "" : qsTr("The node is still catching up.")
        return qsTr("Blockchain node is offline.")
    }

    readonly property int nodeOffSeverity: {
        if (root.nodeStatus === BlockchainBackend.Error)
            return LogosNotice.Error
        return LogosNotice.Info
    }

    // Incoming blocks prove liveness and schedule a coalesced claims refresh.
    Connections {
        target: root.blockModel
        enabled: root.blockModel !== null
        ignoreUnknownSignals: true
        function onRowsInserted() {
            monitor.nodeProvedAlive()
            _d.vouchersDirty = true
            leaderRewardsView.blockArrived()
        }
    }

    // Auto-load recent blocks once when `tipSlot` becomes non-zero and table is empty.
    Connections {
        target: root.backend
        enabled: root.backend !== null
        ignoreUnknownSignals: true
        function onTipSlotChanged() {
            _d.maybeLoadRecentBlocks()
        }
    }

    // Coalesced claims refresh after incoming blocks.
    Timer {
        interval: 2500
        repeat: true
        running: root.nodeRunning && monitor.modeOnline
        onTriggered: {
            if (_d.vouchersDirty) {
                _d.vouchersDirty = false
                _d.refreshClaims()
            }
        }
    }

    // Periodic PoW claims poll while viewing Mining tab.
    Timer {
        interval: 10000
        repeat: true
        running: root.nodeRunning && opPage.sectionIndex === 4
        onTriggered: _d.refreshClaims()
    }

    // Uptime counter while online.
    Timer {
        interval: 1000
        repeat: true
        running: root.nodeRunning && monitor.synced
        onTriggered: _d.uptimeSeconds += 1
    }

    onNodeRunningChanged: {
        _d.miningError = ""
        if (!root.nodeRunning)
            _d.uptimeSeconds = 0
    }

    // ---- Reactive collectors over `CborListSource` models ----

    // 1. Collect `accountsModel` into `accountRows`, `accountBalances`, `walletFunded`.
    Instantiator {
        id: accountCollector
        model: root.accountsModel
        delegate: QtObject {
            required property var model
            readonly property string addr: (model && model.addressHex) ? String(model.addressHex) : ""
            readonly property string bal: (model && model.balanceLepta) ? String(model.balanceLepta) : "0"
            readonly property int notes: (model && model.notesTotal !== undefined) ? Number(model.notesTotal) : 0
            onAddrChanged: rebuildAccountsTimer.restart()
            onBalChanged: rebuildAccountsTimer.restart()
            onNotesChanged: rebuildAccountsTimer.restart()
        }
        onObjectAdded: rebuildAccountsTimer.restart()
        onObjectRemoved: rebuildAccountsTimer.restart()
    }

    Timer {
        id: rebuildAccountsTimer
        interval: 20
        repeat: false
        onTriggered: _d.rebuildAccountDerived()
    }

    // 2. Collect `rawClaimsModel` + `pendingSpendsModel` into filtered ListModels & dashboard stats.
    Instantiator {
        id: claimsCollector
        model: root.rawClaimsModel
        delegate: QtObject {
            required property var model
            readonly property string cid: (model && model.claimId) ? String(model.claimId) : ""
            readonly property string kind: (model && model.kind) ? String(model.kind) : ""
            readonly property string amt: (model && model.amountLepta) ? String(model.amountLepta) : "0"
            readonly property string addr: (model && model.addressHex) ? String(model.addressHex) : ""
            readonly property string nf: (model && model.nullifierHex) ? String(model.nullifierHex) : ""
            readonly property string exp: (model && model.slotsUntilExpiry) ? String(model.slotsUntilExpiry) : ""
            readonly property string st: (model && model.status) ? String(model.status) : ""
            onKindChanged: rebuildClaimsTimer.restart()
            onAmtChanged: rebuildClaimsTimer.restart()
            onExpChanged: rebuildClaimsTimer.restart()
            onStChanged: rebuildClaimsTimer.restart()
        }
        onObjectAdded: rebuildClaimsTimer.restart()
        onObjectRemoved: rebuildClaimsTimer.restart()
    }

    Instantiator {
        id: pendingCollector
        model: root.pendingSpendsModel
        delegate: QtObject {
            required property var model
            readonly property string rid: (model && model.requestIdHex) ? String(model.requestIdHex) : ""
            readonly property string kind: (model && model.kind) ? String(model.kind) : ""
            readonly property string recip: (model && model.recipientHex) ? String(model.recipientHex) : ""
            readonly property string amt: (model && model.amountLepta) ? String(model.amountLepta) : "0"
            readonly property string st: (model && model.status) ? String(model.status) : ""
            readonly property string tx: (model && model.txHashHex) ? String(model.txHashHex) : ""
            onStChanged: rebuildClaimsTimer.restart()
            onTxChanged: rebuildClaimsTimer.restart()
        }
        onObjectAdded: rebuildClaimsTimer.restart()
        onObjectRemoved: rebuildClaimsTimer.restart()
    }

    Timer {
        id: rebuildClaimsTimer
        interval: 25
        repeat: false
        onTriggered: _d.rebuildClaimDerived()
    }

    ListModel { id: leaderClaimsListModel }
    ListModel { id: miningClaimsListModel }

    QtObject {
        id: _d

        property bool vouchersDirty: false
        property bool initialBlocksLoaded: false
        property int uptimeSeconds: 0

        // Accounts derived
        property var accountRows: []
        property var accountBalances: ({})
        property bool walletFunded: false

        // Claims / Stake / PoW derived
        property string stakeTotal: ""
        property int stakeNoteCount: 0
        property var stakeAddresses: []
        property string vouchersJson: ""
        property string vouchersClaimableLepta: "0"
        property int vouchersTotalFromRpc: 0
        property bool claimsLoaded: false
        property string claimsError: ""
        property int soonestExpirySlots: -1
        property int soonestExpiryCount: 0
        property int earnedClaimsSubmitted: 0
        property int powClaimsSubmitted: 0
        property bool leaderPendingOnly: false
        property bool miningPendingOnly: false

        // Blend details from `refreshBlend()`
        property string blendNodeId: ""
        property string blendStakeKeyHex: ""
        property string blendEstimatedReward: "0"
        property int blendActivationDelayEpochs: 0
        property int blendWithdrawalDelayEpochs: 0
        property string blendStatusMessage: ""
        property bool blendStatusIsError: false

        // PoW action feedback
        property string miningError: ""
        property bool claimBusy: false
        property bool claimSuccess: false
        property string claimMessage: ""
        property string autoClaimMessage: ""

        function formatErr(err) {
            if (!err) return "unknown error"
            if (typeof err === "string") return err
            const f = err.failure || err.error || err
            if (typeof f === "string") return f
            const msg = (f && (f.detail || f.message || f.reason || f.code))
                     || (err.detail || err.message || err.reason || err.code)
            if (msg) return String(msg)
            try {
                const j = JSON.stringify(err)
                if (j && j !== "{}") return j
            } catch (e) {}
            return "request failed"
        }

        function errorText(err) {
            return qsTr("Error: %1").arg(_d.formatErr(err))
        }

        // Unwraps both transport errors and `{ failure: { code, detail } }` unions.
        function watchCall(pendingCall, onOk, onErr) {
            if (!pendingCall || typeof logos === "undefined" || !logos) {
                if (onErr) onErr("backend unavailable")
                return
            }
            logos.watch(
                pendingCall,
                function(res) {
                    if (res && res.failure) {
                        if (onErr) onErr(_d.formatErr(res))
                    } else if (onOk) {
                        onOk(res || ({}))
                    }
                },
                function(err) {
                    if (onErr) onErr(_d.formatErr(err))
                }
            )
        }

        function shortHex(hex) {
            const s = String(hex || "")
            return s.length > 14 ? (s.substring(0, 6) + "…" + s.substring(s.length - 4)) : s
        }

        function rebuildAccountDerived() {
            const rows = []
            const balances = {}
            let funded = false
            for (let i = 0; i < accountCollector.count; ++i) {
                const o = accountCollector.objectAt(i)
                if (!o || o.addr.length === 0)
                    continue
                const norm = o.addr.toLowerCase().replace(/^0x/, "")
                balances[norm] = o.bal
                if (o.bal.length > 0 && o.bal !== "0" && /^[0-9]+$/.test(o.bal))
                    funded = true
                const role = o.notes > 0 ? qsTr("%n note(s)", "", o.notes) : ""
                rows.push({
                    address: o.addr,
                    name: "",
                    roleLabel: role,
                    label: shortHex(o.addr) + (role.length > 0 ? (" · " + role) : ""),
                    balance: o.bal
                })
            }
            _d.accountRows = rows
            _d.accountBalances = balances
            _d.walletFunded = funded
        }

        function rebuildClaimDerived() {
            let agedCount = 0
            const agedAddrsMap = {}
            const agedAddrs = []
            const vouchers = []
            let minExp = -1
            let minExpCount = 0

            for (let i = 0; i < claimsCollector.count; ++i) {
                const o = claimsCollector.objectAt(i)
                if (!o) continue
                if (o.kind === "aged-note") {
                    agedCount += 1
                    if (o.addr.length > 0 && !agedAddrsMap[o.addr]) {
                        agedAddrsMap[o.addr] = true
                        agedAddrs.push(o.addr)
                    }
                } else if (o.kind === "leader") {
                    vouchers.push({
                        commitment: o.cid,
                        nullifier: o.nf,
                        amount: o.amt
                    })
                } else if (o.kind === "pow") {
                    if (o.exp.length > 0 && /^[0-9]+$/.test(o.exp)) {
                        const s = Number(o.exp)
                        if (minExp < 0 || s < minExp) {
                            minExp = s
                            minExpCount = 1
                        } else if (s === minExp) {
                            minExpCount += 1
                        }
                    }
                }
            }

            _d.stakeNoteCount = agedCount
            _d.stakeAddresses = agedAddrs
            _d.soonestExpirySlots = minExp
            _d.soonestExpiryCount = minExpCount

            if (_d.claimsLoaded || vouchers.length > 0) {
                const perAmt = vouchers.length > 0 ? vouchers[0].amount : "0"
                _d.vouchersJson = JSON.stringify({
                    tip: (root.backend && root.backend.tipHash) ? String(root.backend.tipHash) : "",
                    reward_amount: perAmt,
                    total_claimable: _d.vouchersClaimableLepta,
                    vouchers: vouchers
                })
            }

            // Populate leaderClaimsListModel & miningClaimsListModel from pendingSpendsModel.
            leaderClaimsListModel.clear()
            miningClaimsListModel.clear()
            let leaderSubmitted = 0
            let powSubmitted = 0

            for (let j = 0; j < pendingCollector.count; ++j) {
                const p = pendingCollector.objectAt(j)
                if (!p) continue
                const isFinal = (p.st === "included" || p.st === "declared")
                const isActive = (p.st === "pending" || p.st === "submitted" || p.st === "running" || p.st === "interrupted")
                if (p.kind === "leader-claim") {
                    if (isActive) leaderSubmitted += 1
                    if (!_d.leaderPendingOnly || !isFinal) {
                        leaderClaimsListModel.append({
                            value: p.amt || "0",
                            payee: p.recip || "",
                            txHash: p.tx || "",
                            blockId: "",
                            slot: "",
                            confirmed: isFinal,
                            slotsToFinality: isFinal ? 0 : 1
                        })
                    }
                } else if (p.kind === "pow-claim") {
                    if (isActive) powSubmitted += 1
                    if (!_d.miningPendingOnly || !isFinal) {
                        miningClaimsListModel.append({
                            value: p.amt || "0",
                            payee: p.recip || "",
                            txHash: p.tx || "",
                            blockId: "",
                            slot: "",
                            confirmed: isFinal,
                            slotsToFinality: isFinal ? 0 : 1
                        })
                    }
                }
            }

            _d.earnedClaimsSubmitted = leaderSubmitted
            _d.powClaimsSubmitted = powSubmitted
        }

        function maybeLoadRecentBlocks() {
            if (_d.initialBlocksLoaded || !root.ready || !root.backend)
                return
            const tip = Number(root.backend.tipSlot || "0")
            if (!isFinite(tip) || tip <= 0)
                return
            if (root.blockModel && Number(root.blockModel.count || 0) > 0) {
                _d.initialBlocksLoaded = true
                return
            }
            _d.initialBlocksLoaded = true
            const fromSlot = Math.max(0, tip - 49)
            _d.watchCall(
                root.backend.loadBlocks({ from_slot: fromSlot, to_slot: tip }),
                function() {},
                function() { _d.initialBlocksLoaded = false }
            )
        }

        function refreshAccounts() {
            if (!root.ready || !root.backend)
                return
            _d.watchCall(
                root.backend.refreshAccounts(),
                function() { rebuildAccountsTimer.restart() },
                function() {}
            )
        }

        function refreshClaims() {
            if (!root.ready || !root.backend)
                return
            _d.watchCall(
                root.backend.refreshClaims(),
                function(ok) {
                    _d.claimsLoaded = true
                    _d.claimsError = ""
                    _d.stakeTotal = String(ok.aged_notes_total_lepta || "0")
                    _d.vouchersTotalFromRpc = Number(ok.vouchers_total || 0)
                    _d.vouchersClaimableLepta = String(ok.vouchers_claimable_lepta || "0")
                    rebuildClaimsTimer.restart()
                },
                function(err) {
                    _d.claimsError = err
                }
            )
        }

        function refreshBlend() {
            if (!root.ready || !root.backend)
                return
            _d.watchCall(
                root.backend.refreshBlend(),
                function(ok) {
                    _d.blendNodeId = String(ok.node_id || "")
                    _d.blendStakeKeyHex = String(ok.stake_key_hex || "")
                    _d.blendEstimatedReward = String(ok.estimated_reward_lepta || "0")
                    _d.blendActivationDelayEpochs = Number(ok.activation_delay_epochs || 0)
                    _d.blendWithdrawalDelayEpochs = Number(ok.withdrawal_unlock_delay_epochs || 0)
                },
                function() {}
            )
        }

        function refreshAll() {
            if (!root.ready || !root.backend)
                return
            monitor.pollNow()
            _d.refreshAccounts()
            _d.refreshClaims()
            _d.refreshBlend()
            _d.maybeLoadRecentBlocks()
        }

        function claimPowRewards(addressHex) {
            if (!root.backend)
                return
            _d.claimBusy = true
            _d.claimSuccess = false
            _d.claimMessage = ""
            const params = (addressHex && addressHex.length > 0)
                ? { claim_address_hex: addressHex } : ({})
            _d.watchCall(
                root.backend.powClaim(params),
                function(ok) {
                    _d.claimBusy = false
                    if (ok.uncertain) {
                        _d.claimSuccess = false
                        _d.claimMessage = String(ok.warning_message || qsTr("Claim outcome uncertain — check Pending Spends."))
                    } else {
                        _d.claimSuccess = true
                        _d.claimMessage = qsTr("Claim submitted: %1").arg(ok.tx_hash_hex || ok.request_id_hex || ok.status || "")
                    }
                    _d.refreshClaims()
                },
                function(err) {
                    _d.claimBusy = false
                    _d.claimSuccess = false
                    _d.claimMessage = qsTr("Claim failed: %1").arg(err)
                }
            )
        }
    }

    color: Theme.palette.background

    // Connecting spinner while replica initializes.
    ColumnLayout {
        anchors.centerIn: parent
        visible: !root.ready
        spacing: Theme.spacing.medium
        LogosText {
            Layout.alignment: Qt.AlignHCenter
            text: qsTr("Connecting to blockchain backend...")
            color: Theme.palette.textSecondary
            font.pixelSize: Theme.typography.secondaryText
        }
        LogosSpinner { Layout.alignment: Qt.AlignHCenter; running: !root.ready }
    }

    // Main authentic Blockchain Node page (shown immediately once ready).
    Item {
        anchors.fill: parent
        visible: root.ready && !root.setupOpen

        ColumnLayout {
            id: opPage
            anchors.fill: parent
            anchors.margins: Theme.spacing.large
            spacing: Theme.spacing.medium

            // 0 Node · 1 Rewards · 2 Explorer · 3 Wallet · 4 Mining · 5 Settings
            readonly property int sectionIndex: sectionTabs.currentIndex
            readonly property bool nodeRunning: root.nodeRunning
            readonly property bool miningActive: root.powMiningActive

            // ---- Header: identity + Fund/Stop Mining + Refresh ----
            GridLayout {
                id: header
                Layout.fillWidth: true
                columns: header.stacked ? 2 : 3
                columnSpacing: Theme.spacing.medium
                rowSpacing: Theme.spacing.medium

                readonly property bool stacked: header.width < headerMark.Layout.preferredWidth
                    + headerTitle.implicitWidth + 2 * header.columnSpacing
                    + fundMiningButton.implicitWidth + headerButtons.spacing
                    + refreshAllButton.implicitWidth

                LogosIcon {
                    id: headerMark
                    Layout.preferredWidth: Theme.size.controlSmall
                    Layout.preferredHeight: Theme.size.controlSmall
                    Layout.alignment: Qt.AlignVCenter
                    source: Qt.resolvedUrl("logos.svg")
                    color: Theme.palette.text
                }

                LogosText {
                    id: headerTitle
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    text: qsTr("Blockchain Node")
                    color: Theme.palette.text
                    font.pixelSize: Theme.typography.titleText
                    font.weight: Theme.typography.weightBold
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }

                RowLayout {
                    id: headerButtons
                    Layout.columnSpan: header.stacked ? 2 : 1
                    Layout.fillWidth: header.stacked
                    spacing: Theme.spacing.medium

                    LogosButton {
                        id: fundMiningButton
                        objectName: "fundMiningButton"
                        Layout.fillWidth: header.stacked
                        Layout.preferredWidth: header.stacked ? 1 : -1
                        text: opPage.miningActive ? qsTr("Stop Mining") : qsTr("Fund")
                        enabled: opPage.nodeRunning && root.canPowMine && !root.remoteMode
                                 && (opPage.miningActive || monitor.synced)
                        LogosToolTip {
                            text: qsTr("Mining runs until you stop it")
                            placement: LogosToolTip.Placement.Bottom
                            visible: fundMiningButton.hovered
                        }
                        onClicked: {
                            if (!root.backend)
                                return
                            _d.miningError = ""
                            _d.watchCall(
                                opPage.miningActive ? root.backend.powStopMining()
                                                    : root.backend.powStartMining(),
                                function() { _d.refreshClaims() },
                                function(err) { _d.miningError = _d.errorText(err) }
                            )
                        }
                    }

                    LogosButton {
                        id: refreshAllButton
                        objectName: "nodeRunButton"
                        Layout.fillWidth: header.stacked
                        Layout.preferredWidth: header.stacked ? 1 : -1
                        variant: LogosButton.Variant.Primary
                        text: qsTr("Refresh")
                        enabled: root.ready
                        onClicked: {
                            _d.initialBlocksLoaded = false
                            _d.refreshAll()
                        }
                    }
                }
            }

            // ---- [G473] Next-Start Key Activation Banner ----
            LogosNotice {
                objectName: "nextStartKeyBanner"
                Layout.fillWidth: true
                shown: root.pendingNextStartKeyBanner
                severity: LogosNotice.Warning
                title: qsTr("Key activates at next start")
                message: qsTr("New key activates at next-start of blockchain_module.")
                closable: true
                onDismissed: {
                    if (root.backend)
                        _d.watchCall(root.backend.dismissNextStartKeyBanner(), function() {}, function() {})
                    shown = Qt.binding(function() { return root.pendingNextStartKeyBanner })
                }
                actions: [
                    LogosButton {
                        text: qsTr("Restart blockchain_module")
                        onClicked: {
                            if (typeof logos !== "undefined" && logos)
                                logos.request("restartModule", { module: "blockchain_module" }, function() {})
                        }
                    }
                ]
            }

            // ---- [G763] Uncertain Spend Warning Banner ----
            LogosNotice {
                objectName: "uncertainSpendBanner"
                Layout.fillWidth: true
                shown: root.uncertainSpendBanner
                severity: LogosNotice.Error
                title: qsTr("Spend outcome uncertain")
                message: qsTr("Spend outcome uncertain — never auto-retry with new ID. Poll status in Wallet → Pending Spends.")
                closable: false
                actions: [
                    LogosButton {
                        text: qsTr("Open Pending Spends")
                        onClicked: {
                            sectionTabs.currentIndex = 3
                            walletView.openPendingSpends()
                        }
                    }
                ]
            }

            // ---- [G758] Remote Read-Only Mode Banner ----
            LogosNotice {
                objectName: "remoteModeBanner"
                Layout.fillWidth: true
                shown: root.remoteMode
                severity: LogosNotice.Warning
                title: qsTr("Remote Read-Only Mode")
                message: qsTr("Wallet spends, key management, and PoW mining are disabled.")
                closable: false
            }

            LogosTabBar {
                id: sectionTabs
                objectName: "sectionTabs"
                Layout.fillWidth: true

                LogosTabButton {
                    objectName: "tabNode"
                    text: qsTr("Node")
                    font.pixelSize: Theme.typography.secondaryText
                }
                LogosTabButton {
                    objectName: "tabRewards"
                    text: qsTr("Rewards")
                    font.pixelSize: Theme.typography.secondaryText
                }
                LogosTabButton {
                    objectName: "tabExplorer"
                    text: qsTr("Explorer")
                    font.pixelSize: Theme.typography.secondaryText
                }
                LogosTabButton {
                    objectName: "tabWallet"
                    text: qsTr("Wallet")
                    font.pixelSize: Theme.typography.secondaryText
                }
                LogosTabButton {
                    objectName: "tabMining"
                    text: qsTr("Mining")
                    font.pixelSize: Theme.typography.secondaryText
                }
                LogosTabButton {
                    objectName: "tabSettings"
                    text: qsTr("Settings")
                    font.pixelSize: Theme.typography.secondaryText
                }
            }

            StackLayout {
                id: operationStack
                Layout.fillWidth: true
                Layout.fillHeight: true
                currentIndex: opPage.sectionIndex

                // ---- Section 0: Node ----
                NodeDashboardView {
                    objectName: "nodeDashboard"
                    status: root.nodeStatus
                    connected: root.ready && root.backend !== null
                    moduleReachable: root.ready
                    everConnected: root.everReady
                    statusMessage: monitor.error || root.lastError
                    offerDatabaseReset: false
                    nodeRecovering: false
                    infoJson: monitor.infoJson
                    timeInfoJson: monitor.timeInfoJson
                    vouchersJson: _d.vouchersJson
                    stakeTotal: _d.stakeTotal
                    stakeNoteCount: _d.stakeNoteCount
                    earnedTotal: ""
                    earnedClaimCount: 0
                    claimsCountingSince: ""
                    earnedClaimsSubmitted: _d.earnedClaimsSubmitted
                    earnedClaimsPending: 0
                    walletFunded: _d.walletFunded
                    stakeAddresses: _d.stakeAddresses
                    peerId: root.peerId
                    peerCount: root.peersTotal
                    connectionCount: root.connectionsTotal
                    nodeCpuPercent: -1
                    nodeMemoryMb: -1
                    cpuCount: 1
                    nodeDiskUsedMb: -1
                    nodeDiskFreeMb: -1
                    blendRole: root.blendRole
                    synced: monitor.synced
                    hasBeenOnline: monitor.hasBeenOnline
                    statusStale: monitor.stale
                    statusNextPollSeconds: monitor.nextPollSeconds
                    statusSilentSeconds: monitor.silentSeconds
                    syncStalled: monitor.stalled
                    blockStreamEnded: monitor.streamEnded
                    genesisPending: monitor.genesisPending
                    genesisUnixMs: monitor.genesisUnixMs
                    uptimeSeconds: _d.uptimeSeconds
                    miningActive: opPage.miningActive
                    miningError: _d.miningError
                    powRewardsClaimed: 0
                    powRewardsLepta: ""
                    powClaimsSubmitted: _d.powClaimsSubmitted
                    powClaimsPending: 0
                    claimableTickets: root.powClaimableTickets
                    powActive: opPage.miningActive && root.powClaimableTickets > 0
                    keystorePresent: false
                    keysBackedUp: true
                }

                // ---- Section 1: Rewards ----
                LogosScrollView {
                    id: rewardsScroll

                    LeaderRewardsView {
                        id: leaderRewardsView
                        width: rewardsScroll.availableWidth
                        height: Math.max(rewardsScroll.availableHeight, implicitHeight)
                        nodeOffSeverity: root.nodeOffSeverity
                        vouchersJson: _d.vouchersJson
                        submittedCount: _d.earnedClaimsSubmitted
                        pendingCount: 0
                        claimsModel: leaderClaimsListModel
                        nodeOffReason: root.nodeOffReason
                        timeInfoJson: monitor.timeInfoJson

                        onClaimLeaderRewardsRequested: function() {
                            if (!root.backend) {
                                leaderRewardsView.setLeaderClaimError(qsTr("Backend not connected."))
                                return
                            }
                            _d.watchCall(
                                root.backend.leaderClaim(),
                                function(ok) {
                                    if (ok.uncertain) {
                                        leaderRewardsView.setLeaderClaimError(
                                            String(ok.warning_message || qsTr("Claim outcome uncertain — poll Pending Spends.")))
                                    } else {
                                        leaderRewardsView.setLeaderClaimResult(
                                            String(ok.tx_hash_hex || ok.request_id_hex || ok.status || qsTr("Submitted")),
                                            true)
                                    }
                                    _d.refreshClaims()
                                },
                                function(err) {
                                    leaderRewardsView.setLeaderClaimError(err)
                                }
                            )
                        }
                        onCopyToClipboard: (text) => root.copyText(text)
                        onHistoryPendingOnlyChanged: function(pendingOnly) {
                            _d.leaderPendingOnly = pendingOnly
                            rebuildClaimsTimer.restart()
                        }
                        onOpenInExplorerRequested: function(id) {
                            if (!id || id.length === 0)
                                return
                            sectionTabs.currentIndex = 2
                            explorerView.searchFor(id)
                        }
                    }
                }

                // ---- Section 2: Explorer ----
                ExplorerView {
                    id: explorerView
                    nodeOffSeverity: root.nodeOffSeverity
                    nodeOffReason: root.nodeOffReason
                    nodeRunning: opPage.nodeRunning
                    nodeReportedState: monitor.infoJson.length > 0
                    blockModel: root.blockModel

                    onSearchRequested: function(id) {
                        const fail = function(why) { explorerView.setError(id, why) }
                        if (!root.backend) {
                            fail(qsTr("Not connected to the blockchain backend."))
                            return
                        }
                        const cleaned = String(id || "").trim()
                        // Lookup block first, then fall back to transaction.
                        _d.watchCall(
                            root.backend.getBlock({ header_id_hex: cleaned }),
                            function(b) {
                                if (b && b.found) {
                                    const payload = {
                                        header: {
                                            slot: String(b.slot || "0"),
                                            version: "Bedrock",
                                            parent_block: String(b.parent_id_hex || ""),
                                            body_root: String(b.body_root_hex || ""),
                                            proof_of_leadership: {
                                                leader_key: String(b.leader_key_hex || "")
                                            }
                                        },
                                        tx_total: Number(b.tx_total || 0),
                                        uncles_total: Number(b.uncles_total || 0),
                                        transactions: []
                                    }
                                    explorerView.setBlockResult(cleaned, JSON.stringify(payload, null, 2))
                                    return
                                }
                                _d.watchCall(
                                    root.backend.getTransaction({ tx_hash_hex: cleaned }),
                                    function(tx) {
                                        if (tx && tx.found) {
                                            explorerView.setTransactionResult(
                                                cleaned,
                                                JSON.stringify({
                                                    tx_hash: String(tx.tx_hash_hex || cleaned),
                                                    fork_digest: String(tx.fork_digest_hex || ""),
                                                    ops_total: Number(tx.ops_total || 0),
                                                    op_kinds: tx.op_kinds || []
                                                }, null, 2))
                                        } else {
                                            explorerView.setNotFound(cleaned)
                                        }
                                    },
                                    function(err) { fail(err) }
                                )
                            },
                            function(blockErr) {
                                // If block lookup errored (e.g. invalid format), try tx lookup before failing.
                                _d.watchCall(
                                    root.backend.getTransaction({ tx_hash_hex: cleaned }),
                                    function(tx) {
                                        if (tx && tx.found) {
                                            explorerView.setTransactionResult(
                                                cleaned,
                                                JSON.stringify({
                                                    tx_hash: String(tx.tx_hash_hex || cleaned),
                                                    fork_digest: String(tx.fork_digest_hex || ""),
                                                    ops_total: Number(tx.ops_total || 0),
                                                    op_kinds: tx.op_kinds || []
                                                }, null, 2))
                                        } else {
                                            fail(blockErr)
                                        }
                                    },
                                    function() { fail(blockErr) }
                                )
                            }
                        )
                    }
                    onCopyToClipboard: (text) => root.copyText(text)
                }

                // ---- Section 3: Wallet ----
                WalletView {
                    id: walletView
                    objectName: "walletView"
                    nodeOffSeverity: root.nodeOffSeverity
                    nodeOffReason: root.nodeOffReason
                    accountsModel: root.accountsModel
                    pendingSpendsModel: root.pendingSpendsModel
                    accountRows: _d.accountRows
                    accountBalances: _d.accountBalances
                    nodeRunning: opPage.nodeRunning
                    canSpend: root.canSpend
                    canManageKeys: root.canManageKeys
                    remoteMode: root.remoteMode
                    lezChannelId: ""

                    onRefreshAccountsRequested: _d.refreshAccounts()

                    onTransferRequested: function(fromKeyHex, toKeyHex, amountTokens) {
                        if (!root.backend)
                            return
                        const amountLepta = Units.toLepta(amountTokens)
                        if (!amountLepta || amountLepta.length === 0) {
                            walletView.setTransferError(qsTr("Invalid transfer amount."))
                            return
                        }
                        _d.watchCall(
                            root.backend.transferFunds({
                                change_public_key_hex: fromKeyHex,
                                funding_public_keys_hex: [fromKeyHex],
                                recipient_public_key_hex: toKeyHex,
                                amount_lepta: amountLepta
                            }),
                            function(ok) {
                                if (ok.uncertain) {
                                    walletView.setTransferError(
                                        String(ok.warning_message || qsTr("Spend outcome uncertain — poll Pending Spends.")))
                                } else {
                                    walletView.setTransferHash(String(ok.tx_hash_hex || ok.request_id_hex || ""))
                                    _d.refreshAccounts()
                                }
                            },
                            function(err) { walletView.setTransferError(err) }
                        )
                    }

                    onGetNotesRequested: function(addressHex, optionalTipHex) {
                        if (!root.backend)
                            return
                        const req = { address_hex: addressHex }
                        if (optionalTipHex && optionalTipHex.length > 0)
                            req.tip_hex = optionalTipHex
                        _d.watchCall(
                            root.backend.getWalletNotes(req),
                            function(ok) {
                                const rawNotes = (ok && ok.notes) ? ok.notes : []
                                const mapped = []
                                for (let i = 0; i < rawNotes.length; ++i) {
                                    mapped.push({
                                        id: String(rawNotes[i].note_id_hex || ""),
                                        value: String(rawNotes[i].value_lepta || "0")
                                    })
                                }
                                walletView.setNotes(addressHex, JSON.stringify({
                                    tip: String(ok.tip_hash || ""),
                                    notes: mapped
                                }))
                            },
                            function(err) { walletView.setNotesError(addressHex, err) }
                        )
                    }

                    onSubmitRequested: function() {
                        walletView.setSubmitResult(
                            false,
                            qsTr("Channel deposit submission is not yet exposed by blockchain_module v3."))
                    }

                    onPollSpendStatusRequested: function(requestIdHex) {
                        if (!root.backend)
                            return
                        _d.watchCall(
                            root.backend.pollSpendStatus({ request_id_hex: requestIdHex }),
                            function(ok) {
                                const msg = qsTr("Spend %1…: %2%3")
                                    .arg(String(ok.request_id_hex || requestIdHex).slice(0, 8))
                                    .arg(String(ok.status || "unknown"))
                                    .arg(ok.tx_hash_hex ? (" (tx " + String(ok.tx_hash_hex).slice(0, 10) + "…)") : "")
                                walletView.setSpendPollResult(msg, Boolean(ok.uncertain))
                            },
                            function(err) { walletView.setSpendPollResult(err, true) }
                        )
                    }

                    onGenerateKeyRequested: function(title, keyType) {
                        if (!root.backend)
                            return
                        _d.watchCall(
                            root.backend.generateKey({ title: title, key_type: keyType }),
                            function(ok) {
                                walletView.setKeyResult(
                                    String(ok.title || title),
                                    String(ok.public_key_hex || ""),
                                    String(ok.applies || "next-start"))
                            },
                            function(err) { walletView.setKeyError(err) }
                        )
                    }

                    onAddPlacedKeyRequested: function(title, keyType) {
                        if (!root.backend)
                            return
                        _d.watchCall(
                            root.backend.addPlacedKey({ title: title, key_type: keyType }),
                            function(ok) {
                                walletView.setKeyResult(
                                    String(ok.title || title),
                                    String(ok.public_key_hex || ""),
                                    String(ok.applies || "next-start"))
                            },
                            function(err) { walletView.setKeyError(err) }
                        )
                    }

                    onCopyToClipboard: (text) => root.copyText(text)
                }

                // ---- Section 4: Mining ----
                LogosScrollView {
                    id: miningScroll

                    MiningView {
                        id: miningView
                        width: miningScroll.availableWidth
                        height: Math.max(miningScroll.availableHeight, implicitHeight)
                        nodeOffSeverity: root.nodeOffSeverity
                        nodeRunning: opPage.nodeRunning
                        submittedCount: _d.powClaimsSubmitted
                        pendingCount: 0
                        powRewardsLepta: ""
                        claimsModel: miningClaimsListModel
                        nodeOffReason: root.nodeOffReason
                        timeInfoJson: monitor.timeInfoJson
                        accounts: _d.accountRows

                        claimableTickets: root.powClaimableTickets
                        soonestExpirySlots: _d.soonestExpirySlots
                        soonestExpiryCount: _d.soonestExpiryCount
                        claimableLoaded: _d.claimsLoaded
                        claimableError: _d.claimsError

                        miningActive: opPage.miningActive
                        chainOnline: monitor.modeOnline
                        powStatusKnown: _d.claimsLoaded
                        powRewardsEnabled: root.powRewardsEnabled
                        autoClaimArmed: root.powAutoClaimArmed
                        autoClaimSelfDisarmed: false
                        autoClaimTick: 0
                        autoClaimTickUnit: ""
                        claimTargets: []
                        accountBalances: _d.accountBalances

                        claimBusy: _d.claimBusy
                        claimSuccess: _d.claimSuccess
                        claimMessage: _d.claimMessage
                        autoClaimMessage: _d.autoClaimMessage

                        onClaimRequested: function(addressHex) { _d.claimPowRewards(addressHex) }
                        onAutoClaimTargetsSaveRequested: function() {
                            miningView.autoClaimSetupFailed(
                                qsTr("Auto-claim targets are configured in logosd's blockchain module config."))
                        }
                        onAutoClaimToggled: function() {
                            _d.autoClaimMessage = qsTr("Auto-claim runtime toggle is managed by logosd node configuration.")
                        }
                        onHistoryPendingOnlyChanged: function(pendingOnly) {
                            _d.miningPendingOnly = pendingOnly
                            rebuildClaimsTimer.restart()
                        }
                        onOpenInExplorerRequested: function(id) {
                            if (!id || id.length === 0)
                                return
                            sectionTabs.currentIndex = 2
                            explorerView.searchFor(id)
                        }
                    }
                }

                // ---- Section 5: Settings (+ logosd Runtime & Blend Network) ----
                LogosScrollView {
                    id: settingsScroll

                    ColumnLayout {
                        width: settingsScroll.availableWidth
                        spacing: Theme.spacing.large

                        BlendNetworkCard {
                            Layout.fillWidth: true
                            ready: root.ready
                            nodeVersion: root.nodeVersion
                            nodeCommit: root.nodeCommit
                            forkDigestHex: root.forkDigestHex
                            discoveredPeers: root.discoveredPeers
                            remoteMode: root.remoteMode
                            canSpend: root.canSpend
                            blendDeclarationState: root.blendDeclarationState
                            blendIsCore: root.blendIsCore
                            blendEpochPeersHealthy: root.blendEpochPeersHealthy
                            blendMinimumStake: root.blendMinimumStake
                            blendNodeId: _d.blendNodeId
                            blendStakeKeyHex: _d.blendStakeKeyHex
                            blendEstimatedReward: _d.blendEstimatedReward
                            blendActivationDelayEpochs: _d.blendActivationDelayEpochs
                            blendWithdrawalDelayEpochs: _d.blendWithdrawalDelayEpochs
                            blendStatusMessage: _d.blendStatusMessage
                            blendStatusIsError: _d.blendStatusIsError

                            onRefreshBlendRequested: _d.refreshBlend()
                            onRemoteModeToggled: function(enabled) {
                                if (!root.backend) return
                                _d.watchCall(
                                    root.backend.setRemoteMode({ remote_mode: enabled }),
                                    function() {},
                                    function(err) {
                                        _d.blendStatusIsError = true
                                        _d.blendStatusMessage = err
                                    }
                                )
                            }
                            onRestartBlockchainRequested: {
                                if (typeof logos !== "undefined" && logos)
                                    logos.request("restartModule", { module: "blockchain_module" }, function() {})
                            }
                            onBlendJoinConfirmed: function(locator, noteIdHex) {
                                if (!root.backend) return
                                const params = {
                                    locator: locator,
                                    acknowledge_stake_lock_warning: true
                                }
                                if (noteIdHex && noteIdHex.length > 0)
                                    params.service_note_id_hex = noteIdHex
                                _d.watchCall(
                                    root.backend.blendJoinAsCoreNode(params),
                                    function(ok) {
                                        if (ok.uncertain) {
                                            _d.blendStatusIsError = true
                                            _d.blendStatusMessage = String(ok.warning_message || qsTr("Blend join outcome uncertain."))
                                        } else {
                                            _d.blendStatusIsError = false
                                            _d.blendStatusMessage = qsTr("Blend core node declared: %1")
                                                .arg(String(ok.declaration_id_hex || ok.request_id_hex || ""))
                                            _d.refreshBlend()
                                        }
                                    },
                                    function(err) {
                                        _d.blendStatusIsError = true
                                        _d.blendStatusMessage = err
                                    }
                                )
                            }
                        }

                        NodeSettingsView {
                            id: nodeSettingsView
                            objectName: "nodeSettingsView"
                            Layout.fillWidth: true
                            userConfig: qsTr("Managed by logosd (blockchain_module)")
                            deploymentConfig: root.chainId.length > 0 ? root.chainId : ""
                            useGeneratedConfig: false
                            canChange: false
                            nodeRunning: root.nodeRunning
                            nodeDataDir: ""
                            nodeStopping: false
                            databaseResetError: ""
                            nodeKeystorePath: ""
                            keysBackedUp: true
                            configChangedSinceStart: false
                        }
                    }
                }
            }

            // ---- Footer: Chain ID ----
            RowLayout {
                id: chainFooter
                Layout.fillWidth: true
                spacing: Theme.spacing.tiny
                visible: root.chainId.length > 0

                LogosText {
                    objectName: "chainIdFooter"
                    Layout.maximumWidth: root.width * 0.6
                    text: qsTr("Chain ID: %1").arg(root.chainId)
                    color: Theme.palette.textTertiary
                    font.pixelSize: Theme.typography.secondaryText
                    elide: Text.ElideRight
                }

                LogosCopyButton { value: root.chainId }

                Item { Layout.fillWidth: true }
            }
        }
    }

    // Legacy OnboardingFlow kept lazily loaded (never active on logos-core-nim by default).
    Loader {
        id: onboardingLoader
        anchors.fill: parent
        active: root.ready && root.setupOpen
        visible: active
        source: Qt.resolvedUrl("OnboardingFlow.qml")
        onLoaded: {
            if (item) {
                item.backend = root.backend
                item.canExit = true
                item.exitRequested.connect(function() { root.setupOpen = false })
                item.finished.connect(function() { root.setupOpen = false })
            }
        }
    }
}
