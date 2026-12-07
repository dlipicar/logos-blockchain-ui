import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls
import Logos.Layouts

import "../controls"

// Wallet section: Accounts, Transfer and Channel Deposit. Beside a list from
// tablet width up; on a phone the list is the page and a section opens under
// a "‹ Wallet" row.
LogosSections {
    id: root

    property var accountsModel: null
    property var accountRows: []
    property var accountBalances: ({})
    property bool nodeRunning: false
    // Why the node cannot answer, or empty when it can. Passed down rather
    // than re-derived: "start the node" is wrong advice for a node that is
    // already running and merely catching up.
    property string nodeOffReason: ""
    // A LogosNotice.Severity for the banner above.
    property int nodeOffSeverity: LogosNotice.Info
    // The LEZ channel a deposit can be pre-filled with, or empty when this
    // build carries none.
    property string lezChannelId: ""

    // ---- Requests out (the host orchestrates these) ----
    signal refreshAccountsRequested()
    signal transferRequested(string fromKeyHex, string toKeyHex, string amount)
    signal submitRequested(string channelIdHex, string fundingKeyHex,
                           string holderKeyHex, string amount,
                           string metadataBase58, string optionalTipHex)
    signal copyToClipboard(string text)

    // ---- Results back in ----
    function setTransferResult(hash, recipientNoteNonce) {
        transferView.setTransferResult(hash, recipientNoteNonce)
    }
    function setTransferError(message) { transferView.setTransferError(message) }
    function setSubmitResult(success, value) {
        channelDepositView.setSubmitResult(success, value)
    }

    // The tab already names the page; the title only labels the phone's back row.
    title: root.twoPane ? "" : qsTr("Wallet")
    sections: [
        { title: qsTr("Accounts") },
        { title: qsTr("Transfer") },
        { title: qsTr("Channel Deposit") }
    ]

    // The section card adds no padding; a page keeps the page margin, as
    // the design system's own section pages do.
    StackLayout {
        id: walletStack
        anchors.fill: parent
        anchors.margins: Theme.pageMargin(parent.width)
        currentIndex: root.currentIndex

        AccountsView {
            id: accountsView
            nodeOffSeverity: root.nodeOffSeverity
            nodeOffReason: root.nodeOffReason
            accountsModel: root.accountsModel
            onRefreshAccountsRequested: root.refreshAccountsRequested()
            onCopyToClipboard: (text) => root.copyToClipboard(text)
        }

        TransferView {
            id: transferView
            objectName: "transferView"
            nodeOffSeverity: root.nodeOffSeverity
            nodeRunning: root.nodeRunning
            nodeOffReason: root.nodeOffReason
            accountRows: root.accountRows
            accountBalances: root.accountBalances
            onTransferRequested: (fromKeyHex, toKeyHex, amount) =>
                root.transferRequested(fromKeyHex, toKeyHex, amount)
            onCopyToClipboard: (text) => root.copyToClipboard(text)
        }

        ChannelDepositView {
            id: channelDepositView
            objectName: "channelDepositView"
            nodeOffSeverity: root.nodeOffSeverity
            nodeOffReason: root.nodeOffReason
            accountRows: root.accountRows
            accountBalances: root.accountBalances
            nodeRunning: root.nodeRunning
            lezChannelId: root.lezChannelId
            onSubmitRequested: (channelIdHex, fundingKeyHex, holderKeyHex, amount,
                                metadataBase58, optionalTipHex) =>
                root.submitRequested(channelIdHex, fundingKeyHex, holderKeyHex, amount,
                                     metadataBase58, optionalTipHex)
            onCopyToClipboard: (text) => root.copyToClipboard(text)
        }
    }
}
