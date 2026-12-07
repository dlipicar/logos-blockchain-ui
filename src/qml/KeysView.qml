import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

// [G473] Key Management panel inside WalletView (generateKey / addPlacedKey).
ColumnLayout {
    id: root

    property bool canManageKeys: true
    property bool remoteMode: false
    property string nodeOffReason: ""
    property int nodeOffSeverity: LogosNotice.Info

    property string lastKeyTitle: ""
    property string lastPublicKeyHex: ""
    property string lastApplies: ""
    property string errorMessage: ""

    signal generateKeyRequested(string title, string keyType)
    signal addPlacedKeyRequested(string title, string keyType)

    function setKeyResult(title, pubKeyHex, applies) {
        root.lastKeyTitle = title
        root.lastPublicKeyHex = pubKeyHex
        root.lastApplies = applies
        root.errorMessage = ""
    }

    function setKeyError(msg) {
        root.errorMessage = msg
    }

    spacing: Theme.spacing.large

    NodeOffNotice {
        reason: root.nodeOffReason
        reasonSeverity: root.nodeOffSeverity
    }

    LogosText {
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        text: qsTr("Generate a new keystore key or register a placed key in the managed blockchain node. New keys activate on the next start of blockchain_module.")
        color: Theme.palette.textSecondary
        font.pixelSize: Theme.typography.secondaryText
    }

    ColumnLayout {
        Layout.fillWidth: true
        spacing: Theme.spacing.small

        LogosText {
            text: qsTr("Key title")
            font.pixelSize: Theme.typography.secondaryText
            color: Theme.palette.textSecondary
        }

        LogosTextField {
            id: keyTitleField
            Layout.fillWidth: true
            placeholderText: qsTr("A-Za-z0-9_- (e.g. funding-2)")
            enabled: root.canManageKeys && !root.remoteMode
        }

        LogosText {
            Layout.topMargin: Theme.spacing.small
            text: qsTr("Key type")
            font.pixelSize: Theme.typography.secondaryText
            color: Theme.palette.textSecondary
        }

        LogosComboBox {
            id: keyTypeCombo
            Layout.fillWidth: true
            model: ["zk", "ed25519"]
            enabled: root.canManageKeys && !root.remoteMode
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacing.medium
            spacing: Theme.spacing.small

            LogosButton {
                variant: LogosButton.Variant.Primary
                text: qsTr("Generate Key")
                enabled: root.canManageKeys && !root.remoteMode && keyTitleField.text.trim().length > 0
                onClicked: root.generateKeyRequested(keyTitleField.text.trim(), keyTypeCombo.currentText)
            }

            LogosButton {
                text: qsTr("Import Placed Key")
                enabled: root.canManageKeys && !root.remoteMode && keyTitleField.text.trim().length > 0
                onClicked: root.addPlacedKeyRequested(keyTitleField.text.trim(), keyTypeCombo.currentText)
            }

            Item { Layout.fillWidth: true }
        }
    }

    LogosNotice {
        Layout.fillWidth: true
        shown: root.lastPublicKeyHex.length > 0
        severity: LogosNotice.Success
        title: qsTr("Key added: %1 (%2)").arg(root.lastKeyTitle).arg(root.lastApplies)
        message: root.lastPublicKeyHex
        closable: true
        onDismissed: {
            root.lastPublicKeyHex = ""
            shown = Qt.binding(function() { return root.lastPublicKeyHex.length > 0 })
        }
        actions: [
            LogosCopyButton { value: root.lastPublicKeyHex }
        ]
    }

    LogosNotice {
        Layout.fillWidth: true
        shown: root.errorMessage.length > 0
        severity: LogosNotice.Error
        title: qsTr("Key operation failed")
        message: root.errorMessage
        closable: true
        onDismissed: {
            root.errorMessage = ""
            shown = Qt.binding(function() { return root.errorMessage.length > 0 })
        }
    }

    Item { Layout.fillHeight: true }
}
