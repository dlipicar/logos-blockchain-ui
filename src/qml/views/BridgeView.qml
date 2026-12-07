pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls
import Logos.Layouts

import "../controls"
import "../Units.js" as Units

// Bridge to LEZ: tokens from a Logos Blockchain account into a LEZ account. Data in,
// signals out; BlockchainView asks other apps, checks the channel and runs the deposit
// (BlockchainBackend.bridgeToLez).
ColumnLayout {
    id: root

    // ---- Data in ----
    required property var accountRows
    property var accountBalances: ({})
    property bool nodeRunning: false
    // Why the node cannot answer, or empty when it can.
    property string nodeOffReason: ""
    // A LogosNotice.Severity for the banner above.
    property int nodeOffSeverity: LogosNotice.Info
    // The LEZ account to bridge into, as BlockchainView accepted it:
    // {accountId, label, depositCode, source} or null. `source` is the host-attested
    // name of the app that filled it in (blockchain.bridge), or "" when the person
    // picked the app themselves (lez.choose_deposit_account).
    property var target: null
    // Why the last account request gave nothing, or a request that was refused.
    property string targetNote: ""
    // This build's LEZ channel (metadata lez_channel_id); the only one a deposit goes to.
    property string lezChannel: ""
    // "", "checking", "ok", "missing" or "error", with the error's text.
    property string channelCheck: ""
    property string channelCheckDetail: ""
    // BlockchainBackend.bridgeState: {active, step, amountLepta, to, splitHash, hash, error}.
    property var bridgeState: ({})
    // BlockchainBackend.noteLimits and combineState.
    property var noteLimits: ({})
    property var combineState: ({})

    // ---- Signals out ----
    signal chooseAccountRequested
    signal channelRecheckRequested
    signal bridgeRequested(string fromKeyHex, string amount, string depositCode, string toLabel)
    signal noteLimitWanted(string addressHex)
    signal combineRequested(string addressHex)

    QtObject {
        id: d

        // Running AND caught up: nodeOffReason is empty only then. A node still catching
        // up reports zero balances and may put a transaction on a branch that loses (the
        // 12-01 deposit), so the whole form waits for this.
        readonly property bool nodeReady: root.nodeRunning && root.nodeOffReason.length === 0
        readonly property bool bridging: !!root.bridgeState.active
        readonly property string step: String(root.bridgeState.step || "")

        // The account to send from: as picked, then whatever the picker shows.
        property string pickedFrom: ""
        readonly property string fromAddress: fromPicker.selected
        onFromAddressChanged: if (d.fromAddress.length > 0)
            root.noteLimitWanted(d.fromAddress)

        readonly property string amountText: Units.normalizeInput(amountField.text)
        readonly property string amountLepta: Units.toLepta(d.amountText)
        // An unknown balance says nothing about affordability, so it must not read
        // as "insufficient".
        readonly property bool overBalance: /^[0-9]+$/.test(fromPicker.balance) && Units.compareLepta(d.amountLepta, fromPicker.balance) > 0

        readonly property string targetName: root.target ? String(root.target.label || root.target.accountId || "") : ""
        readonly property string targetSource: root.target ? (String(root.target.source || "").length > 0 ? qsTr("Named by %1").arg(root.target.source) : qsTr("Named by the app you picked")) : ""

        readonly property bool canReview: d.nodeReady && !d.bridging && d.fromAddress.length > 0 && root.target !== null && root.channelCheck === "ok" && d.amountLepta.length > 0 && !d.overBalance && !noteLimit.overLimit

        readonly property string stepText: {
            const amount = Units.format(String(root.bridgeState.amountLepta || ""));
            switch (d.step) {
            case "finding":
                return qsTr("Looking for a note of exactly %1…").arg(amount);
            case "splitting":
                return qsTr("Step 1 of 2: making a note of exactly %1…").arg(amount);
            case "waiting":
                return qsTr("Step 1 of 2: waiting for that note to reach a block (usually a minute or two)…");
            case "depositing":
                return String(root.bridgeState.splitHash || "").length > 0 ? qsTr("Step 2 of 2: depositing…") : qsTr("Depositing…");
            }
            return "";
        }

        readonly property string channelText: {
            switch (root.channelCheck) {
            case "checking":
                return qsTr("Checking the LEZ channel on this network…");
            case "ok":
                return qsTr("LEZ channel found on this network.");
            case "missing":
                return qsTr("This version's LEZ channel doesn't exist on the network this node follows.");
            case "error":
                return qsTr("Couldn't confirm the LEZ channel: %1").arg(root.channelCheckDetail);
            }
            return "";
        }

        // The backend keys noteLimits and combineState by lowercase hex without 0x.
        readonly property string fromKey: d.fromAddress.toLowerCase().replace(/^0x/, "")
    }

    spacing: Theme.spacing.large
    Layout.fillWidth: true
    Layout.fillHeight: true
    Layout.minimumWidth: 0

    NodeOffNotice {
        reason: root.nodeOffReason
        reasonSeverity: root.nodeOffSeverity
    }

    // From, To and Amount, centred and capped so the form doesn't stretch across a
    // wide window (the LEZ app's Send uses the same width).
    ColumnLayout {
        id: form
        readonly property int maxWidth: 560
        Layout.fillWidth: false
        Layout.minimumWidth: 0
        Layout.preferredWidth: Math.min(form.maxWidth, root.width)
        Layout.maximumWidth: form.maxWidth
        Layout.alignment: Qt.AlignHCenter
        spacing: Theme.spacing.large
        // Inert until the node can answer; the notice above says why.
        enabled: d.nodeReady

        LogosFormField {
            Layout.fillWidth: true
            label: qsTr("From")

            FromAccountPicker {
                id: fromPicker
                objectName: "bridgeFromCombo"
                model: root.accountRows
                balances: root.accountBalances
                ready: d.nodeReady
                address: d.pickedFrom
                onPicked: function (address) {
                    d.pickedFrom = address;
                }
            }
        }

        LogosFormField {
            objectName: "bridgeToField"
            Layout.fillWidth: true
            label: qsTr("To")
            // Who filled the recipient in, and whether this version's channel is on this
            // network; a refused request or a failed check is the error.
            help: root.target ? d.targetSource + ". " + d.channelText : ""
            error: root.targetNote.length > 0 ? root.targetNote : (root.channelCheck === "missing" || root.channelCheck === "error") ? d.channelText : ""

            RowLayout {
                spacing: Theme.spacing.small
                // Until an account is chosen, the button alone, full width.
                LogosText {
                    objectName: "bridgeToName"
                    Layout.fillWidth: true
                    visible: root.target !== null
                    wrapMode: Text.WordWrap
                    text: d.targetName
                }
                LogosButton {
                    objectName: "bridgeRecheckChannel"
                    visible: root.target !== null && root.channelCheck === "error"
                    text: qsTr("Retry")
                    onClicked: root.channelRecheckRequested()
                }
                LogosButton {
                    objectName: "chooseLezAccount"
                    Layout.fillWidth: root.target === null
                    text: root.target ? qsTr("Change") : qsTr("Choose LEZ account")
                    enabled: !d.bridging
                    onClicked: root.chooseAccountRequested()
                }
            }
        }

        LogosFormField {
            Layout.fillWidth: true
            label: qsTr("Amount")
            help: d.nodeReady && Units.format(fromPicker.balance).length > 0 ? qsTr("%1 available").arg(Units.format(fromPicker.balance)) : ""
            error: d.overBalance ? qsTr("More than this account holds.") : ""

            LogosTextField {
                id: amountField
                objectName: "bridgeAmount"
                rightPadding: unitLabel.width + 2 * Theme.spacing.medium
                placeholderText: "0" + Qt.locale().decimalPoint + "00"
                validator: RegularExpressionValidator {
                    regularExpression: Units.inputRegExp(Qt.locale())
                }

                LogosText {
                    id: unitLabel
                    anchors.right: parent.right
                    anchors.rightMargin: Theme.spacing.medium
                    anchors.verticalCenter: parent.verticalCenter
                    text: Units.SYMBOL
                    font.pixelSize: Theme.typography.secondaryText
                }
            }
        }

        NoteLimit {
            id: noteLimit
            Layout.fillWidth: true
            limit: root.noteLimits[d.fromKey] || ({})
            combine: String(root.combineState.address || "") === d.fromKey ? root.combineState : ({})
            amountLepta: d.amountLepta
            ready: d.nodeReady
            onCombineRequested: root.combineRequested(d.fromAddress)
        }

        LogosButton {
            objectName: "reviewBridge"
            Layout.fillWidth: true
            variant: LogosButton.Variant.Primary
            text: qsTr("Review bridge")
            // Only into this version's channel, and only once it's confirmed on this
            // network: a deposit into a channel that isn't there goes nowhere.
            enabled: d.canReview
            onClicked: reviewDialog.open()
        }

        // A running bridge: you can leave and come back.
        LogosNotice {
            objectName: "bridgeProgress"
            Layout.fillWidth: true
            shown: d.bridging
            severity: LogosNotice.Info
            closable: false
            title: qsTr("Bridging %1 to %2").arg(Units.format(String(root.bridgeState.amountLepta || ""))).arg(String(root.bridgeState.to || ""))
            message: d.stepText + "  " + qsTr("You can leave this page; keep Basecamp open until it's deposited.")
        }

        LogosNotice {
            id: resultNotice
            objectName: "bridgeResult"
            Layout.fillWidth: true
            readonly property bool sent: d.step === "done"
            shown: d.step === "done" || d.step === "failed"
            severity: sent ? LogosNotice.Success : LogosNotice.Error
            title: sent ? qsTr("Deposit submitted. It reaches LEZ after finality (about 10 h).") : qsTr("Bridge failed")
            message: sent ? String(root.bridgeState.hash || "") : String(root.bridgeState.error || "")
            closable: false
            actions: [
                LogosCopyButton {
                    visible: resultNotice.sent
                    value: String(root.bridgeState.hash || "")
                }
            ]
        }
    }

    Item {
        Layout.fillHeight: true
        Layout.fillWidth: true
    }

    LogosDialog {
        id: reviewDialog
        objectName: "bridgeReview"
        title: qsTr("Bridge to LEZ")
        preferredWidth: form.maxWidth
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        body: ColumnLayout {
            spacing: Theme.spacing.small

            Repeater {
                model: root.target ? [[qsTr("From"), d.fromAddress], [qsTr("Amount"), d.amountText + " " + Units.SYMBOL], [qsTr("To LEZ account"), d.targetName + " (" + d.targetSource + ")"], [qsTr("Deposit code"), String(root.target.depositCode || "")], [qsTr("Channel"), root.lezChannel]] : []
                delegate: ColumnLayout {
                    id: reviewRow
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 0
                    LogosText {
                        text: reviewRow.modelData[0]
                        font.pixelSize: Theme.typography.secondaryText
                        color: Theme.palette.textSecondary
                    }
                    LogosSelectableText {
                        Layout.fillWidth: true
                        text: reviewRow.modelData[1]
                        wrapMode: TextEdit.WrapAnywhere
                        font.family: Theme.typography.mono
                        font.pixelSize: Theme.typography.secondaryText
                    }
                }
            }
            LogosText {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacing.small
                wrapMode: Text.WordWrap
                font.pixelSize: Theme.typography.secondaryText
                color: Theme.palette.textSecondary
                text: qsTr("If you don't hold a note of exactly this amount, this takes two transactions: one makes that note (change returns to the From account), the next deposits it once it's in a block. The tokens reach LEZ after the deposit is final, about 10 hours. A deposit can't be undone.")
            }
        }

        leftActions: [
            LogosButton {
                objectName: "bridgeBack"
                text: qsTr("Back")
                onClicked: reviewDialog.close()
            }
        ]
        rightActions: [
            LogosButton {
                objectName: "bridgeConfirm"
                variant: LogosButton.Variant.Primary
                text: qsTr("Confirm & bridge")
                // The checks again: the channel or the account can change while it's open.
                enabled: d.canReview
                onClicked: {
                    root.bridgeRequested(d.fromAddress, d.amountText, String(root.target.depositCode || ""), d.targetName);
                    reviewDialog.close();
                }
            }
        ]
    }
}
