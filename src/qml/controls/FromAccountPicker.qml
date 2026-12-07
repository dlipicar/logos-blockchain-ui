import QtQuick

import Logos.Theme
import Logos.Controls

// The From account of Transfer and Bridge: each account with its name, a shortened key
// and its balance, so the balance always has room. `address` in, `picked(address)` out,
// as AccountComboBox; `balance` is the picked account's.
AccountComboBox {
    id: root

    // Lepta by lowercase address without 0x (backend accountBalances). The rows aren't
    // rebuilt when a balance moves (that would reset the picker), so balances come from here.
    property var balances: ({})
    // Balances are only shown once the node is caught up: before that it reports zeros.
    property bool ready: true

    // The selected account and its balance in lepta ("" when not known yet). Read from
    // the selection itself, so they follow whatever moved it.
    readonly property string selected: String(root.currentValue || "")
    readonly property string balance: root.balanceOf(root.selected)

    function balanceOf(address) {
        const key = String(address || "").toLowerCase().replace(/^0x/, "");
        const v = root.balances ? root.balances[key] : undefined;
        return v !== undefined && v !== null ? String(v) : "";
    }
    function shortKey(key) {
        return key.length > 16 ? key.slice(0, 8) + "…" + key.slice(-6) : key;
    }

    placeholderText: qsTr("From account")
    editable: false

    delegate: LogosItemDelegate {
        id: row
        required property var modelData
        required property int index
        width: root.width
        highlighted: root.highlightedIndex === row.index
        contentItem: AccountSummary {
            keyName: row.modelData.name || ""
            roleLabel: row.modelData.roleLabel || ""
            address: root.shortKey(row.modelData.address || "")
            balance: root.ready ? root.balanceOf(row.modelData.address) : ""
            balanceColor: Theme.palette.primary
        }
    }
}
