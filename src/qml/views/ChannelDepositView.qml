import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "../controls"
import "../Units.js" as Units

// Multi-step wizard for channel_deposit:
//   1. Fill fields   → accounts, amount, channel id, metadata, tip
//   2. Confirm       → review the exact payload
//   3. Result        → tx hash (copyable) or error
ColumnLayout {
    id: root

    // Rows, not the remoted model: a combo reads currentValue at currentIndex,
    // and the replica lands count-first. Rows also carry the name and balance,
    // so a picker can show what an account IS rather than bare hex.
    property var accountRows: []
    // Lepta by lowercase address without 0x, live; accountRows' copy is only as
    // fresh as the last time the account list changed.
    property var accountBalances: ({})

    function balanceOf(address) {
        const key = String(address || "").trim().toLowerCase()
        return root.accountBalances[key.startsWith("0x") ? key.slice(2) : key] || ""
    }
    property bool nodeRunning: false
    // A known LEZ channel id this build ships, or empty. Nothing on the LEZ side
    // publishes it — not the wallet, not the indexer — so without a configured
    // value there is nothing to offer and the preset is absent rather than
    // disabled.
    property string lezChannelId: ""
    // Why the node cannot answer, or empty when it can.
    property string nodeOffReason: ""
    // A LogosNotice.Severity for the banner above.
    property int nodeOffSeverity: LogosNotice.Info

    signal submitRequested(string channelIdHex, string fundingKeyHex, string holderKeyHex, string amount, string metadataBase58, string optionalTipHex)
    signal copyToClipboard(string text)

    // Called by the parent after the backend call returns.
    function setSubmitResult(success, text) {
        d.resultPending = false
        d.resultSuccess = success
        d.resultText = text
    }

    spacing: Theme.spacing.large

    QtObject {
        id: d

        property int step: 0
        readonly property int stepCount: 3

        readonly property var addressHexRegExp: /^(0x)?[0-9a-fA-F]{64}$/

        // Pays the amount and the fee, and gets the change.
        property string sourceAddress: ""
        // Owns the deposit in the channel. Starts as the source.
        property string holderAddress: ""

        readonly property string sourceBalance: root.balanceOf(sourceAddress)
        readonly property string amountLepta:
            Units.toLepta(Units.normalizeInput(amountField.text))
        // An unknown balance says nothing about affordability.
        readonly property bool overBalance:
            /^[0-9]+$/.test(sourceBalance) && Units.compareLepta(amountLepta, sourceBalance) > 0

        // result state
        property bool resultPending: false
        property bool resultSuccess: false
        property string resultText: ""

        // --- Metadata (base58-encoded bytes) ---

        // The actual base58 → bytes decoding happens in the C++ backend; here we
        // only check the input uses the base58 (Bitcoin) alphabet. Plain base58
        // has no checksum, so a valid-alphabet string always decodes.
        function metadataIsValid() {
            var s = metadataField.text.trim()
            if (s === "")
                return true // optional
            return /^[1-9A-HJ-NP-Za-km-z]+$/.test(s)
        }

        function tipIsValid() {
            return tipField.text.trim() === "" || tipField.textInput.acceptableInput
        }

        function fieldsValid() {
            return d.sourceAddress.length > 0
                && d.holderAddress.length > 0
                && /[1-9]/.test(d.amountLepta)
                && !d.overBalance
                && channelIdField.textInput.acceptableInput
                && metadataIsValid()
                && tipIsValid()
        }

        function goBack() {
            if (step > 0)
                step--
        }

        function submit() {
            d.resultPending = true
            d.resultSuccess = false
            d.resultText = ""
            step = 2
            root.submitRequested(
                channelIdField.text.trim(),
                d.sourceAddress,
                d.holderAddress,
                Units.normalizeInput(amountField.text),
                metadataField.text.trim(),
                tipField.text.trim())
        }

        function reset() {
            sourceAddress = ""
            holderAddress = ""
            amountField.text = ""
            lezChannelCheck.checked = false
            channelIdField.text = ""
            metadataField.text = ""
            tipField.text = ""
            resultText = ""
            resultPending = false
            step = 0
        }

        function summaryLines() {
            return [
                { k: qsTr("Channel ID"), v: channelIdField.text.trim() },
                { k: qsTr("Deposit from"), v: d.sourceAddress },
                { k: qsTr("Owner in the channel"), v: d.holderAddress },
                { k: qsTr("Amount"), v: Units.format(d.amountLepta) },
                { k: qsTr("Metadata (base58)"), v: metadataField.text.trim() || qsTr("(none)") },
                { k: qsTr("Optional tip hex"), v: tipField.text.trim() || qsTr("(current tip)") }
            ]
        }
    }

    component AccountPicker: AccountComboBox {
        id: picker
        Layout.fillWidth: true
        model: root.accountRows
        delegate: LogosItemDelegate {
            required property var modelData
            required property int index
            width: picker.width
            implicitHeight: Math.max(
                36, implicitContentHeight + topPadding + bottomPadding)
            highlighted: picker.highlightedIndex === index
            contentItem: AccountSummary {
                keyName: modelData.name || ""
                roleLabel: modelData.roleLabel || ""
                address: modelData.address || ""
                balance: root.balanceOf(modelData.address)
            }
        }
    }

    component FieldLabel: LogosText {
        Layout.fillWidth: true
        font.pixelSize: Theme.typography.secondaryText
        color: Theme.palette.textSecondary
    }

    NodeOffNotice {
        reason: root.nodeOffReason
        reasonSeverity: root.nodeOffSeverity
    }

    // ---- Header / step indicator ----
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacing.medium

        Item { Layout.fillWidth: true }
        LogosText {
            text: qsTr("Step %1 of %2").arg(d.step + 1).arg(d.stepCount)
            font.pixelSize: Theme.typography.secondaryText
            color: Theme.palette.textSecondary
        }
        LogosInfoButton {
            title: qsTr("Channel Deposit")
            Layout.alignment: Qt.AlignVCenter
            text: qsTr("Deposit tokens into a channel. Pick the account that pays, the amount, the channel and the account that owns the deposit, then confirm to submit. The paying account also pays the transaction fee.")
        }
    }

    StackLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        currentIndex: d.step

        // ---- Step 0: Fields ----
        LogosScrollView {
            id: fieldsScroll
            ColumnLayout {
                width: fieldsScroll.availableWidth
                spacing: Theme.spacing.medium

                FieldLabel { text: qsTr("Deposit from") }
                AccountPicker {
                    objectName: "depositSourcePicker"
                    placeholderText: qsTr("Choose an account")
                    address: d.sourceAddress
                    onPicked: function(address) {
                        d.sourceAddress = address
                        if (d.holderAddress.length === 0)
                            d.holderAddress = address
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    FieldLabel { text: qsTr("Amount (%1)").arg(Units.SYMBOL) }
                    LogosText {
                        objectName: "depositAvailable"
                        Layout.alignment: Qt.AlignRight
                        visible: text.length > 0
                        text: Units.format(d.sourceBalance).length > 0
                              ? qsTr("Available: %1").arg(Units.format(d.sourceBalance)) : ""
                        font.pixelSize: Theme.typography.secondaryText
                        color: Theme.palette.textSecondary
                    }
                }
                LogosTextField {
                    id: amountField
                    objectName: "depositAmountField"
                    Layout.fillWidth: true
                    placeholderText: qsTr("0.00")
                    validator: RegularExpressionValidator {
                        regularExpression: Units.inputRegExp(Qt.locale())
                    }
                }
                LogosText {
                    Layout.fillWidth: true
                    visible: d.overBalance
                    text: qsTr("More than this account holds.")
                    color: Theme.palette.error
                    font.pixelSize: Theme.typography.secondaryText
                    wrapMode: Text.WordWrap
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.medium

                    LogosText {
                        text: qsTr("Channel ID hex")
                        font.pixelSize: Theme.typography.secondaryText
                    }
                    Item { Layout.fillWidth: true }
                    LogosCheckbox {
                        id: lezChannelCheck
                        Layout.alignment: Qt.AlignVCenter
                        visible: root.lezChannelId.length > 0
                        text: qsTr("LEZ testnet")
                        font.pixelSize: Theme.typography.secondaryText
                        // Clears on the way out: the operator unticked to supply
                        // their own channel, and leaving the preset behind would
                        // show a value the tick says is not in use.
                        onToggled: channelIdField.text = checked ? root.lezChannelId : ""
                    }
                }
                LogosTextField {
                    id: channelIdField
                    Layout.fillWidth: true
                    placeholderText: qsTr("64 hex characters")
                    readOnly: lezChannelCheck.checked
                    validator: RegularExpressionValidator {
                        regularExpression: d.addressHexRegExp
                    }
                }
                LogosText {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    visible: channelIdField.text.trim().length > 0
                             && !channelIdField.textInput.acceptableInput
                    text: qsTr("A channel ID is 64 hex characters (32 bytes).")
                    color: Theme.palette.error
                    font.pixelSize: Theme.typography.secondaryText
                    wrapMode: Text.WordWrap
                }

                FieldLabel { text: qsTr("Owner in the channel") }
                AccountPicker {
                    objectName: "depositHolderPicker"
                    placeholderText: qsTr("Choose an account")
                    address: d.holderAddress
                    onPicked: function(address) { d.holderAddress = address }
                }

                LogosText {
                    text: qsTr("Metadata (base58, optional)")
                    font.pixelSize: Theme.typography.secondaryText
                }
                LogosTextField {
                    id: metadataField
                    Layout.fillWidth: true
                    placeholderText: qsTr("Base58-encoded metadata bytes")
                }
                LogosText {
                    Layout.fillWidth: true
                    text: qsTr("Input must be base58-encoded; it is decoded to bytes before submission.")
                    color: Theme.palette.textSecondary
                    font.pixelSize: Theme.typography.secondaryText
                    wrapMode: Text.WordWrap
                }
                LogosText {
                    Layout.fillWidth: true
                    visible: metadataField.text.trim() !== "" && !d.metadataIsValid()
                    text: qsTr("Invalid base58 input")
                    color: Theme.palette.error
                    font.pixelSize: Theme.typography.secondaryText
                    wrapMode: Text.WordWrap
                }

                LogosText {
                    text: qsTr("Optional tip hex (leave empty for current tip)")
                    font.pixelSize: Theme.typography.secondaryText
                }
                LogosTextField {
                    id: tipField
                    Layout.fillWidth: true
                    placeholderText: qsTr("64 hex characters")
                    validator: RegularExpressionValidator {
                        regularExpression: d.addressHexRegExp
                    }
                }
            }
        }

        // ---- Step 1: Confirm ----
        ColumnLayout {
            spacing: Theme.spacing.medium

            LogosText {
                Layout.fillWidth: true
                text: qsTr("Review the deposit. This is the exact payload that will be submitted.")
                color: Theme.palette.textSecondary
                font.pixelSize: Theme.typography.secondaryText
                wrapMode: Text.WordWrap
            }

            LogosFrame {
                Layout.fillWidth: true
                Layout.fillHeight: true
                padding: Theme.spacing.large
                backgroundColor: Theme.palette.surfaceRecessed
                borderColor: "transparent"
                radius: Theme.spacing.radiusLarge

                contentItem: LogosScrollView {
                    id: confirmScroll
                    ColumnLayout {
                        width: confirmScroll.availableWidth
                        spacing: Theme.spacing.medium
                        Repeater {
                            // Re-evaluated when the confirm step is shown so it
                            // reflects the latest field values.
                            model: d.step === 1 ? d.summaryLines() : []
                            delegate: ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spacing.tiny
                                LogosText {
                                    text: modelData.k
                                    font.pixelSize: Theme.typography.secondaryText
                                    color: Theme.palette.textSecondary
                                }
                                LogosText {
                                    Layout.fillWidth: true
                                    text: modelData.v
                                    font.pixelSize: Theme.typography.secondaryText
                                    wrapMode: Text.WrapAnywhere
                                }
                            }
                        }
                    }
                }
            }
        }

        // ---- Step 2: Result ----
        ColumnLayout {
            spacing: Theme.spacing.medium

            LogosText {
                Layout.alignment: Qt.AlignHCenter
                visible: d.resultPending
                text: qsTr("Submitting deposit…")
                color: Theme.palette.textSecondary
                font.pixelSize: Theme.typography.secondaryText
            }
            LogosSpinner {
                Layout.alignment: Qt.AlignHCenter
                visible: d.resultPending
                running: d.resultPending
            }

            // Same severity surface the transfer result uses, so a deposit
            // reports itself the same way a transfer does.
            LogosNotice {
                Layout.fillWidth: true
                visible: !d.resultPending

                severity: d.resultSuccess ? LogosNotice.Success : LogosNotice.Error
                title: d.resultSuccess ? qsTr("Deposit submitted")
                                       : qsTr("Deposit failed")
                message: d.resultText
                shown: !d.resultPending && d.resultText !== ""
                closable: false

                actions: [
                    LogosCopyButton {
                        visible: d.resultSuccess && d.resultText !== ""
                        value: d.resultText
                    }
                ]
            }

            Item { Layout.fillHeight: true }
        }
    }

    // ---- Footer navigation ----
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacing.small

        LogosButton {
            text: qsTr("Back")
            visible: d.step === 1
            onClicked: d.goBack()
        }
        Item { Layout.fillWidth: true }

        // Step 0: Next
        LogosButton {
            text: qsTr("Next")
            visible: d.step === 0
            enabled: d.fieldsValid()
            onClicked: d.step = 1
        }
        // Step 1: Confirm & submit
        // An account can leave the list after the fields were filled in.
        LogosButton {
            objectName: "depositConfirmButton"
            text: qsTr("Confirm & deposit")
            visible: d.step === 1
            enabled: root.nodeRunning && d.fieldsValid()
            onClicked: d.submit()
        }
        // Step 2: New deposit (after completion)
        LogosButton {
            text: qsTr("New deposit")
            visible: d.step === 2 && !d.resultPending
            onClicked: d.reset()
        }
    }
}
