import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "../controls"
import "../Units.js" as Units

// Transfer funds panel. Extracted from the former WalletView.
ColumnLayout {
    id: root

    // Rows, not the remoted model: the replica lands count-first, and a combo's
    // currentValue reads at currentIndex — so a quick Send could transfer from
    // an empty key. A QVariantList lands whole.
    required property var accountRows

    property bool nodeRunning: false
    // Why the node cannot answer, or empty when it can.
    property string nodeOffReason: ""
    // A LogosNotice.Severity for the banner above.
    property int nodeOffSeverity: LogosNotice.Info

    signal transferRequested(string fromKeyHex, string toKeyHex, string amount)

    // The account to send from, as picked; nothing until the user picks.
    property string fromAddress: ""
    signal copyToClipboard(string text)

    // Lepta by lowercase address without 0x, live; accountRows' copy is only as
    // fresh as the last time the account list changed.
    property var accountBalances: ({})

    function balanceOf(address) {
        const key = String(address || "").trim().toLowerCase()
        return root.accountBalances[key.startsWith("0x") ? key.slice(2) : key] || ""
    }

    readonly property string fromBalance: root.balanceOf(root.fromAddress)

    readonly property string amountLepta:
        Units.toLepta(Units.normalizeInput(transferAmountField.text))
    // An unknown balance says nothing about affordability, so it must not read
    // as "insufficient" (compareLepta takes "" for 0).
    readonly property bool overBalance:
        /^[0-9]+$/.test(fromBalance) && Units.compareLepta(amountLepta, fromBalance) > 0

    property string resultHash: ""
    property string resultError: ""
    // Set for a payment to another wallet, which needs it to import the note.
    property string resultNonce: ""

    function setTransferResult(hash, recipientNoteNonce) {
        root.resultHash = hash
        root.resultNonce = recipientNoteNonce
        root.resultError = ""
    }

    function setTransferError(message) {
        root.resultError = message
        root.resultHash = ""
        root.resultNonce = ""
    }

    spacing: Theme.spacing.large

    NodeOffNotice {
        reason: root.nodeOffReason
        reasonSeverity: root.nodeOffSeverity
    }

    // No container of its own — WalletView provides the page surface. The form's
    // rows sit directly in the root layout.
    ColumnLayout {
        Layout.fillWidth: true
        spacing: Theme.spacing.small

        FieldLabel { text: qsTr("From") }

        AccountComboBox {
            id: transferFromCombo
            objectName: "transferFromCombo"
            Layout.fillWidth: true
            model: root.accountRows
            address: root.fromAddress
            onPicked: function(address) { root.fromAddress = address }
            placeholderText: qsTr("From account")
            editable: false

            delegate: LogosItemDelegate {
                required property var modelData
                required property int index
                width: transferFromCombo.width
                implicitHeight: Math.max(
                    36, implicitContentHeight + topPadding + bottomPadding)
                highlighted: transferFromCombo.highlightedIndex === index
                contentItem: AccountSummary {
                    keyName: modelData.name || ""
                    roleLabel: modelData.roleLabel || ""
                    address: modelData.address || ""
                    balance: root.balanceOf(modelData.address)
                }
            }
        }

        FieldLabel { text: qsTr("To"); Layout.topMargin: Theme.spacing.small }

        LogosTextField {
            id: transferToField
            Layout.fillWidth: true
            placeholderText: qsTr("Recipient key — 64 hex characters")
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacing.small
            FieldLabel { text: qsTr("Amount (%1)").arg(Units.SYMBOL) }
            LogosText {
                objectName: "transferAvailable"
                Layout.alignment: Qt.AlignRight
                visible: text.length > 0
                text: Units.format(root.fromBalance).length > 0
                      ? qsTr("Available: %1").arg(Units.format(root.fromBalance)) : ""
                font.pixelSize: Theme.typography.secondaryText
                color: Theme.palette.textSecondary
            }
        }

        LogosTextField {
            id: transferAmountField
            objectName: "transferAmountField"
            Layout.fillWidth: true
            placeholderText: qsTr("0.00")
            validator: RegularExpressionValidator {
                regularExpression: Units.inputRegExp(Qt.locale())
            }
        }

        LogosText {
            Layout.fillWidth: true
            visible: root.overBalance
            text: qsTr("More than this account holds.")
            font.pixelSize: Theme.typography.secondaryText
            color: Theme.palette.error
            wrapMode: Text.WordWrap
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacing.medium
            spacing: Theme.spacing.small

            LogosButton {
                id: transferButton
                Layout.alignment: Qt.AlignTop
                text: qsTr("Send")
                // A transfer needs a node to build and submit it. Without one
                // the form would take the details and fail at the module.
                enabled: root.nodeRunning
                         && String(transferFromCombo.currentValue || "").trim().length > 0
                         && transferToField.text.trim().length > 0
                         && root.amountLepta.length > 0
                         && !root.overBalance
                // Canonical tokens; the backend scales it to lepta.
                onClicked: root.transferRequested(
                    String(transferFromCombo.currentValue || "").trim(),
                    transferToField.text.trim(),
                    Units.normalizeInput(transferAmountField.text))
            }

        }

        LogosNotice {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacing.medium

            readonly property bool sent: root.resultHash.length > 0

            severity: sent ? LogosNotice.Success : LogosNotice.Error
            title: sent ? qsTr("Transaction sent") : qsTr("Transfer failed")
            message: sent ? root.resultHash : root.resultError
            shown: sent || root.resultError.length > 0
            closable: false

            actions: [
                LogosCopyButton {
                    visible: root.resultHash.length > 0
                    value: root.resultHash
                }
            ]
        }

        LogosNotice {
            objectName: "transferNonceNotice"
            Layout.fillWidth: true
            severity: LogosNotice.Warning
            title: qsTr("Send this nonce to the recipient")
            message: qsTr("Their wallet can't see the payment without it. Copy it now; it isn't shown again.")
                     + "\n" + root.resultNonce
            shown: root.resultNonce.length > 0
            closable: false

            actions: [
                LogosCopyButton {
                    value: root.resultNonce
                }
            ]
        }
    }

    Item { Layout.fillHeight: true }

    component FieldLabel: LogosText {
        Layout.fillWidth: true
        font.pixelSize: Theme.typography.secondaryText
        color: Theme.palette.textSecondary
    }
}
