import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "../Units.js" as Units

// One transfer spends at most 32 notes (MAX_ZK_SIGNING_KEYS). Mining pays in many tiny
// notes, so a mined balance can be far more than one transfer can carry. Under Amount
// this says how much one transfer can carry, blocks amounts above it (overLimit), and
// offers Combine: the backend merges the 32 largest notes with a transfer to the same
// account. The reading and the combining live in BlockchainBackend (noteLimits,
// combineState); this only shows them.
ColumnLayout {
    id: root

    // noteLimits[address] from the backend: {noteCount, maxOneTxLepta, limited}.
    property var limit: ({})
    // The backend's combineState when it is about this account, else {}.
    property var combine: ({})
    property string amountLepta: ""
    property bool ready: true

    signal combineRequested

    readonly property int maxInputs: 32
    readonly property bool limited: !!root.limit.limited
    readonly property string maxOneTxLepta: String(root.limit.maxOneTxLepta || "")
    readonly property bool overLimit: root.limited && root.amountLepta.length > 0 && Units.compareLepta(root.amountLepta, root.maxOneTxLepta) > 0

    QtObject {
        id: d
        readonly property bool combining: !!root.combine.active
        readonly property string message: {
            switch (String(root.combine.outcome || "")) {
            case "combined":
                return root.limited ? qsTr("Combined. %1 notes left; combine again to send more at once.").arg(root.limit.noteCount) : qsTr("Combined. The whole balance fits in one transfer now.");
            case "fits":
                return qsTr("The whole balance fits in one transfer now.");
            case "timeout":
                return qsTr("The combining transfer hasn't reached a block after 10 minutes. Nothing is lost; try again later.");
            case "error":
                return qsTr("Couldn't combine: %1").arg(String(root.combine.error || ""));
            }
            return d.combining ? qsTr("Combining %1 notes into one; waiting for a block…").arg(root.maxInputs) : "";
        }
    }

    spacing: Theme.spacing.tiny
    visible: root.limited || d.message.length > 0

    LogosText {
        objectName: "noteLimitLine"
        Layout.fillWidth: true
        visible: root.limited
        wrapMode: Text.WordWrap
        textFormat: Text.StyledText
        font.pixelSize: Theme.typography.secondaryText
        color: root.overLimit ? Theme.palette.error : Theme.palette.textSecondary
        text: qsTr("Up to <b>%1</b> in one transfer: this balance is in %2 small notes, and a transfer spends at most %3.").arg(Units.format(root.maxOneTxLepta)).arg(root.limit.noteCount).arg(root.maxInputs)
    }

    RowLayout {
        Layout.fillWidth: true
        visible: root.limited || d.combining
        spacing: Theme.spacing.small
        LogosButton {
            objectName: "noteLimitCombine"
            text: d.combining ? qsTr("Combining…") : qsTr("Combine notes")
            enabled: root.ready && !d.combining
            onClicked: root.combineRequested()
        }
        LogosText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            font.pixelSize: Theme.typography.secondaryText
            color: Theme.palette.textTertiary
            text: qsTr("Merges the %1 largest notes into one, sent to this same account.").arg(root.maxInputs)
        }
    }

    LogosText {
        objectName: "noteLimitMessage"
        Layout.fillWidth: true
        visible: d.message.length > 0
        wrapMode: Text.WordWrap
        font.pixelSize: Theme.typography.secondaryText
        color: Theme.palette.textSecondary
        text: d.message
    }
}
