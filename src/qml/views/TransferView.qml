pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls
import Logos.Icons
import Logos.Layouts

import "../controls"
import "../Units.js" as Units

// Transfer funds panel. Data in, signals out; BlockchainView makes the calls.
ColumnLayout {
    id: root

    // Rows, not the remoted model: the replica lands count-first, and a combo's
    // currentValue reads at currentIndex — so a quick Send could transfer from
    // an empty key. A QVariantList lands whole.
    required property var accountRows
    // Lepta by lowercase address without 0x (backend accountBalances).
    property var accountBalances: ({})

    property bool nodeRunning: false
    // Why the node cannot answer, or empty when it can.
    property string nodeOffReason: ""
    // A LogosNotice.Severity for the banner above.
    property int nodeOffSeverity: LogosNotice.Info
    // BlockchainBackend.noteLimits and combineState: how much one transfer can carry.
    property var noteLimits: ({})
    property var combineState: ({})

    signal transferRequested(string fromKeyHex, string toKeyHex, string amount)
    signal copyToClipboard(string text)
    signal noteLimitWanted(string addressHex)
    signal combineRequested(string addressHex)

    property string resultHash: ""
    property string resultError: ""

    function setTransferHash(hash) {
        root.resultHash = hash;
        root.resultError = "";
    }

    function setTransferError(message) {
        root.resultError = message;
        root.resultHash = "";
    }

    QtObject {
        id: d

        // Running AND caught up: nodeOffReason is empty only then. A node still catching
        // up reports zero balances and may put a transaction on a branch that loses (the
        // 12-01 deposit), so the whole form waits for this.
        readonly property bool nodeReady: root.nodeRunning && root.nodeOffReason.length === 0

        // The account to send from: as picked, then whatever the picker shows.
        property string pickedFrom: ""
        readonly property string fromAddress: transferFromCombo.selected
        readonly property string fromKey: d.fromAddress.toLowerCase().replace(/^0x/, "")
        onFromAddressChanged: if (d.fromAddress.length > 0)
            root.noteLimitWanted(d.fromAddress)

        // A recipient picked from your accounts shows in the field as
        // "Name · 8552fc20…87c02a", read-only, with a clear button; the full key is kept
        // here. A typed key is used as typed.
        property string pickedAddress: ""
        readonly property string typedKey: String(transferToField.text || "").trim().toLowerCase().replace(/^0x/, "")
        readonly property string recipientKey: d.pickedAddress.length > 0 ? d.pickedAddress : d.typedKey
        readonly property bool recipientValid: /^[0-9a-f]{64}$/.test(d.recipientKey)

        readonly property string amountLepta: Units.toLepta(Units.normalizeInput(transferAmountField.text))
        // An unknown balance says nothing about affordability, so it must not read
        // as "insufficient".
        readonly property bool overBalance: /^[0-9]+$/.test(transferFromCombo.balance) && Units.compareLepta(d.amountLepta, transferFromCombo.balance) > 0

        function pickRecipient(address, name) {
            d.pickedAddress = String(address).toLowerCase();
            transferToField.text = (name ? name + "  ·  " : "") + transferFromCombo.shortKey(d.pickedAddress);
        }
        function clearRecipient() {
            d.pickedAddress = "";
            transferToField.text = "";
        }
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
                id: transferFromCombo
                objectName: "transferFromCombo"
                model: root.accountRows
                balances: root.accountBalances
                ready: d.nodeReady
                address: d.pickedFrom
                onPicked: function (address) {
                    d.pickedFrom = address;
                }
            }
        }

        // A key pasted in, or one of your own accounts.
        LogosFormField {
            id: toField
            Layout.fillWidth: true
            label: qsTr("To")
            error: d.pickedAddress.length === 0 && d.typedKey.length > 0 && !d.recipientValid ? qsTr("A recipient key is 64 hex characters.") : ""

            RowLayout {
                spacing: Theme.spacing.small

                LogosTextField {
                    id: transferToField
                    objectName: "transferTo"
                    Layout.fillWidth: true
                    placeholderText: qsTr("Recipient key, 64 hex characters")
                    readOnly: d.pickedAddress.length > 0
                    rightPadding: clearTo.visible ? clearTo.width + Theme.spacing.medium : Theme.spacing.medium

                    LogosIconButton {
                        id: clearTo
                        objectName: "transferToClear"
                        anchors.right: parent.right
                        anchors.rightMargin: Theme.spacing.small
                        anchors.verticalCenter: parent.verticalCenter
                        visible: transferToField.text.length > 0
                        flat: true
                        size: Theme.size.controlXSmall
                        iconSize: Theme.size.iconSmall
                        iconSource: LogosIcons.close
                        onClicked: d.clearRecipient()
                    }
                }
                LogosButton {
                    id: myAccountsButton
                    objectName: "transferToMyAccounts"
                    text: qsTr("My accounts")
                    enabled: root.accountRows.length > 1
                    onClicked: ownAccountsMenu.popupUnder(transferToField)
                }
            }

            // Your other accounts, without the one sending.
            LogosMenu {
                id: ownAccountsMenu
                // As wide as the field it opens under, so the keys have room.
                width: transferToField.width
                Instantiator {
                    model: root.accountRows
                    delegate: LogosMenuItem {
                        id: accountItem
                        required property var modelData
                        readonly property string address: String(accountItem.modelData.address || "")
                        readonly property string name: accountItem.modelData.name || accountItem.modelData.roleLabel || ""
                        visible: accountItem.address !== d.fromAddress
                        height: visible ? implicitHeight : 0
                        text: (accountItem.name ? accountItem.name + "  ·  " : "") + transferFromCombo.shortKey(accountItem.address)
                        onTriggered: d.pickRecipient(accountItem.address, accountItem.name)
                    }
                    onObjectAdded: function (index, object) {
                        ownAccountsMenu.insertItem(index, object);
                    }
                    onObjectRemoved: function (index, object) {
                        ownAccountsMenu.removeItem(object);
                    }
                }
            }
        }

        LogosFormField {
            objectName: "transferAmountBlock"
            Layout.fillWidth: true
            label: qsTr("Amount")
            help: d.nodeReady && Units.format(transferFromCombo.balance).length > 0 ? qsTr("%1 available").arg(Units.format(transferFromCombo.balance)) : ""
            error: d.overBalance ? qsTr("More than this account holds.") : ""

            LogosTextField {
                id: transferAmountField
                objectName: "transferAmountField"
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
            id: transferButton
            objectName: "transferSend"
            Layout.fillWidth: true
            variant: LogosButton.Variant.Primary
            text: qsTr("Send")
            // A transfer needs a node to build and submit it. Without one
            // the form would take the details and fail at the module.
            enabled: d.nodeReady && d.fromAddress.length > 0 && d.recipientValid && d.amountLepta.length > 0 && !d.overBalance && !noteLimit.overLimit
            // Canonical tokens; the backend scales it to lepta.
            onClicked: root.transferRequested(d.fromAddress, d.recipientKey, Units.normalizeInput(transferAmountField.text))
        }

        LogosNotice {
            id: resultNotice
            Layout.fillWidth: true
            readonly property bool sent: root.resultHash.length > 0
            severity: sent ? LogosNotice.Success : LogosNotice.Error
            title: sent ? qsTr("Transaction sent") : qsTr("Transfer failed")
            message: sent ? root.resultHash : root.resultError
            shown: sent || root.resultError.length > 0
            closable: false
            actions: [
                LogosCopyButton {
                    visible: resultNotice.sent
                    value: root.resultHash
                }
            ]
        }
    }

    Item {
        Layout.fillHeight: true
        Layout.fillWidth: true
    }
}
