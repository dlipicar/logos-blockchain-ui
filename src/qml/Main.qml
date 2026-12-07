import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "Units.js" as Units

// Logos Blockchain UI v2 — bound to sandboxed Qt-free `blockchain_ui_backend` via LogosQmlBridge v2.
//
// Conformance:
//   - [§1A.5]: 64-bit lepta balances, slots, and heights formatted as decimal strings via Units.js.
//   - [G472]/[G763]: Uncertain spend banner ("Spend outcome uncertain — never auto-retry with new ID")
//     with per-request `pollSpendStatus` action.
//   - [G473]: Next-start key activation banner ("New key activates at next-start of blockchain_module")
//     with one-click restart request to Basecamp shell.
//   - [Owner Row 99 / G761]: Explicit confirmation dialog warning that `blend_withdraw` locks stake
//     in 0.4.0 before invoking `blendJoinAsCoreNode({ acknowledge_stake_lock_warning: true })`.
//   - [G758]: Graceful read-only explorer degradation in `remoteMode` or when capabilities are absent.
Item {
    id: root
    objectName: "blockchainUiRoot"
    implicitWidth: 1080
    implicitHeight: 760
    Layout.fillWidth: true
    Layout.fillHeight: true

    readonly property string moduleName: "blockchain_ui"
    readonly property var backend: typeof logos !== "undefined" && logos ? logos.module(moduleName) : null
    readonly property var accountsModel: typeof logos !== "undefined" && logos
        ? logos.model(moduleName, "accounts", true) : null
    readonly property var blocksModel: typeof logos !== "undefined" && logos
        ? logos.model(moduleName, "blocks", true) : null
    readonly property var claimsModel: typeof logos !== "undefined" && logos
        ? logos.model(moduleName, "claims", true) : null
    readonly property var pendingSpendsModel: typeof logos !== "undefined" && logos
        ? logos.model(moduleName, "pending_spends", true) : null

    readonly property string monoFont: "monospace"

    property bool ready: backend !== null && typeof logos !== "undefined" && logos
        ? logos.isViewModuleReady(moduleName) : false
    property string statusBanner: ""
    property bool statusIsError: false

    readonly property string chainId: backend ? String(backend.chainId || "") : ""
    readonly property string nodeVersion: backend ? String(backend.nodeVersion || "") : ""
    readonly property string peerId: backend ? String(backend.peerId || "") : ""
    readonly property string syncMode: backend ? String(backend.syncMode || "offline") : "offline"
    readonly property string tipSlot: backend ? String(backend.tipSlot || "0") : "0"
    readonly property string tipHeight: backend ? String(backend.tipHeight || "0") : "0"
    readonly property string libSlot: backend ? String(backend.libSlot || "0") : "0"
    readonly property int peersTotal: backend ? Number(backend.peersTotal || 0) : 0
    readonly property int currentEpoch: backend ? Number(backend.currentEpoch || 0) : 0
    readonly property bool powMiningActive: backend ? Boolean(backend.powMiningActive) : false
    readonly property string powClaimableTickets: backend ? String(backend.powClaimableTickets || "0") : "0"
    readonly property string blendDeclarationState: backend ? String(backend.blendDeclarationState || "not-declared") : "not-declared"
    readonly property bool blendIsCore: backend ? Boolean(backend.blendIsCore) : false
    readonly property string blendMinimumStake: backend ? String(backend.blendMinimumStake || "0") : "0"
    readonly property bool remoteMode: backend ? Boolean(backend.remoteMode) : false
    readonly property bool canSpend: backend ? Boolean(backend.canSpend) : false
    readonly property bool canManageKeys: backend ? Boolean(backend.canManageKeys) : false
    readonly property bool canPowMine: backend ? Boolean(backend.canPowMine) : false
    readonly property bool pendingNextStartKeyBanner: backend ? Boolean(backend.pendingNextStartKeyBanner) : false
    readonly property bool uncertainSpendBanner: backend ? Boolean(backend.uncertainSpendBanner) : false
    readonly property string lastError: backend ? String(backend.lastError || "") : ""

    function notifyOk(msg) {
        root.statusIsError = false
        root.statusBanner = msg
    }

    function formatErr(err) {
        if (!err) return "unknown error"
        if (typeof err === "string") return err
        const f = err.failure || err.error || err
        if (typeof f === "string") return f
        const msg = (f && (f.detail || f.message || f.reason || f.code)) || (err.detail || err.message || err.reason || err.code)
        if (msg) return String(msg)
        try {
            const j = JSON.stringify(err)
            if (j && j !== "{}") return j
        } catch (e) {}
        return "request failed"
    }

    function notifyErr(prefix, err) {
        root.statusIsError = true
        root.statusBanner = prefix + ": " + root.formatErr(err)
    }

    Connections {
        target: typeof logos !== "undefined" && logos ? logos : null
        ignoreUnknownSignals: true

        function onViewModuleReadyChanged(mod, isReady) {
            if (mod !== root.moduleName) return
            root.ready = isReady && root.backend !== null
            if (root.ready) {
                logos.watch(root.backend.refreshOverview(), function () {}, function () {})
                logos.watch(root.backend.refreshAccounts(), function () {}, function () {})
                logos.watch(root.backend.refreshClaims(), function () {}, function () {})
                logos.watch(root.backend.refreshBlend(), function () {}, function () {})
            }
        }

        function onViewModuleCrashed(mod) {
            if (mod !== root.moduleName) return
            root.ready = false
            root.notifyErr("Backend disconnected", "blockchain_ui_backend stopped")
        }
    }

    Component.onCompleted: {
        if (root.ready && root.backend) {
            logos.watch(root.backend.refreshOverview(), function () {}, function () {})
            logos.watch(root.backend.refreshAccounts(), function () {}, function () {})
            logos.watch(root.backend.refreshClaims(), function () {}, function () {})
            logos.watch(root.backend.refreshBlend(), function () {}, function () {})
        }
    }

    // [Owner Row 99 / G761] Explicit Blend Stake-Lock Confirmation Dialog
    Dialog {
        id: blendStakeLockDialog
        objectName: "blendStakeLockDialog"
        title: "Confirm Blend Core Node Stake Lock (G761)"
        modal: true
        anchors.centerIn: parent
        standardButtons: Dialog.Ok | Dialog.Cancel

        property string pendingLocator: ""
        property string pendingNoteId: ""

        ColumnLayout {
            width: 440
            spacing: Theme.spacing.small

            Text {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: Theme.palette.warning
                font.weight: Theme.typography.weightBold
                text: "WARNING: Joining Blend as a Core Node locks your stake note in logos-blockchain 0.4.0."
            }
            Text {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: Theme.palette.text
                text: "In 0.4.0, blend_withdraw fails and the HTTP /sdp/withdrawal endpoint is permanently disabled. Your staked note cannot be withdrawn until a future node upgrade."
            }
            CheckBox {
                id: stakeLockAckCheck
                text: "I understand that my Blend stake will remain locked in 0.4.0"
            }
        }

        onOpened: {
            stakeLockAckCheck.checked = false
            standardButton(Dialog.Ok).enabled = Qt.binding(function () { return stakeLockAckCheck.checked })
        }

        onAccepted: {
            if (!stakeLockAckCheck.checked || !root.backend) return
            const params = {
                locator: blendStakeLockDialog.pendingLocator,
                acknowledge_stake_lock_warning: true
            }
            if (blendStakeLockDialog.pendingNoteId.length > 0)
                params.service_note_id_hex = blendStakeLockDialog.pendingNoteId
            logos.watch(
                root.backend.blendJoinAsCoreNode(params),
                function (ok) {
                    if (ok.uncertain)
                        root.notifyErr("Blend join interrupted", ok.warning_message)
                    else
                        root.notifyOk("Blend core node declared: " + (ok.declaration_id_hex || ""))
                },
                function (err) { root.notifyErr("Blend join failed", err) }
            )
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.palette.background
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.spacing.large
        spacing: Theme.spacing.medium

        // -- Overview Header --
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: headerCol.implicitHeight + Theme.spacing.large * 2
            radius: Theme.spacing.radiusLarge
            color: Theme.palette.surface
            border.color: Theme.palette.border

            ColumnLayout {
                id: headerCol
                anchors.fill: parent
                anchors.margins: Theme.spacing.large
                spacing: Theme.spacing.small

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.medium

                    Text {
                        text: "Logos Blockchain"
                        font.pixelSize: Theme.typography.panelTitleText
                        font.weight: Theme.typography.weightBold
                        color: Theme.palette.text
                    }

                    Text {
                        visible: root.chainId.length > 0
                        text: root.chainId + (root.nodeVersion ? (" (" + root.nodeVersion + ")") : "")
                        font.family: root.monoFont
                        color: Theme.palette.textSecondary
                    }

                    Item { Layout.fillWidth: true }

                    Rectangle {
                        visible: root.remoteMode
                        radius: Theme.spacing.radiusSmall
                        color: Theme.palette.warning
                        implicitWidth: remLbl.implicitWidth + 16
                        implicitHeight: 24
                        Text {
                            id: remLbl
                            anchors.centerIn: parent
                            text: "Remote Read-Only Mode (G758)"
                            color: "#111111"
                            font.pixelSize: Theme.typography.secondaryText
                        }
                    }

                    Rectangle {
                        radius: Theme.spacing.radiusSmall
                        color: root.syncMode === "online" ? Theme.palette.success
                             : root.syncMode === "bootstrapping" ? Theme.palette.warning
                             : Theme.palette.error
                        implicitWidth: syncLbl.implicitWidth + 16
                        implicitHeight: 24
                        Text {
                            id: syncLbl
                            anchors.centerIn: parent
                            text: "Sync: " + root.syncMode
                            color: "#ffffff"
                            font.pixelSize: Theme.typography.secondaryText
                        }
                    }

                    Button {
                        text: "Refresh All"
                        enabled: root.ready
                        onClicked: {
                            logos.watch(root.backend.refreshOverview(), function () {}, function (e) { root.notifyErr("Overview", e) })
                            logos.watch(root.backend.refreshAccounts(), function () {}, function () {})
                            logos.watch(root.backend.refreshClaims(), function () {}, function () {})
                            logos.watch(root.backend.refreshBlend(), function () {}, function () {})
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.large

                    Text { text: "Tip Slot: " + root.tipSlot; font.family: root.monoFont; color: Theme.palette.text }
                    Text { text: "Height: " + root.tipHeight; font.family: root.monoFont; color: Theme.palette.text }
                    Text { text: "LIB Slot: " + root.libSlot; font.family: root.monoFont; color: Theme.palette.text }
                    Text { text: "Epoch: " + root.currentEpoch; font.family: root.monoFont; color: Theme.palette.text }
                    Text { text: "Peers: " + root.peersTotal; font.family: root.monoFont; color: Theme.palette.text }
                    Text {
                        text: "PoW: " + (root.powMiningActive ? "Mining" : "Idle")
                        font.family: root.monoFont
                        color: root.powMiningActive ? Theme.palette.success : Theme.palette.textSecondary
                    }
                }
            }
        }

        // -- [G473] Next-Start Key Activation Banner --
        Rectangle {
            objectName: "nextStartKeyBanner"
            visible: root.pendingNextStartKeyBanner
            Layout.fillWidth: true
            implicitHeight: keyBannerRow.implicitHeight + 16
            radius: Theme.spacing.radiusSmall
            color: Theme.palette.warning

            RowLayout {
                id: keyBannerRow
                anchors.fill: parent
                anchors.margins: 8
                spacing: Theme.spacing.medium

                Text {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    font.weight: Theme.typography.weightBold
                    color: "#111111"
                    text: "New key activates at next-start of blockchain_module"
                }

                Button {
                    text: "Restart blockchain_module"
                    onClicked: logos.request("restartModule", { module: "blockchain_module" }, function () {})
                }

                Button {
                    text: "Dismiss"
                    onClicked: logos.watch(root.backend.dismissNextStartKeyBanner(), function () {}, function () {})
                }
            }
        }

        // -- [G763] Uncertain Spend Warning Banner --
        Rectangle {
            objectName: "uncertainSpendBanner"
            visible: root.uncertainSpendBanner
            Layout.fillWidth: true
            implicitHeight: uncertainLbl.implicitHeight + 16
            radius: Theme.spacing.radiusSmall
            color: Theme.palette.error

            Text {
                id: uncertainLbl
                anchors.fill: parent
                anchors.margins: 8
                wrapMode: Text.Wrap
                font.weight: Theme.typography.weightBold
                color: "#ffffff"
                text: "Spend outcome uncertain \u2014 never auto-retry with new ID. Poll status in Wallet -> Pending Spends."
            }
        }

        // -- Status Banner --
        Rectangle {
            visible: root.statusBanner.length > 0 || root.lastError.length > 0
            Layout.fillWidth: true
            implicitHeight: statusText.implicitHeight + 12
            radius: Theme.spacing.radiusSmall
            color: (root.statusIsError || root.lastError.length > 0) ? Theme.palette.error : Theme.palette.surface
            border.color: Theme.palette.border

            Text {
                id: statusText
                anchors.fill: parent
                anchors.margins: 6
                wrapMode: Text.Wrap
                color: (root.statusIsError || root.lastError.length > 0) ? "#ffffff" : Theme.palette.text
                text: root.statusBanner.length > 0 ? root.statusBanner : root.lastError
            }
        }

        // -- Main Tabs --
        TabBar {
            id: tabBar
            Layout.fillWidth: true
            TabButton { text: "Explorer && Blocks" }
            TabButton { text: "Wallet && Spends" }
            TabButton { text: "Keys" }
            TabButton { text: "Leader && PoW" }
            TabButton { text: "Blend Network" }
        }

        StackLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            currentIndex: tabBar.currentIndex

            // Tab 0: Explorer & Blocks (`blocksModel`)
            ColumnLayout {
                spacing: Theme.spacing.small

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.small
                    TextField { id: fromSlotField; placeholderText: "From slot"; text: "0"; Layout.preferredWidth: 120 }
                    TextField { id: toSlotField; placeholderText: "To slot"; text: "100"; Layout.preferredWidth: 120 }
                    Button {
                        text: "Load Blocks"
                        enabled: root.ready
                        onClicked: logos.watch(
                            root.backend.loadBlocks({
                                from_slot: Number(fromSlotField.text || "0"),
                                to_slot: Number(toSlotField.text || "0")
                            }),
                            function (ok) { root.notifyOk("Loaded " + ok.loaded_total + " blocks (LIB slot " + ok.lib_slot + ")") },
                            function (err) { root.notifyErr("Load blocks failed", err) }
                        )
                    }
                    Button {
                        text: "Clear"
                        enabled: root.ready
                        onClicked: logos.watch(root.backend.clearBlocks(), function () {}, function () {})
                    }
                    Item { Layout.fillWidth: true }
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    color: Theme.palette.surface
                    radius: Theme.spacing.radiusSmall
                    border.color: Theme.palette.border

                    ListView {
                        anchors.fill: parent
                        anchors.margins: Theme.spacing.small
                        clip: true
                        spacing: 4
                        model: root.blocksModel
                        delegate: RowLayout {
                            width: ListView.view.width
                            spacing: Theme.spacing.medium
                            Text { text: "Slot " + (model.slot || "0"); font.family: root.monoFont; font.weight: Theme.typography.weightBold; color: Theme.palette.text }
                            Text { text: model.isLib ? "[LIB]" : "[TIP]"; font.family: root.monoFont; color: model.isLib ? Theme.palette.success : Theme.palette.warning }
                            Text { text: model.headerIdHex || "(range block)"; font.family: root.monoFont; color: Theme.palette.textSecondary; elide: Text.ElideMiddle; Layout.fillWidth: true }
                            Text { text: String(model.txTotal || 0) + " txs"; font.family: root.monoFont; color: Theme.palette.textSecondary }
                        }
                    }
                }
            }

            // Tab 1: Wallet (`accountsModel`) & Pending Spends (`pendingSpendsModel`)
            ColumnLayout {
                spacing: Theme.spacing.small

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.small
                    TextField { id: fromKeyField; placeholderText: "Funding & change pubkey (64 hex)"; Layout.fillWidth: true }
                    TextField { id: toKeyField; placeholderText: "Recipient pubkey (64 hex)"; Layout.fillWidth: true }
                    TextField { id: amountField; placeholderText: "Amount (lepta decimal)"; Layout.preferredWidth: 180 }
                    Button {
                        text: "Transfer"
                        enabled: root.ready && root.canSpend && !root.remoteMode
                        onClicked: logos.watch(
                            root.backend.transferFunds({
                                change_public_key_hex: fromKeyField.text,
                                funding_public_keys_hex: [fromKeyField.text],
                                recipient_public_key_hex: toKeyField.text,
                                amount_lepta: amountField.text
                            }),
                            function (ok) {
                                if (ok.uncertain)
                                    root.notifyErr("Spend interrupted", ok.warning_message)
                                else
                                    root.notifyOk("Transfer submitted tx=" + (ok.tx_hash_hex || ""))
                            },
                            function (err) { root.notifyErr("Transfer failed", err) }
                        )
                    }
                }

                SplitView {
                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    Rectangle {
                        SplitView.fillWidth: true
                        color: Theme.palette.surface
                        radius: Theme.spacing.radiusSmall
                        border.color: Theme.palette.border
                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: Theme.spacing.small
                            Text { text: "Accounts (" + (root.accountsModel ? root.accountsModel.count : 0) + ")"; font.weight: Theme.typography.weightBold; color: Theme.palette.text }
                            ListView {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                model: root.accountsModel
                                delegate: RowLayout {
                                    width: ListView.view.width
                                    Text { text: model.addressHex || ""; font.family: root.monoFont; elide: Text.ElideMiddle; Layout.fillWidth: true; color: Theme.palette.text }
                                    Text { text: Units.format(String(model.balanceLepta || "0")); font.family: root.monoFont; color: Theme.palette.success }
                                    Text { text: "(" + String(model.notesTotal || 0) + " notes)"; color: Theme.palette.textSecondary }
                                }
                            }
                        }
                    }

                    Rectangle {
                        SplitView.preferredWidth: 420
                        color: Theme.palette.surface
                        radius: Theme.spacing.radiusSmall
                        border.color: Theme.palette.border
                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: Theme.spacing.small
                            Text { text: "Pending Spends (Idempotency Log)"; font.weight: Theme.typography.weightBold; color: Theme.palette.text }
                            ListView {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                model: root.pendingSpendsModel
                                delegate: ColumnLayout {
                                    width: ListView.view.width
                                    spacing: 2
                                    RowLayout {
                                        Layout.fillWidth: true
                                        Text {
                                            text: "[" + (model.status || "") + "] " + (model.kind || "") + " " + (model.requestIdHex || "").slice(0, 12) + "..."
                                            font.family: root.monoFont
                                            color: model.uncertain ? Theme.palette.error : Theme.palette.text
                                            Layout.fillWidth: true
                                        }
                                        Button {
                                            text: "Poll Status"
                                            onClicked: logos.watch(
                                                root.backend.pollSpendStatus({ request_id_hex: model.requestIdHex }),
                                                function (ok) { root.notifyOk("Spend " + ok.request_id_hex.slice(0, 8) + ": " + ok.status) },
                                                function (err) { root.notifyErr("Poll failed", err) }
                                            )
                                        }
                                    }
                                    Text {
                                        visible: Boolean(model.warningMessage && model.warningMessage.length > 0)
                                        text: model.warningMessage || ""
                                        color: Theme.palette.error
                                        wrapMode: Text.Wrap
                                        Layout.fillWidth: true
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Tab 2: Keys ([G473])
            ColumnLayout {
                spacing: Theme.spacing.medium
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.small
                    TextField { id: keyTitleField; placeholderText: "Key title (A-Za-z0-9_-)"; Layout.preferredWidth: 220 }
                    ComboBox { id: keyTypeBox; model: ["zk", "ed25519"] }
                    Button {
                        text: "Generate Key"
                        enabled: root.ready && root.canManageKeys && !root.remoteMode && keyTitleField.text.length > 0
                        onClicked: logos.watch(
                            root.backend.generateKey({ title: keyTitleField.text, key_type: keyTypeBox.currentText }),
                            function (ok) { root.notifyOk("Generated key " + ok.title + " (" + ok.applies + ")") },
                            function (err) { root.notifyErr("Generate key failed", err) }
                        )
                    }
                    Button {
                        text: "Import Placed Key"
                        enabled: root.ready && root.canManageKeys && !root.remoteMode && keyTitleField.text.length > 0
                        onClicked: logos.watch(
                            root.backend.addPlacedKey({ title: keyTitleField.text, key_type: keyTypeBox.currentText }),
                            function (ok) { root.notifyOk("Imported placed key " + ok.title + " (" + ok.applies + ")") },
                            function (err) { root.notifyErr("Import key failed", err) }
                        )
                    }
                    Item { Layout.fillWidth: true }
                }
                Item { Layout.fillHeight: true }
            }

            // Tab 3: Leader & PoW v3 ([Owner Row 95 / O4])
            ColumnLayout {
                spacing: Theme.spacing.small
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.small
                    Button {
                        text: "Start PoW Mining"
                        enabled: root.ready && root.canPowMine && !root.remoteMode && !root.powMiningActive
                        onClicked: logos.watch(
                            root.backend.powStartMining(),
                            function () { root.notifyOk("PoW mining started (until next module start)") },
                            function (err) { root.notifyErr("PoW start failed", err) }
                        )
                    }
                    Button {
                        text: "Stop PoW Mining"
                        enabled: root.ready && root.canPowMine && !root.remoteMode && root.powMiningActive
                        onClicked: logos.watch(
                            root.backend.powStopMining(),
                            function () { root.notifyOk("PoW mining stopped") },
                            function (err) { root.notifyErr("PoW stop failed", err) }
                        )
                    }
                    Button {
                        text: "Claim Leader Rewards"
                        enabled: root.ready && root.canSpend && !root.remoteMode
                        onClicked: logos.watch(
                            root.backend.leaderClaim(),
                            function (ok) { root.notifyOk("Leader claim: " + ok.status) },
                            function (err) { root.notifyErr("Leader claim failed", err) }
                        )
                    }
                    Button {
                        text: "Claim PoW Rewards"
                        enabled: root.ready && root.canSpend && !root.remoteMode
                        onClicked: logos.watch(
                            root.backend.powClaim({}),
                            function (ok) { root.notifyOk("PoW claim: " + ok.status) },
                            function (err) { root.notifyErr("PoW claim failed", err) }
                        )
                    }
                    Item { Layout.fillWidth: true }
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    color: Theme.palette.surface
                    radius: Theme.spacing.radiusSmall
                    border.color: Theme.palette.border
                    ListView {
                        anchors.fill: parent
                        anchors.margins: Theme.spacing.small
                        clip: true
                        model: root.claimsModel
                        delegate: RowLayout {
                            width: ListView.view.width
                            Text { text: "[" + (model.kind || "") + "] " + (model.claimId || ""); font.family: root.monoFont; color: Theme.palette.text }
                            Text { text: model.amountLepta ? Units.format(String(model.amountLepta)) : ""; font.family: root.monoFont; color: Theme.palette.success }
                            Item { Layout.fillWidth: true }
                            Text { text: model.status || ""; color: Theme.palette.textSecondary }
                        }
                    }
                }
            }

            // Tab 4: Blend Network ([Owner Row 99 / G761])
            ColumnLayout {
                spacing: Theme.spacing.medium
                Text {
                    text: "Blend State: " + root.blendDeclarationState
                        + " | Role: " + (root.blendIsCore ? "Core Node" : "Edge")
                        + " | Min Stake: " + Units.format(root.blendMinimumStake)
                    font.family: root.monoFont
                    color: Theme.palette.text
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.small
                    TextField { id: blendLocatorField; placeholderText: "Blend core multiaddr locator"; Layout.fillWidth: true }
                    TextField { id: blendNoteField; placeholderText: "Optional service note ID (64 hex)"; Layout.preferredWidth: 260 }
                    Button {
                        text: "Join Blend as Core Node..."
                        enabled: root.ready && root.canSpend && !root.remoteMode && blendLocatorField.text.length > 0
                        onClicked: {
                            blendStakeLockDialog.pendingLocator = blendLocatorField.text
                            blendStakeLockDialog.pendingNoteId = blendNoteField.text
                            blendStakeLockDialog.open()
                        }
                    }
                }
                Item { Layout.fillHeight: true }
            }
        }
    }
}
