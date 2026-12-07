import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls
import Logos.Layouts

// Wallet section: Accounts, Transfer, Channel Deposit, Pending Spends ([G472]/[G763]),
// and Keys ([G473]). Beside a list from tablet width up; on a phone the list is
// the page and a section opens under a "‹ Wallet" row.
LogosSections {
    id: root

    property var accountsModel: null
    property var pendingSpendsModel: null
    property var accountRows: []
    property var accountBalances: ({})
    property bool nodeRunning: false
    property bool canSpend: true
    property bool canManageKeys: true
    property bool remoteMode: false
    // Why the node cannot answer, or empty when it can.
    property string nodeOffReason: ""
    // A LogosNotice.Severity for the banner above.
    property int nodeOffSeverity: LogosNotice.Info
    // The LEZ channel a deposit can be pre-filled with, or empty when this
    // build carries none.
    property string lezChannelId: ""

    // ---- Requests out (the host orchestrates these) ----
    signal refreshAccountsRequested()
    signal transferRequested(string fromKeyHex, string toKeyHex, string amount)
    signal getNotesRequested(string addressHex, string optionalTipHex)
    signal submitRequested(string channelIdHex, var inputNoteIdHexes,
                           string metadataBase58, string changePublicKeyHex,
                           var fundingPublicKeyHexes, string maxTxFee,
                           string optionalTipHex)
    signal pollSpendStatusRequested(string requestIdHex)
    signal generateKeyRequested(string title, string keyType)
    signal addPlacedKeyRequested(string title, string keyType)
    signal copyToClipboard(string text)

    // ---- Results back in ----
    function setTransferHash(hash) { transferView.setTransferHash(hash) }
    function setTransferError(message) { transferView.setTransferError(message) }
    function setNotes(address, value) { channelDepositView.setNotes(address, value) }
    function setNotesError(address, message) {
        channelDepositView.setNotesError(address, message)
    }
    function setSubmitResult(success, value) {
        channelDepositView.setSubmitResult(success, value)
    }
    function setSpendPollResult(message, isError) {
        pendingSpendsView.statusIsError = Boolean(isError)
        pendingSpendsView.statusMessage = String(message || "")
    }
    function setKeyResult(title, pubKeyHex, applies) {
        keysView.setKeyResult(title, pubKeyHex, applies)
    }
    function setKeyError(message) {
        keysView.setKeyError(message)
    }
    function openPendingSpends() {
        root.currentIndex = 3
    }

    // The tab already names the page; the title only labels the phone's back row.
    title: root.twoPane ? "" : qsTr("Wallet")
    sections: [
        { title: qsTr("Accounts") },
        { title: qsTr("Transfer") },
        { title: qsTr("Channel Deposit") },
        { title: qsTr("Pending Spends") },
        { title: qsTr("Keys") }
    ]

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
            nodeRunning: root.nodeRunning && root.canSpend && !root.remoteMode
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
            nodeRunning: root.nodeRunning && root.canSpend && !root.remoteMode
            lezChannelId: root.lezChannelId
            onGetNotesRequested: (addressHex, optionalTipHex) =>
                root.getNotesRequested(addressHex, optionalTipHex)
            onSubmitRequested: (channelIdHex, inputNoteIdHexes, metadataBase58,
                                changePublicKeyHex, fundingPublicKeyHexes,
                                maxTxFee, optionalTipHex) =>
                root.submitRequested(channelIdHex, inputNoteIdHexes, metadataBase58,
                                     changePublicKeyHex, fundingPublicKeyHexes,
                                     maxTxFee, optionalTipHex)
            onCopyToClipboard: (text) => root.copyToClipboard(text)
        }

        PendingSpendsView {
            id: pendingSpendsView
            objectName: "pendingSpendsView"
            nodeOffSeverity: root.nodeOffSeverity
            nodeOffReason: root.nodeOffReason
            pendingSpendsModel: root.pendingSpendsModel
            onPollSpendStatusRequested: (reqId) => root.pollSpendStatusRequested(reqId)
        }

        KeysView {
            id: keysView
            objectName: "keysView"
            nodeOffSeverity: root.nodeOffSeverity
            nodeOffReason: root.nodeOffReason
            canManageKeys: root.canManageKeys
            remoteMode: root.remoteMode
            onGenerateKeyRequested: (title, keyType) => root.generateKeyRequested(title, keyType)
            onAddPlacedKeyRequested: (title, keyType) => root.addPlacedKeyRequested(title, keyType)
        }
    }
}
