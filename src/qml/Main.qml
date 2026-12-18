import QtQuick
import QtQuick.Layouts

// Entry point for `logos-blockchain-ui` (`qt-host.presentation.1` / `Logos.View 1.0`).
// Hosts the authentic official Logos Blockchain UI (`BlockchainView`), wired to
// `blockchain_ui_backend` over `Logos.View 1.0`.
Item {
    id: root
    objectName: "blockchainUiRoot"
    implicitWidth: 1080
    implicitHeight: 760
    Layout.fillWidth: true
    Layout.fillHeight: true

    BlockchainView {
        anchors.fill: parent
    }
}
