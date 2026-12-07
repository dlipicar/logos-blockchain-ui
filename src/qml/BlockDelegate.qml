import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls
import Logos.Icons

// One row of the blocks table (BlockModel / blockchain_ui_backend blocks CborListSource),
// expandable in place.
//   Collapsed: timestamp/id · slot · consensus/finality badge · tx count
//   Expanded:  header hashes, proof-of-leadership group, transactions list
// Column widths are supplied by BlocksView so cells line up with its header.
Rectangle {
    id: del

    signal copyToClipboard(string text)

    // Filtered out by a search: collapse to nothing rather than unload, so the
    // row comes straight back when the filter clears.
    property bool collapsed: false
    // Opened by a search that matched this row, on top of the user's own toggle.
    property bool forceExpanded: false

    // Column geometry, set by BlocksView so the row lines up with its header.
    property int timestampWidth: 180
    property int consensusWidth: 200
    property int txsWidth: 180
    property int chevronWidth: 42
    property int rowPadding: 12
    // Consensus and TXs in the collapsed row; off in a narrow table, which
    // hides their columns too.
    property bool showSummaryExtras: true

    QtObject {
        id: d

        // Expansion state. A search match opens the row without disturbing what
        // the user had toggled, so clearing the search puts it back as it was.
        property bool userExpanded: false
        readonly property bool expanded: userExpanded || del.forceExpanded
        property bool proofExpanded: false

        readonly property int summaryHeight: 44

        readonly property bool hasLegacyRoles: model && model.parsed !== undefined
        readonly property bool isUnparsed:
            hasLegacyRoles ? (model.parsed === false) : Boolean(model && model.unmapped === true)

        readonly property string slotText:
            (model && model.slot !== undefined && model.slot !== null) ? String(model.slot) : ""

        readonly property string headerIdText:
            (model && model.headerIdHex !== undefined && model.headerIdHex !== null)
            ? String(model.headerIdHex) : ""

        readonly property string parentBlockText: {
            if (model && model.parentBlock !== undefined && model.parentBlock !== null && String(model.parentBlock).length > 0)
                return String(model.parentBlock)
            if (model && model.parentIdHex !== undefined && model.parentIdHex !== null)
                return String(model.parentIdHex)
            return ""
        }

        readonly property string blockRootText:
            (model && model.blockRoot !== undefined && model.blockRoot !== null) ? String(model.blockRoot) : ""

        readonly property string signatureText:
            (model && model.signature !== undefined && model.signature !== null) ? String(model.signature) : ""

        readonly property string leaderKeyText: {
            if (model && model.leaderKey !== undefined && model.leaderKey !== null && String(model.leaderKey).length > 0)
                return String(model.leaderKey)
            if (model && model.leaderKeyHex !== undefined && model.leaderKeyHex !== null)
                return String(model.leaderKeyHex)
            return ""
        }

        readonly property string entropyText:
            (model && model.entropy !== undefined && model.entropy !== null) ? String(model.entropy) : ""
        readonly property string proofText:
            (model && model.proof !== undefined && model.proof !== null) ? String(model.proof) : ""
        readonly property string voucherCmText:
            (model && model.voucherCm !== undefined && model.voucherCm !== null) ? String(model.voucherCm) : ""

        readonly property string timestampText: {
            if (model && model.timestamp !== undefined && model.timestamp !== null && String(model.timestamp).length > 0)
                return String(model.timestamp)
            if (headerIdText.length > 14)
                return headerIdText.substring(0, 6) + "…" + headerIdText.substring(headerIdText.length - 4)
            if (headerIdText.length > 0)
                return headerIdText
            return isUnparsed ? qsTr("Unmapped") : qsTr("Range block")
        }

        readonly property string versionBadgeText: {
            if (model && model.version !== undefined && model.version !== null && String(model.version).length > 0)
                return String(model.version)
            if (model && model.isLib !== undefined)
                return model.isLib ? qsTr("LIB") : qsTr("Tip")
            return ""
        }

        readonly property int txCountValue: {
            if (model && model.txCount !== undefined && model.txCount !== null)
                return Number(model.txCount)
            if (model && model.txTotal !== undefined && model.txTotal !== null)
                return Number(model.txTotal)
            return 0
        }

        readonly property var transactionsList:
            (model && model.transactions !== undefined && model.transactions !== null)
            ? model.transactions : []

        readonly property string rawJsonText:
            (model && model.rawJson !== undefined && model.rawJson !== null) ? String(model.rawJson) : ""
    }

    width: ListView.view ? ListView.view.width : implicitWidth
    implicitHeight: col.implicitHeight
    visible: !del.collapsed
    height: del.collapsed ? 0 : implicitHeight
    clip: del.collapsed

    color: rowHover.hovered ? Theme.palette.backgroundMuted : "transparent"

    HoverHandler { id: rowHover }

    // Row separator
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: Theme.palette.borderTertiaryMuted
    }

    ColumnLayout {
        id: col
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: 0

        // ---- Summary row (always visible, toggles expansion) ----
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: d.summaryHeight

            TapHandler { onTapped: d.userExpanded = !d.expanded }

            RowLayout {
                anchors.fill: parent
                spacing: 0

                // Timestamp / Header ID preview
                Item {
                    Layout.preferredWidth: del.timestampWidth
                    Layout.fillHeight: true

                    LogosText {
                        anchors.left: parent.left
                        anchors.leftMargin: del.rowPadding
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        text: d.timestampText
                        color: Theme.palette.textSecondary
                        font.pixelSize: Theme.typography.secondaryText
                        font.weight: Theme.typography.weightRegular
                        font.family: (model && model.timestamp) ? Theme.typography.publicSans : Theme.typography.mono
                        elide: Text.ElideRight
                    }
                }

                // Block — the row's anchor: same size, bold.
                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    LogosText {
                        anchors.left: parent.left
                        anchors.leftMargin: del.rowPadding
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        text: d.slotText.length > 0
                              ? qsTr("Slot %1").arg(d.slotText)
                              : (d.isUnparsed ? qsTr("Unparsed block") : qsTr("Slot ?"))
                        color: d.isUnparsed ? Theme.palette.warning
                                            : Theme.palette.textSecondary
                        font.pixelSize: Theme.typography.secondaryText
                        font.weight: Theme.typography.weightBold
                        elide: Text.ElideRight
                    }
                }

                // Consensus / Finality badge
                Item {
                    Layout.preferredWidth: del.consensusWidth
                    Layout.fillHeight: true
                    visible: del.showSummaryExtras

                    LogosBadge {
                        anchors.left: parent.left
                        anchors.leftMargin: del.rowPadding
                        anchors.verticalCenter: parent.verticalCenter
                        visible: !d.isUnparsed && d.versionBadgeText.length > 0
                        text: d.versionBadgeText
                        radius: Theme.spacing.radiusMedium
                        backgroundColor: Theme.palette.backgroundButton
                        borderColor: (model && model.isLib) ? Theme.palette.success : Theme.palette.borderHairline
                        labelItem.color: (model && model.isLib) ? Theme.palette.success : Theme.palette.text
                        labelItem.font.pixelSize: Theme.typography.secondaryText
                    }
                }

                // TXs
                Item {
                    Layout.preferredWidth: del.txsWidth
                    Layout.fillHeight: true
                    visible: del.showSummaryExtras

                    LogosText {
                        anchors.left: parent.left
                        anchors.leftMargin: del.rowPadding
                        anchors.verticalCenter: parent.verticalCenter
                        text: d.isUnparsed ? "" : String(d.txCountValue)
                        color: Theme.palette.textSecondary
                        font.pixelSize: Theme.typography.secondaryText
                        font.weight: Theme.typography.weightRegular
                    }
                }

                // Expand arrow
                Item {
                    Layout.preferredWidth: del.chevronWidth
                    Layout.fillHeight: true

                    Image {
                        anchors.centerIn: parent
                        width: 24
                        height: 12
                        source: LogosIcons.triangleDown
                        sourceSize.width: 48
                        sourceSize.height: 24
                        fillMode: Image.PreserveAspectFit
                        opacity: 0.55
                        rotation: d.expanded ? 180 : 0

                        Behavior on rotation {
                            NumberAnimation { duration: 120 }
                        }
                    }
                }
            }
        }

        // ---- Expanded details ----
        ColumnLayout {
            Layout.fillWidth: true
            Layout.leftMargin: del.rowPadding
            Layout.rightMargin: del.rowPadding
            Layout.bottomMargin: d.expanded ? Theme.spacing.large : 0
            visible: d.expanded
            spacing: Theme.spacing.small

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                color: Theme.palette.borderSecondary
            }

            // Parsed: structured header
            HashRow {
                label: qsTr("Header id"); value: d.headerIdText; visible: !d.isUnparsed && d.headerIdText.length > 0
                onCopyRequested: (t) => del.copyToClipboard(t)
            }
            HashRow {
                label: qsTr("Parent block"); value: d.parentBlockText; visible: !d.isUnparsed && d.parentBlockText.length > 0
                onCopyRequested: (t) => del.copyToClipboard(t)
            }
            HashRow {
                label: qsTr("Body root"); value: d.blockRootText; visible: !d.isUnparsed && d.blockRootText.length > 0
                onCopyRequested: (t) => del.copyToClipboard(t)
            }
            HashRow {
                label: qsTr("Signature"); value: d.signatureText; visible: !d.isUnparsed && d.signatureText.length > 0
                onCopyRequested: (t) => del.copyToClipboard(t)
            }

            // Proof of leadership (collapsible sub-group)
            RowLayout {
                Layout.fillWidth: true
                visible: !d.isUnparsed && (d.leaderKeyText.length > 0 || d.proofText.length > 0)
                spacing: Theme.spacing.small
                LogosText {
                    text: (d.proofExpanded ? "▾ " : "▸ ") + qsTr("Proof of leadership")
                    font.pixelSize: Theme.typography.secondaryText
                    font.weight: Theme.typography.weightBold
                }
                Item { Layout.fillWidth: true }
                TapHandler { onTapped: d.proofExpanded = !d.proofExpanded }
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacing.medium
                visible: !d.isUnparsed && d.proofExpanded
                spacing: Theme.spacing.small
                HashRow { label: qsTr("Leader key"); value: d.leaderKeyText; visible: d.leaderKeyText.length > 0; onCopyRequested: (t) => del.copyToClipboard(t) }
                HashRow { label: qsTr("Entropy");    value: d.entropyText;   visible: d.entropyText.length > 0;   onCopyRequested: (t) => del.copyToClipboard(t) }
                HashRow { label: qsTr("Proof");      value: d.proofText;     visible: d.proofText.length > 0;     onCopyRequested: (t) => del.copyToClipboard(t) }
                HashRow { label: qsTr("Voucher cm"); value: d.voucherCmText; visible: d.voucherCmText.length > 0; onCopyRequested: (t) => del.copyToClipboard(t) }
            }

            // Transactions
            LogosText {
                visible: !d.isUnparsed
                text: qsTr("Transactions (%1)").arg(d.txCountValue)
                font.pixelSize: Theme.typography.secondaryText
                font.weight: Theme.typography.weightBold
            }
            ColumnLayout {
                Layout.fillWidth: true
                visible: !d.isUnparsed
                spacing: Theme.spacing.small

                Repeater {
                    model: d.expanded ? d.transactionsList : []
                    delegate: TransactionDelegate {
                        required property int index
                        required property string modelData
                        Layout.fillWidth: true
                        idx: index
                        json: modelData
                        onCopyToClipboard: (t) => del.copyToClipboard(t)
                    }
                }

                LogosText {
                    visible: d.txCountValue === 0
                    text: qsTr("No transactions in this block.")
                    color: Theme.palette.textSecondary
                    font.pixelSize: Theme.typography.secondaryText
                }

                LogosText {
                    visible: d.txCountValue > 0 && d.transactionsList.length === 0
                    text: qsTr("Search this block's Header id in Explorer to inspect full details and events.")
                    color: Theme.palette.textSecondary
                    font.pixelSize: Theme.typography.secondaryText
                    wrapMode: Text.WordWrap
                }
            }

            // Unparsed / unmapped fallback
            RowLayout {
                Layout.fillWidth: true
                visible: d.isUnparsed && d.rawJsonText.length > 0
                spacing: Theme.spacing.small
                LogosText {
                    text: qsTr("Raw payload")
                    font.pixelSize: Theme.typography.secondaryText
                    font.weight: Theme.typography.weightBold
                }
                Item { Layout.fillWidth: true }
                LogosCopyButton { value: d.rawJsonText }
            }
            JsonBlock {
                Layout.fillWidth: true
                visible: d.isUnparsed && d.rawJsonText.length > 0
                json: d.rawJsonText
            }
            LogosText {
                Layout.fillWidth: true
                visible: d.isUnparsed && d.rawJsonText.length === 0
                text: qsTr("This slot's block header is unmapped in the compact range response.")
                color: Theme.palette.textSecondary
                font.pixelSize: Theme.typography.secondaryText
                wrapMode: Text.WordWrap
            }
        }
    }
}
