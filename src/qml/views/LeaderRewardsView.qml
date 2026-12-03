import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls
import Logos.Layouts

import "../controls"
import "../Units.js" as Units
import "infoContent.js" as InfoContent

// Leader rewards panel
ColumnLayout {
    id: root

    // JSON from wallet_get_claimable_vouchers:
    //   { "tip": "<hex>", "reward_amount": "<u64>", "total_claimable": "<u64>",
    //     "vouchers": [ {commitment, nullifier}, ... ] }
    property string vouchersJson: ""
    // Remoted ClaimsModel — roles: kind, value, payee, blockId, txHash, slot,
    // nullifier, confirmed. Null until the replica resolves.
    property var claimsModel: null
    // get_time_info payload; only slot_duration_ms and genesis_time_unix_ms are
    // read, to turn a claim's slot into a date.
    property string timeInfoJson: ""
    // Claims sent from here that have not been seen on chain yet. Auto-claim
    // does not pass through the app, so a zero is not "nothing is happening".
    property int submittedCount: 0
    // Claims in a block but not yet final. Published by the backend rather than
    // counted from the model, because with the filter on the model holds only
    // pending rows and could never report zero.
    property int pendingCount: 0
    // Why the node cannot answer, or empty when it can. "Start the node" is
    // wrong advice for one that is running and merely catching up.
    property string nodeOffReason: ""
    // A LogosNotice.Severity for the banner above.
    property int nodeOffSeverity: LogosNotice.Info

    signal claimLeaderRewardsRequested()
    signal copyToClipboard(string text)
    signal historyPendingOnlyChanged(bool pendingOnly)
    signal openInExplorerRequested(string id)

    property string claimResult: ""
    property string claimDetail: ""
    property bool claimSucceeded: false
    property bool claimBusy: false
    property bool claimAwaitingBlock: false
    function requestLeaderClaim() {
        if (root.claimBusy)
            return
        root.setLeaderClaimResult("", false)
        root.claimBusy = true
        root.claimLeaderRewardsRequested()
    }

    function setLeaderClaimResult(text, success) {
        root.claimBusy = false
        root.claimResult = text
        root.claimDetail = ""
        root.claimSucceeded = success === true
    }

    function setLeaderClaimError(error) {
        const raw = String(error)
        const funds = raw.match(/does not have enough funds, available=(\d+)/)
        let text
        if (funds) {
            root.claimAwaitingBlock = true
            text = qsTr("No spendable funds in the leader-funding account (%1 available). "
                        + "Coins used by your recent claims unlock once those claims are "
                        + "in a block — Claim comes back when the next block arrives.")
                   .arg(Units.format(funds[1]))
        } else if (raw.indexOf("No claimable voucher found") >= 0) {
            text = qsTr("Nothing to claim right now. Your remaining vouchers already have "
                        + "claims waiting to be confirmed.")
        } else if (raw.indexOf("exceeded the configured max fee") >= 0) {
            text = qsTr("The claim fee is above your node's maximum fee setting (max_tx_fee).")
        } else if (raw.indexOf("The node is not running") >= 0) {
            text = qsTr("Start the node to claim.")
        } else {
            text = qsTr("Error: %1").arg(raw)
        }
        root.setLeaderClaimResult(text, false)
        root.claimDetail = raw
    }

    function blockArrived() {
        root.claimAwaitingBlock = false
    }

    // Driven from here, not bound: the notices' dismiss button assigns
    // `shown`, which would destroy a binding and hide them for good.
    onClaimResultChanged: {
        claimResultNotice.shown = root.claimResult.length > 0
        dialogClaimResultNotice.shown = root.claimResult.length > 0
    }

    QtObject {
        id: d

        function safeParse(s) {
            try { return s && s.length > 0 ? JSON.parse(s) : null } catch (e) { return null }
        }

        readonly property var parsed: safeParse(root.vouchersJson)
        readonly property var vouchers: (parsed && parsed.vouchers)
            ? parsed.vouchers
            : (Array.isArray(parsed) ? parsed : [])
        readonly property string tip: (parsed && parsed.tip) ? String(parsed.tip) : ""

        // Whether the wallet has answered at all. An empty payload is not an
        // empty wallet: the view is cleared whenever the node stops.
        readonly property bool reported: parsed !== null
        readonly property bool hasVouchers: vouchers.length > 0

        // Gated on holding a voucher, not on the field being there: the node
        // reports a network-wide rate whether or not this wallet can claim
        // against it. Note these arrive as decimal strings, so "0" is truthy
        // and a bare `&&` would let an empty wallet price itself.
        readonly property string perVoucher:
            (hasVouchers && parsed && parsed.reward_amount)
            ? Units.format(String(parsed.reward_amount)) : ""
        readonly property string totalClaimable:
            (hasVouchers && parsed && parsed.total_claimable)
            ? Units.format(String(parsed.total_claimable)) : ""

        readonly property string awaitingPayoutCaption: {
            if (root.submittedCount > 0 && root.pendingCount > 0)
                return qsTr("%1 sent · %2 settling")
                           .arg(root.submittedCount).arg(root.pendingCount)
            if (root.pendingCount > 0)
                return qsTr("%n settling", "", root.pendingCount)
            if (root.submittedCount > 0)
                return qsTr("%n sent, not seen yet", "", root.submittedCount)
            return ""
        }

        // ---- Claim history ------------------------------------------------
        readonly property var timeInfo: safeParse(root.timeInfoJson)

        // Parsed once here, handed to every delegate as two numbers — a
        // delegate should not re-parse this JSON per visible row.
        readonly property real slotDurationMs:
            (timeInfo && timeInfo.slot_duration_ms) ? Number(timeInfo.slot_duration_ms) : 0
        readonly property real genesisTimeMs:
            (timeInfo && timeInfo.genesis_time_unix_ms) ? Number(timeInfo.genesis_time_unix_ms) : 0
    }

    spacing: Theme.spacing.large

    NodeOffNotice {
        reason: root.nodeOffReason
        reasonSeverity: root.nodeOffSeverity
    }

    // ---- Header ----
    // The line beside the title goes under it when there is no room;
    // Claim stays on the first line.
    LogosItemLayout {
        Layout.fillWidth: true

        Flow {
            id: headerFlow
            spacing: Theme.spacing.medium

            LogosText {
                id: headerTitle
                text: qsTr("Vouchers")
                font.pixelSize: Theme.typography.subtitleText
                font.weight: Theme.typography.weightMedium
            }

            LogosText {
                width: Math.min(implicitWidth, headerFlow.width)
                height: Math.max(implicitHeight, headerTitle.height)
                verticalAlignment: Text.AlignVCenter
                text: qsTr("Claimed manually — one claim redeems one voucher.")
                color: Theme.palette.textTertiary
                font.pixelSize: Theme.typography.secondaryText
                wrapMode: Text.Wrap
            }
        }

        trailing: LogosButton {
            id: leaderClaimButton
            Layout.preferredWidth: Theme.controls.buttonRow.minButtonWidth
            variant: LogosButton.Variant.Primary
            enabled: !root.claimBusy && !root.claimAwaitingBlock
            text: root.claimBusy ? qsTr("Claiming…") : qsTr("Claim")
            onClicked: root.requestLeaderClaim()
        }
    }

    GridLayout {
        Layout.fillWidth: true
        Layout.fillHeight: false
        columnSpacing: Theme.spacing.medium
        rowSpacing: Theme.spacing.medium
        columns: Math.max(1, Math.floor((width + columnSpacing) / (180 + columnSpacing)))

        LogosStatCard {
            Layout.fillWidth: true
            objectName: "readyToClaimCard"
            label: qsTr("Ready to claim")
            value: d.reported ? String(d.vouchers.length) : "—"
            caption: d.totalClaimable.length > 0
                     ? qsTr("≈%1 before fees").arg(d.totalClaimable) : ""
            flashOnChange: root.visible
            interactive: d.hasVouchers
            onClicked: if (d.hasVouchers) voucherDialog.open()
            labelTrailing: [
                LogosInfoButton {
                    title: qsTr("Ready to claim")
                    dialogContentItem: InfoSections { info: InfoContent.readyToClaim }
                }
            ]
        }

        LogosStatCard {
            Layout.fillWidth: true
            objectName: "awaitingPayoutCard"
            label: qsTr("Awaiting payout")
            value: String(root.submittedCount + root.pendingCount)
            caption: d.awaitingPayoutCaption
            flashOnChange: root.visible
            labelTrailing: [
                LogosInfoButton {
                    title: qsTr("Awaiting payout")
                    dialogContentItem: InfoSections { info: InfoContent.leaderAwaitingPayout }
                }
            ]
        }
    }

    // ---- Claim result ----
    LogosNotice {
        id: claimResultNotice
        Layout.fillWidth: true
        objectName: "claimResultNotice"
        shown: false
        severity: root.claimSucceeded ? LogosNotice.Success : LogosNotice.Error
        title: root.claimSucceeded ? qsTr("Claim submitted") : qsTr("Claim failed")
        message: root.claimResult
        closable: true
        onDismissed: root.setLeaderClaimResult("", false)
        actions: [
            LogosCopyButton {
                value: root.claimDetail.length > 0 ? root.claimDetail : root.claimResult
            }
        ]
    }

    // ---- Claim history ----
    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: Theme.spacing.small
        spacing: Theme.spacing.medium

        LogosText {
            text: qsTr("History")
            font.pixelSize: Theme.typography.subtitleText
            font.weight: Theme.typography.weightMedium
        }
        Item { Layout.fillWidth: true }

        LogosCheckbox {
            id: pendingOnlyCheck
            Layout.alignment: Qt.AlignVCenter
            visible: root.pendingCount > 0 || checked
            text: qsTr("Show only pending")
            font.pixelSize: Theme.typography.secondaryText
            onToggled: root.historyPendingOnlyChanged(checked)
        }

        LogosText {
            visible: claimsList.count > 0
            text: qsTr("%n claim(s)", "", claimsList.count)
            color: Theme.palette.textTertiary
            font.pixelSize: Theme.typography.secondaryText
        }
    }

    LogosText {
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        visible: claimsList.count === 0
        text: root.claimsModel === null
              ? qsTr("Loading…")
              : pendingOnlyCheck.checked
                ? qsTr("Nothing pending — every claim has reached finality.")
                : qsTr("No claims recorded yet. Rewards appear here once a claim settles.")
        color: Theme.palette.textSecondary
        font.pixelSize: Theme.typography.secondaryText
    }

    // Takes the height the list would, so the page stays at the top.
    Item {
        Layout.fillHeight: true
        visible: !claimsList.visible
    }

    ListView {
        id: claimsList
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumHeight: 120
        visible: count > 0
        clip: true
        spacing: Theme.spacing.small
        model: root.claimsModel
        ScrollBar.vertical: LogosScrollBar { policy: ScrollBar.AsNeeded }

        delegate: ClaimDelegate {
            slotDurationMs: d.slotDurationMs
            genesisTimeMs: d.genesisTimeMs
            onOpenInExplorerRequested: (id) => root.openInExplorerRequested(id)
        }
    }

    // ---- Voucher detail, opened from the Ready to claim tile ----
    // Parented to the overlay and centred there, the way LogosInfoButton does
    // it: a Popup anchored inside this ColumnLayout would be clipped by it and
    // would fight the layout for a size.
    LogosDialog {
        id: voucherDialog

        readonly property Item hostOverlay: Overlay.overlay
        parent: hostOverlay
        anchors.centerIn: parent

        title: d.hasVouchers
               ? qsTr("Ready to claim · %n voucher(s)", "", d.vouchers.length)
               : qsTr("Ready to claim")
        modal: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        preferredWidth: 520

        body: ColumnLayout {
            spacing: Theme.spacing.medium

            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: false
                visible: d.tip.length > 0
                spacing: Theme.spacing.tiny

                LogosText {
                    text: qsTr("as of tip")
                    font.pixelSize: Theme.typography.secondaryText
                    color: Theme.palette.textTertiary
                }
                LogosText {
                    Layout.fillWidth: true
                    text: d.tip
                    elide: Text.ElideMiddle
                    font.pixelSize: Theme.typography.secondaryText
                    font.family: Theme.typography.mono
                    color: Theme.palette.textTertiary
                }
                LogosCopyButton { value: d.tip }
            }

            // The page's notice is behind this modal, so the result is
            // repeated here for claims made from the dialog.
            LogosNotice {
                id: dialogClaimResultNotice
                Layout.fillWidth: true
                objectName: "dialogClaimResultNotice"
                shown: false
                severity: root.claimSucceeded ? LogosNotice.Success : LogosNotice.Error
                title: root.claimSucceeded ? qsTr("Claim submitted") : qsTr("Claim failed")
                message: root.claimResult
                closable: true
                onDismissed: root.setLeaderClaimResult("", false)
                actions: [
                    LogosCopyButton {
                        value: root.claimDetail.length > 0 ? root.claimDetail : root.claimResult
                    }
                ]
            }

            LogosText {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                visible: !d.hasVouchers
                text: d.reported ? qsTr("Nothing left to claim.")
                                 : root.nodeOffReason
                color: Theme.palette.textSecondary
                font.pixelSize: Theme.typography.secondaryText
            }

            ListView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredHeight: contentHeight
                visible: d.hasVouchers
                clip: true
                spacing: Theme.spacing.small
                model: d.vouchers
                ScrollBar.vertical: LogosScrollBar { policy: ScrollBar.AsNeeded }

                delegate: Rectangle {
                    width: ListView.view.width
                    height: voucherCol.implicitHeight + Theme.spacing.small * 2
                    radius: Theme.spacing.radiusSmall
                    color: Theme.palette.backgroundSecondary
                    border.color: Theme.palette.border
                    border.width: 1

                    ColumnLayout {
                        id: voucherCol
                        anchors.fill: parent
                        anchors.margins: Theme.spacing.small
                        spacing: Theme.spacing.tiny

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: false
                            spacing: Theme.spacing.tiny

                            LogosText {
                                text: qsTr("Voucher %1").arg(index + 1)
                                font.pixelSize: Theme.typography.secondaryText
                                font.weight: Theme.typography.weightBold
                                color: Theme.palette.textSecondary
                            }
                            Item { Layout.fillWidth: true }
                            LogosText {
                                visible: d.perVoucher.length > 0
                                text: qsTr("≈%1").arg(d.perVoucher)
                                font.pixelSize: Theme.typography.secondaryText
                                font.weight: Theme.typography.weightMedium
                            }
                        }
                        HashRow {
                            Layout.fillHeight: false
                            label: qsTr("cm")
                            labelWidth: 28
                            value: modelData && modelData.commitment
                                   ? String(modelData.commitment) : ""
                        }
                        HashRow {
                            Layout.fillHeight: false
                            label: qsTr("nf")
                            labelWidth: 28
                            value: modelData && modelData.nullifier
                                   ? String(modelData.nullifier) : ""
                        }
                    }
                }
            }
        }

        rightActions: [
            LogosButton {
                objectName: "dialogClaimButton"
                variant: LogosButton.Variant.Primary
                enabled: d.hasVouchers && !root.claimBusy && !root.claimAwaitingBlock
                text: root.claimBusy ? qsTr("Claiming…") : qsTr("Claim")
                onClicked: root.requestLeaderClaim()
            }
        ]
    }
}
