import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

// One row of the accounts list. AccountSummary draws it, copy button included;
// this adds the row surface.
// Supports both upstream AccountsModel roles and blockchain_ui_backend
// CborListSource roles (addressHex, balanceLepta, notesTotal, tipHash, loaded).
LogosItemDelegate {
    id: root

    signal copyRequested(string text)

    readonly property string address: {
        if (model && model.addressHex !== undefined && model.addressHex !== null)
            return String(model.addressHex)
        if (model && model.address !== undefined && model.address !== null)
            return String(model.address)
        return ""
    }
    readonly property string balanceText: {
        if (model && model.balanceLepta !== undefined && model.balanceLepta !== null)
            return String(model.balanceLepta)
        if (model && model.balance !== undefined && model.balance !== null)
            return String(model.balance)
        return ""
    }
    readonly property string accountName:
        (model && model.name !== undefined && model.name !== null) ? String(model.name) : ""
    readonly property string accountRoleLabel: {
        if (model && model.roleLabel !== undefined && model.roleLabel !== null && String(model.roleLabel).length > 0)
            return String(model.roleLabel)
        if (model && model.notesTotal !== undefined && Number(model.notesTotal) > 0)
            return qsTr("%n note(s)", "", Number(model.notesTotal))
        return ""
    }

    width: ListView.view ? ListView.view.width : implicitWidth
    implicitHeight: Math.max(36, implicitContentHeight + topPadding + bottomPadding)

    focusPolicy: Qt.NoFocus
    background: Rectangle {
        color: Theme.palette.surfaceRecessed
        radius: Theme.spacing.radiusMedium
    }

    contentItem: RowLayout {
        spacing: Theme.spacing.small

        AccountSummary {
            Layout.fillWidth: true
            keyName: root.accountName
            roleLabel: root.accountRoleLabel
            address: root.address
            balance: root.balanceText
            copyable: true
        }
    }
}
