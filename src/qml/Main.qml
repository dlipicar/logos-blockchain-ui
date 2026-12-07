import QtQuick
import QtQuick.Layouts

// Entry point for `logos-blockchain-ui` (`basecamp-app.cbor`: `main_qml = "Main.qml"`).
// Hosts the authentic official Logos Blockchain UI (`BlockchainView`), wired to
// `blockchain_ui_backend` over `LogosQmlBridge` v2.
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
