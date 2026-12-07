import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "../controls"

// blockchain.receive_address: another app (the LEZ app's LEZ → L1 bridge, a contacts
// app) asks for one of this wallet's accounts. The person picks it here; the answer is
// the account's address and label. Cancel, Esc or a click outside answer "cancelled".
// Each answer carries the request it belongs to, so a newer request that reopened the
// dialog is never answered with a pick made for the one before.
LogosDialog {
    id: root

    // { address, label, … } as backend.accountRows has them.
    property var accountRows: []

    signal chosen(string requestId, string address, string label)
    signal cancelled(string requestId)

    function ask(requestId, requesterName) {
        d.requestId = requestId;
        d.requesterName = requesterName;
        d.pickedAddress = "";
        d.answered = false;
        root.open();
    }

    QtObject {
        id: d
        property string requestId: ""
        // Host-attested: the app Basecamp says sent the request.
        property string requesterName: ""
        property string pickedAddress: ""
        property bool answered: false
    }

    modal: true
    preferredWidth: 480
    title: qsTr("Choose an account to receive it")

    onClosed: if (!d.answered)
        root.cancelled(d.requestId)

    body: ColumnLayout {
        objectName: "receiveAddressBody"
        // The dialog itself, for tests: a popup isn't in its items' parent chain.
        readonly property var dialog: root
        spacing: Theme.spacing.medium

        LogosText {
            objectName: "receiveAddressRequester"
            Layout.fillWidth: true
            text: qsTr("%1 asks for one of your Logos Blockchain accounts. Choose which one; " + "only its address is shared.").arg(d.requesterName.length > 0 ? d.requesterName : qsTr("Another app"))
            wrapMode: Text.WordWrap
            color: Theme.palette.textSecondary
            font.pixelSize: Theme.typography.secondaryText
        }

        AccountComboBox {
            objectName: "receiveAddressAccount"
            Layout.fillWidth: true
            visible: root.accountRows.length > 0
            model: root.accountRows
            address: d.pickedAddress
            placeholderText: qsTr("Choose an account")
            onPicked: function (address) {
                d.pickedAddress = address;
            }
        }

        LogosText {
            objectName: "receiveAddressNoAccounts"
            Layout.fillWidth: true
            visible: root.accountRows.length === 0
            text: qsTr("No accounts to choose from yet: they're listed once the node is set up " + "and running.")
            wrapMode: Text.WordWrap
            color: Theme.palette.warning
            font.pixelSize: Theme.typography.secondaryText
        }
    }

    leftActions: [
        LogosButton {
            objectName: "receiveAddressCancel"
            text: qsTr("Cancel")
            onClicked: root.close()
        }
    ]
    rightActions: [
        LogosButton {
            objectName: "receiveAddressChoose"
            variant: LogosButton.Variant.Primary
            text: qsTr("Use this account")
            enabled: /^[0-9a-fA-F]{64}$/.test(d.pickedAddress)
            onClicked: {
                let label = "";
                for (let i = 0; i < root.accountRows.length; ++i)
                    if (root.accountRows[i].address === d.pickedAddress)
                        label = String(root.accountRows[i].name || root.accountRows[i].roleLabel || ""); // the name alone: the asking app shows the key itself
                d.answered = true;
                root.chosen(d.requestId, d.pickedAddress.toLowerCase(), label);
                root.close();
            }
        }
    ]
}
