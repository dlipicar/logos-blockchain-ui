import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls
import Logos.Icons

import "Units.js" as Units

// Managed logosd runtime & Blend Network ([Owner Row 99 / G761] & [G758])
// cards displayed at the top of the Settings tab.
ColumnLayout {
    id: root

    property bool ready: false
    property string nodeVersion: ""
    property string nodeCommit: ""
    property string forkDigestHex: ""
    property int discoveredPeers: 0
    property bool remoteMode: false
    property bool canSpend: true

    // Blend state
    property string blendDeclarationState: "not-declared"
    property bool blendIsCore: false
    property string blendEpochPeersHealthy: "0"
    property string blendMinimumStake: "0"
    property string blendNodeId: ""
    property string blendStakeKeyHex: ""
    property string blendEstimatedReward: "0"
    property int blendActivationDelayEpochs: 0
    property int blendWithdrawalDelayEpochs: 0

    property string blendStatusMessage: ""
    property bool blendStatusIsError: false

    signal refreshBlendRequested()
    signal blendJoinConfirmed(string locator, string noteIdHex)
    signal remoteModeToggled(bool enabled)
    signal restartBlockchainRequested()

    spacing: Theme.spacing.large

    // [Owner Row 99 / G761] Mandatory Blend Stake-Lock Confirmation Dialog
    LogosWarningDialog {
        id: blendStakeLockDialog
        objectName: "blendStakeLockDialog"

        readonly property Item hostOverlay: root.Overlay.overlay
        parent: hostOverlay
        anchors.centerIn: parent
        modal: true
        preferredWidth: 520

        title: qsTr("Confirm Blend Core Node Stake Lock")
        accentColor: Theme.palette.warning
        iconSource: LogosIcons.warning

        property string pendingLocator: ""
        property string pendingNoteId: ""

        onOpened: stakeLockAckCheck.checked = false

        body: ColumnLayout {
            spacing: Theme.spacing.medium

            LogosText {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: Theme.palette.warning
                font.pixelSize: Theme.typography.secondaryText
                font.weight: Theme.typography.weightBold
                text: qsTr("WARNING: Joining Blend as a Core Node locks your stake note in logos-blockchain 0.4.0.")
            }

            LogosText {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: Theme.palette.textSecondary
                font.pixelSize: Theme.typography.secondaryText
                text: qsTr("In 0.4.0, blend_withdraw fails and the HTTP /sdp/withdrawal endpoint is permanently disabled. Your staked note cannot be withdrawn until a future node upgrade.")
            }

            LogosCheckbox {
                id: stakeLockAckCheck
                text: qsTr("I understand that my Blend stake will remain locked in 0.4.0")
                font.pixelSize: Theme.typography.secondaryText
            }
        }

        leftActions: [
            LogosButton {
                text: qsTr("Cancel")
                onClicked: blendStakeLockDialog.close()
            }
        ]

        rightActions: [
            LogosButton {
                variant: LogosButton.Variant.Primary
                text: qsTr("Join as Core Node")
                enabled: stakeLockAckCheck.checked
                onClicked: {
                    blendStakeLockDialog.close()
                    root.blendJoinConfirmed(
                        blendStakeLockDialog.pendingLocator,
                        blendStakeLockDialog.pendingNoteId
                    )
                }
            }
        ]
    }

    // ---- Card 1: logosd Managed Runtime & Remote Mode ([G758]) ----
    LogosFrame {
        Layout.fillWidth: true
        padding: Theme.spacing.large
        backgroundColor: Theme.palette.surfaceRaised
        borderColor: "transparent"
        radius: Theme.spacing.radiusLarge

        contentItem: ColumnLayout {
            spacing: Theme.spacing.small

            RowLayout {
                Layout.fillWidth: true
                Layout.bottomMargin: Theme.spacing.small
                spacing: Theme.spacing.small

                LogosText {
                    text: qsTr("Runtime (logosd)")
                    color: Theme.palette.text
                    font.pixelSize: Theme.typography.panelTitleText
                    font.weight: Theme.typography.weightMedium
                }

                Item { Layout.fillWidth: true }

                LogosButton {
                    text: qsTr("Restart blockchain_module")
                    enabled: root.ready
                    onClicked: root.restartBlockchainRequested()
                }
            }

            LogosText {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                text: qsTr("In Basecamp on logos-core-nim, logosd manages the blockchain core module lifecycle and configuration.")
                color: Theme.palette.textSecondary
                font.pixelSize: Theme.typography.secondaryText
            }

            HashRow {
                visible: root.nodeVersion.length > 0
                label: qsTr("Version")
                labelWidth: 96
                value: root.nodeVersion + (root.nodeCommit.length > 0 ? (" (" + root.nodeCommit + ")") : "")
            }

            HashRow {
                visible: root.forkDigestHex.length > 0
                label: qsTr("Fork digest")
                labelWidth: 96
                value: root.forkDigestHex
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacing.small
                spacing: Theme.spacing.small

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.tiny

                    LogosText {
                        text: qsTr("Remote Read-Only Mode")
                        font.pixelSize: Theme.typography.secondaryText
                        font.weight: Theme.typography.weightMedium
                        color: Theme.palette.text
                    }
                    LogosText {
                        Layout.fillWidth: true
                        wrapMode: Text.WordWrap
                        text: qsTr("Disables wallet spends, key management, and PoW mining controls while keeping explorer and monitoring active.")
                        font.pixelSize: Theme.typography.secondaryText
                        color: Theme.palette.textTertiary
                    }
                }

                LogosSwitch {
                    checked: root.remoteMode
                    enabled: root.ready
                    onToggled: root.remoteModeToggled(checked)
                }
            }
        }
    }

    // ---- Card 2: Blend Network ([Owner Row 99 / G761]) ----
    LogosFrame {
        Layout.fillWidth: true
        padding: Theme.spacing.large
        backgroundColor: Theme.palette.surfaceRaised
        borderColor: "transparent"
        radius: Theme.spacing.radiusLarge

        contentItem: ColumnLayout {
            spacing: Theme.spacing.small

            RowLayout {
                Layout.fillWidth: true
                Layout.bottomMargin: Theme.spacing.small
                spacing: Theme.spacing.small

                LogosText {
                    text: qsTr("Blend Network")
                    color: Theme.palette.text
                    font.pixelSize: Theme.typography.panelTitleText
                    font.weight: Theme.typography.weightMedium
                }

                LogosBadge {
                    text: root.blendIsCore ? qsTr("Core Node") : qsTr("Edge")
                    backgroundColor: Theme.palette.backgroundButton
                    borderColor: root.blendIsCore ? Theme.palette.accentYellowSoft : Theme.palette.info
                    labelItem.color: root.blendIsCore ? Theme.palette.accentYellowSoft : Theme.palette.info
                    labelItem.font.pixelSize: Theme.typography.secondaryText
                }

                Item { Layout.fillWidth: true }

                LogosButton {
                    text: qsTr("Refresh")
                    enabled: root.ready
                    onClicked: root.refreshBlendRequested()
                }
            }

            HashRow {
                label: qsTr("State")
                labelWidth: 110
                value: root.blendDeclarationState
                       + " · " + qsTr("Min stake: %1").arg(Units.format(root.blendMinimumStake) || "0")
                       + " · " + qsTr("Healthy peers: %1").arg(root.blendEpochPeersHealthy)
            }

            HashRow {
                visible: root.blendNodeId.length > 0
                label: qsTr("Node ID")
                labelWidth: 110
                value: root.blendNodeId
            }

            HashRow {
                visible: root.blendStakeKeyHex.length > 0
                label: qsTr("Stake key")
                labelWidth: 110
                value: root.blendStakeKeyHex
            }

            LogosText {
                Layout.topMargin: Theme.spacing.small
                text: qsTr("Core node locator (multiaddr)")
                font.pixelSize: Theme.typography.secondaryText
                color: Theme.palette.textSecondary
            }

            LogosTextField {
                id: blendLocatorField
                Layout.fillWidth: true
                placeholderText: qsTr("/ip4/.../udp/.../quic-v1")
                enabled: root.ready && root.canSpend && !root.remoteMode
            }

            LogosText {
                text: qsTr("Service note ID (optional, 64 hex)")
                font.pixelSize: Theme.typography.secondaryText
                color: Theme.palette.textSecondary
            }

            LogosTextField {
                id: blendNoteField
                Layout.fillWidth: true
                placeholderText: qsTr("Leave empty for automatic note selection")
                enabled: root.ready && root.canSpend && !root.remoteMode
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacing.small
                Item { Layout.fillWidth: true }
                LogosButton {
                    variant: LogosButton.Variant.Primary
                    text: qsTr("Join Blend as Core Node…")
                    enabled: root.ready && root.canSpend && !root.remoteMode
                             && blendLocatorField.text.trim().length > 0
                    onClicked: {
                        blendStakeLockDialog.pendingLocator = blendLocatorField.text.trim()
                        blendStakeLockDialog.pendingNoteId = blendNoteField.text.trim()
                        blendStakeLockDialog.open()
                    }
                }
            }

            LogosNotice {
                Layout.fillWidth: true
                shown: root.blendStatusMessage.length > 0
                severity: root.blendStatusIsError ? LogosNotice.Error : LogosNotice.Success
                title: root.blendStatusIsError ? qsTr("Blend action failed") : qsTr("Blend updated")
                message: root.blendStatusMessage
                closable: true
                onDismissed: {
                    root.blendStatusMessage = ""
                    shown = Qt.binding(function() { return root.blendStatusMessage.length > 0 })
                }
            }
        }
    }
}
