import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "powDefaults.js" as PowDefaults

// The whole first-run flow, self-contained.
Item {
    id: root

    // --- Inputs ---

    property var backend: null
    property bool newNode: false
    // A usable config already exists, so setup can be abandoned.
    property bool canExit: false

    // --- Outputs ---

    signal finished(bool startNode)
    signal exitRequested()
    signal keystoreSaved(string path)

    function begin() {
        d.previousUserConfig = root.backend ? root.backend.userConfig : ""
        d.previousUseGenerated = !!root.backend && root.backend.useGeneratedConfig
        d.switched = false
        onboardingView.reset()
        d.setupError = ""
        d.setupBusy = false
        if (root.backend && root.backend.userConfig.length > 0) {
            d.loadPowAccounts(root.backend.userConfig)
            d.loadKeystoreKeys(root.backend.userConfig)
        }
    }

    QtObject {
        id: d

        property bool setupBusy: false
        property string setupBusyMessage: ""
        property string setupError: ""
        property string powConfigPath: ""
        // Bumped per keystore listing, so a late reply for an earlier config is dropped.
        property int keysRequest: 0

        // What was selected before this run of the wizard, and whether it has
        // been replaced yet. Only meaningful while creating a new node.
        property string previousUserConfig: ""
        property bool previousUseGenerated: false
        property bool switched: false

        function restorePrevious() {
            if (!root.backend || !d.switched)
                return
            root.backend.userConfig = d.previousUserConfig
            root.backend.useGeneratedConfig = d.previousUseGenerated
            d.switched = false
        }

        function loadPowAccounts(configPath) {
            d.powConfigPath = configPath || ""
            onboardingView.powAccounts = []
            if (!root.backend || d.powConfigPath === "")
                return
            logos.watch(root.backend.getPowConfig(d.powConfigPath),
                        function(result) {}, function(error) {})
            logos.watch(
                root.backend.getConfigWalletKeys(d.powConfigPath),
                function(result) {
                    onboardingView.powAccounts = result.success ? (result.value || []) : []
                },
                function(error) { onboardingView.powAccounts = [] })
        }

        // `done` runs once the list is in, or failed to load.
        function loadKeystoreKeys(configPath, done) {
            const request = ++d.keysRequest
            const settle = function(keys) {
                if (request !== d.keysRequest)
                    return
                onboardingView.keystoreKeys = keys
                onboardingView.keystoreKeysLoading = false
                if (done)
                    done()
            }
            onboardingView.keystoreKeys = []
            if (!root.backend || !configPath || configPath.length === 0) {
                settle([])
                return
            }
            onboardingView.keystoreKeysLoading = true
            logos.watch(
                root.backend.getKeystoreKeys(configPath),
                function(result) { settle(result.success ? (result.value || []) : []) },
                function(error) { settle([]) })
        }

        function generateConfig(outputPath, initialPeers, netPort, blendPort, httpAddr,
                                externalAddress, noPublicIpCheck, deploymentMode,
                                deploymentConfigPath, newNode, quickStart) {
            if (!root.backend)
                return
            d.setupBusy = true
            d.setupBusyMessage = quickStart ? qsTr("Setting up your node…")
                                            : qsTr("Generating…")
            d.setupError = ""
            logos.watch(
                root.backend.generateConfig(outputPath, initialPeers, netPort, blendPort,
                                            httpAddr, externalAddress, noPublicIpCheck,
                                            deploymentMode, deploymentConfigPath, newNode),
                function(result) {
                    if (!result.success) {
                        d.setupBusy = false
                        d.setupBusyMessage = ""
                        d.setupError = result.error
                        return
                    }

                    const resolved = (result.value !== undefined && result.value !== "")
                        ? result.value
                        : (outputPath !== "" ? outputPath
                                             : root.backend.generatedUserConfigPath)
                    d.switched = root.newNode
                    root.backend.userConfig = resolved
                    root.backend.deploymentConfig =
                        (deploymentMode === 1 && deploymentConfigPath !== "")
                            ? deploymentConfigPath : ""
                    root.backend.useGeneratedConfig = true
                    d.loadPowAccounts(resolved)

                    if (quickStart) {
                        d.writeQuickStartPow(resolved)
                        return
                    }
                    // Still busy until the keys are listed: the keys step must
                    // not open on an empty list.
                    d.loadKeystoreKeys(resolved, function() {
                        d.setupBusy = false
                        d.setupBusyMessage = ""
                        onboardingView.configGenerated()
                    })
                },
                function(error) {
                    d.setupBusy = false
                    d.setupBusyMessage = ""
                    d.setupError = error
                })
        }

        // Quick start never shows the PoW form, so without this the node would
        // mine with its own defaults. Still busy from generateConfig, so the
        // user sees one "Setting up your node…" from click to start.
        function writeQuickStartPow(configPath) {
            logos.watch(
                root.backend.powConfigure(configPath, PowDefaults.configJson()),
                function(result) {
                    d.setupBusy = false
                    d.setupBusyMessage = ""
                    if (result.success)
                        root.finished(true)
                    else
                        d.setupError = result.error
                },
                function(error) {
                    d.setupBusy = false
                    d.setupBusyMessage = ""
                    d.setupError = error
                })
        }

        function savePowConfig(configJson) {
            if (!root.backend)
                return
            d.setupBusy = true
            d.setupBusyMessage = qsTr("Saving…")
            d.setupError = ""
            logos.watch(
                root.backend.powConfigure(d.powConfigPath, configJson),
                function(result) {
                    d.setupBusy = false
                    d.setupBusyMessage = ""
                    if (result.success)
                        onboardingView.powConfigured()
                    else
                        d.setupError = result.error
                },
                function(error) {
                    d.setupBusy = false
                    d.setupBusyMessage = ""
                    d.setupError = error
                })
        }
    }

    OnboardingView {
        id: onboardingView
        objectName: "onboardingView"
        anchors.fill: parent

        userConfigPath: (root.backend && root.backend.userConfig) ? String(root.backend.userConfig) : ""
        powSection: (root.backend && root.backend.configPowSection) ? root.backend.configPowSection : ({})
        deploymentConfigPath: (root.backend && root.backend.deploymentConfig) ? String(root.backend.deploymentConfig) : ""
        nodeKeystorePath: (root.backend && root.backend.nodeKeystorePath) ? String(root.backend.nodeKeystorePath) : ""
        keysBackedUp: Boolean(root.backend && root.backend.keysBackedUp)
        bootstrapPeers: (root.backend && root.backend.bootstrapPeers) ? root.backend.bootstrapPeers : []
        newNode: root.newNode
        configExists: Boolean(root.backend && root.backend.useGeneratedConfig
                              && root.backend.userConfig && root.backend.userConfig.length > 0)
        canExit: root.canExit
        busy: d.setupBusy
        busyMessage: d.setupBusyMessage
        errorMessage: d.setupError

        onGenerateRequested: function(outputPath, initialPeers, netPort, blendPort, httpAddr,
                                      externalAddress, noPublicIpCheck, deploymentMode,
                                      deploymentConfigPath, newNode) {
            d.generateConfig(outputPath, initialPeers, netPort, blendPort, httpAddr,
                             externalAddress, noPublicIpCheck, deploymentMode,
                             deploymentConfigPath, newNode,
                             onboardingView.atWelcomeScreen)
        }

        onUserConfigPathSelected: function(path) {
            if (!root.backend) return
            root.backend.userConfig = path
            root.backend.useGeneratedConfig = false
            d.powConfigPath = path
            d.loadKeystoreKeys(path)
        }

        onDeploymentConfigPathSelected: function(path) {
            if (root.backend) root.backend.deploymentConfig = path
        }

        onPowConfigureRequested: function(configJson) { d.savePowConfig(configJson) }

        onBackupKeystoreRequested: function(destinationPath) {
            if (!root.backend) return
            d.setupError = ""
            logos.watch(
                root.backend.backupKeystore(destinationPath),
                function(result) {
                    if (result.success)
                        root.keystoreSaved(result.value)
                    else
                        d.setupError = result.error
                },
                function(error) { d.setupError = error })
        }

        onExitRequested: {
            d.restorePrevious()
            root.exitRequested()
        }

        onFinished: function(startNode) {
            d.switched = false
            root.finished(startNode)
        }
    }
}
