import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "Units.js" as Units

// [G472] / [G763] Pending Spends Idempotency Log inside WalletView.
ColumnLayout {
    id: root

    property var pendingSpendsModel: null
    property string nodeOffReason: ""
    property int nodeOffSeverity: LogosNotice.Info
    property string statusMessage: ""
    property bool statusIsError: false

    signal pollSpendStatusRequested(string requestIdHex)

    spacing: Theme.spacing.large

    NodeOffNotice {
        reason: root.nodeOffReason
        reasonSeverity: root.nodeOffSeverity
    }

    LogosNotice {
        Layout.fillWidth: true
        shown: root.statusMessage.length > 0
        severity: root.statusIsError ? LogosNotice.Error : LogosNotice.Info
        title: root.statusIsError ? qsTr("Status check failed") : qsTr("Spend status")
        message: root.statusMessage
        closable: true
        onDismissed: {
            root.statusMessage = ""
            shown = Qt.binding(function() { return root.statusMessage.length > 0 })
        }
    }

    LogosText {
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        text: qsTr("Every spend records a persistent idempotency request ID before submission. If a call is interrupted, poll its status here rather than retrying with a new ID.")
        color: Theme.palette.textSecondary
        font.pixelSize: Theme.typography.secondaryText
    }

    LogosText {
        Layout.fillWidth: true
        visible: pendingList.count === 0
        text: qsTr("No pending or recorded spends.")
        color: Theme.palette.textSecondary
        font.pixelSize: Theme.typography.secondaryText
    }

    LogosListView {
        id: pendingList
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: count > 0
        spacing: Theme.spacing.small
        model: root.pendingSpendsModel

        delegate: LogosFrame {
            id: del
            width: pendingList.width
            padding: Theme.spacing.medium
            backgroundColor: Theme.palette.surfaceRecessed
            borderColor: Boolean(model.uncertain) ? Theme.palette.error : Theme.palette.border
            radius: Theme.spacing.radiusMedium

            contentItem: ColumnLayout {
                spacing: Theme.spacing.tiny

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.small

                    LogosBadge {
                        text: String(model.status || "unknown")
                        backgroundColor: Theme.palette.backgroundButton
                        borderColor: Boolean(model.uncertain) ? Theme.palette.error : Theme.palette.borderHairline
                        labelItem.color: Boolean(model.uncertain) ? Theme.palette.error : Theme.palette.text
                        labelItem.font.pixelSize: Theme.typography.secondaryText
                    }

                    LogosText {
                        text: String(model.kind || "spend")
                        font.pixelSize: Theme.typography.secondaryText
                        font.weight: Theme.typography.weightBold
                        color: Theme.palette.text
                    }

                    LogosText {
                        visible: String(model.amountLepta || "0") !== "0"
                        text: Units.format(String(model.amountLepta || "0"))
                        font.pixelSize: Theme.typography.secondaryText
                        color: Theme.palette.success
                    }

                    Item { Layout.fillWidth: true }

                    LogosButton {
                        text: qsTr("Poll Status")
                        onClicked: root.pollSpendStatusRequested(String(model.requestIdHex || ""))
                    }
                }

                HashRow {
                    label: qsTr("Request ID")
                    labelWidth: 80
                    value: String(model.requestIdHex || "")
                }

                HashRow {
                    visible: String(model.txHashHex || "").length > 0
                    label: qsTr("Tx hash")
                    labelWidth: 80
                    value: String(model.txHashHex || "")
                }

                HashRow {
                    visible: String(model.recipientHex || "").length > 0
                    label: qsTr("Target")
                    labelWidth: 80
                    value: String(model.recipientHex || "")
                }

                LogosText {
                    Layout.fillWidth: true
                    visible: String(model.warningMessage || "").length > 0
                    text: String(model.warningMessage || "")
                    color: Theme.palette.error
                    font.pixelSize: Theme.typography.secondaryText
                    wrapMode: Text.WordWrap
                }
            }
        }
    }
}
