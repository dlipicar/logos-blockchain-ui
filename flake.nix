{
  description = "logos-blockchain-ui v2 — Sandboxed Qt-free C++20 blockchain_ui_backend + QML UI (.lgx v1) for Logos Basecamp";

  inputs = {
    # logos-sdk-cpp master 7b55e84: generated clients carry their contract root and schema response
    # (`route_request()`, since 30b904e), request keys are 128 random bits (G339), and the route lease
    # (`RouteLease`, on logos-sdk-common 3686c61: docs/ROUTE-LEASE.md) keeps the route. logos-sdk-common
    # is the one it pins.
    logos-sdk-cpp.url = "github:logos-co/logos-sdk-cpp/7b55e8460867f928dcba8763bdfc63502c25f1cc";
    logos-sdk-common.follows = "logos-sdk-cpp/logos-sdk-common";
    # No `inputs.logos-sdk-common.follows` on core: core's nimble-deps guard holds logos-sdk-common at its
    # nimble.lock (v0.1.11, e701e580), so core keeps the one its own flake.lock holds (e701e580) while the
    # SDK and the clients take 3686c61 through logos-sdk-cpp (e701e580..3686c61: README,
    # docs/ROUTE-LEASE.md, lcn_conform.nim and testing/* only). The follow comes back once core's lock
    # moves to a common at or after 3686c61 (after the core hold lifts).
    logos-core-nim = {
      url = "github:logos-co/logos-core-nim/d8f754ccd553f42e6cd0d87668da932daf3e7cbb";
    };
    logos-view-module = {
      url = "github:logos-co/logos-view-module/logos-core-nim";
      flake = false;
    };
    logos-view-module-runtime = {
      url = "github:logos-co/logos-view-module-runtime/logos-core-nim";
      flake = false;
    };
    logos-module-builder = {
      url = "github:logos-co/logos-module-builder/3675b41531c641433eb9d1bb4b40f22e900faccb";
      inputs.logos-sdk-cpp.follows = "logos-sdk-cpp";
      inputs.logos-sdk-common.follows = "logos-sdk-common";
      inputs.logos-core-nim.follows = "logos-core-nim";
      inputs.logos-view-module-v2.follows = "logos-view-module";
      inputs.logos-view-module-runtime-v2.follows = "logos-view-module-runtime";
    };
    # intents_module's contract and configuration, from its own repository (dlipicar fork,
    # logos-core-nim branch), used for Q-B2-3 / B2-C5 restart intent routing.
    intents-module = {
      url = "github:dlipicar/logos-intents-module/0859c57bafb6affcf38054052be7a8a54dc525bd";
      flake = false;
    };
    nixpkgs.follows = "logos-sdk-cpp/nixpkgs";
  };

  outputs =
    {
      self,
      nixpkgs,
      logos-sdk-common,
      logos-sdk-cpp,
      logos-core-nim,
      logos-view-module,
      logos-view-module-runtime,
      logos-module-builder,
      intents-module,
    }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "aarch64-darwin"
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: lib.genAttrs systems f;

      perSystem =
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
          ext = if isDarwin then "dylib" else "so";
          stdenv = if isDarwin then pkgs.llvmPackages_21.stdenv else pkgs.gcc15Stdenv;

          lcnCommon = logos-sdk-common.packages.${system}.lcn-common;
          logosSdkCpp = logos-sdk-cpp.packages.${system}.logos-sdk-cpp;
          mkLogosUiLgxPackage = logos-module-builder.lib.mkLogosUiLgxPackageFor system;
          mkLogosAppLgxPackage = logos-module-builder.lib.mkLogosAppLgxPackageFor system;

          metricsSourceCddl = "${logos-sdk-common}/logos_sdk_common/contracts/lcn_metrics_source.cddl";
          lcnUiModelCddl = "${logos-view-module}/contracts/lcn_ui_model.cddl";

          # `blockchain_module` v3 and `intents_module` client headers. Each generated client carries
          # its contract root, `logos.schema_response`, and method access roots (`route_request()`).
          clientHeaders = pkgs.runCommand "blockchain-ui-client-headers"
            {
              nativeBuildInputs = [
                lcnCommon
                logosSdkCpp
              ];
            }
            ''
              set -euo pipefail
              mkdir -p $out

              lcn-common describe \
                --interface:${metricsSourceCddl} \
                --out:$out \
                ${./contracts/external/blockchain_module.cddl}

              logos-cpp-gen render $out/blockchain_module.lcnbd --out:$out
              logos-cpp-gen client $out/blockchain_module.lcnbd --out:$out

              lcn-common describe \
                --out:$out \
                --configuration:${intents-module}/contracts/intents_config.cddl \
                --configuration-root:intents_config.config \
                ${intents-module}/contracts/intents_module.cddl

              logos-cpp-gen render $out/intents_module.lcnbd --out:$out
              logos-cpp-gen client $out/intents_module.lcnbd --out:$out

              test -s $out/blockchain_module_client.hpp
              test -s $out/intents_module_client.hpp
            '';

          # Legacy Stage 2 signed `.lgx` v1 package built via `mkLogosUiLgxPackage`
          # (kept intact until Phase 6 under `[D32]`).
          blockchainUiLgx = mkLogosUiLgxPackage {
            packageName = "logos-blockchain-ui";
            version = "0.5.0";
            src = ./.;
            moduleName = "blockchain_ui_backend";
            libName = "blockchain_ui_backend";
            contractFile = ./contracts/blockchain_ui_backend.cddl;
            supportFiles = [ lcnUiModelCddl ];
            qmlDir = ./src/qml;
            iconsDir = ./src/icons;
            appMeta = {
              display_name = "Blockchain";
              description = "Logos Blockchain UI for Logos Basecamp on logos-core-nim";
              category = "blockchain";
              main_qml = "Main.qml";
              icon = "blockchain.png";
              backend_module = "blockchain_ui_backend";
              intent_actions = [ ];
              min_basecamp_version = "2.0.0";
            };
            cmakeFlags = [
              "-DLOGOS_CLIENTS_DIR=${clientHeaders}"
            ];
            devSign = true;
            runConform = true;
          };

          # Phase 5 B2 (`qt-host.presentation.1`, [G1280], [G1281], [G1285]): Qt6-free multi-module
          # `.lgx` package containing `blockchain_ui_backend` + `blockchain_ui_view` with deterministic
          # format-1 stub, `logos-qml-check --view-dir`, mandatory `<view>/backend.{lcnbd,schema.cbor}`
          # [B2-C1], and `lcn-pkg verify`.
          blockchainAppLgx = mkLogosAppLgxPackage {
            packageName = "logos-blockchain-ui";
            version = "0.5.0";
            src = ./.;
            moduleName = "blockchain_ui_backend";
            libName = "blockchain_ui_backend";
            contractFile = ./contracts/blockchain_ui_backend.cddl;
            supportFiles = [ lcnUiModelCddl ];
            viewModuleName = "blockchain_ui_view";
            qmlDir = ./src/qml;
            iconsDir = ./src/icons;
            entry = "Main.qml";
            title = "Blockchain";
            icon = "blockchain.png";
            cmakeFlags = [
              "-DLOGOS_CLIENTS_DIR=${clientHeaders}"
            ];
            devSign = true;
            runConform = true;
          };

          contractRoot = pkgs.runCommand "blockchain-ui-backend-root" { nativeBuildInputs = [ pkgs.python3 ]; } ''
            mkdir -p $out
            python3 - "${blockchainUiLgx.generated}/blockchain_ui_backend_types.h" "LOGOS_DOCUMENT_blockchain_ui_ROOT" "$out/blockchain_ui_backend.root" <<'PY'
            import re, sys
            text = open(sys.argv[1]).read()
            prefix = sys.argv[2]
            words = [re.search(rf"#define {prefix}_{i} 0x([0-9a-fA-F]+)ULL", text).group(1).zfill(16) for i in range(4)]
            open(sys.argv[3], "w").write("".join(words).lower())
            PY
          '';

          # Comprehensive C++20 unit + C ABI contract test suite
          unitAndContractTests = stdenv.mkDerivation {
            name = "blockchain-ui-backend-tests";
            dontUnpack = true;
            buildPhase = ''
              set -eo pipefail
              c++ -std=c++20 -O2 -fvisibility=hidden -Wall -Wextra -Wpedantic -Werror -pthread \
                -I${./src} \
                -I${logosSdkCpp}/include \
                -I${logos-view-module}/include \
                -I${blockchainUiLgx.generated} \
                -I${clientHeaders} \
                -o test_blockchain_ui_backend \
                ${./tests/test_blockchain_ui_backend.cpp} \
                ${./src/pending_spend_store.cpp} \
                ${./src/blockchain_ui_engine.cpp} \
                ${lib.optionalString (!isDarwin) "-ldl"}
              ./test_blockchain_ui_backend "${blockchainUiLgx}/lib/libblockchain_ui_backend.${ext}" | tee report.txt
              grep -q 'BLOCKCHAIN_UI_BACKEND_TESTS_OK' report.txt
              # The client on the SDK's lease, against a Runtime Control whose routes end.
              c++ -std=c++20 -O2 -fvisibility=hidden -Wall -Wextra -Wpedantic -Werror -Wno-missing-field-initializers \
                -pthread \
                -I${./src} \
                -I${./tests} \
                -I${logosSdkCpp}/include \
                -I${logos-view-module}/include \
                -I${clientHeaders} \
                -o test_route_lease \
                ${./tests/test_route_lease.cpp} \
                ${./src/logos_blockchain_client.cpp}
              ./test_route_lease | tee -a report.txt
              grep -q 'BLOCKCHAIN_ROUTE_LEASE_TESTS_OK' report.txt
            '';
            installPhase = ''
              mkdir -p $out
              cp report.txt $out/
            '';
          };

          lgxVerifyCheck = pkgs.runCommand "blockchain-ui-lgx-verify-check" { } ''
            set -euo pipefail
            mkdir -p $out
            test -s "${blockchainUiLgx}/logos-blockchain-ui-0.5.0.lgx"
            test -s "${blockchainUiLgx}/verify-report.txt"
            test -s "${blockchainUiLgx}/conform-report.txt"
            test -s "${blockchainUiLgx}/qmltypes/blockchain_ui_backend.qmltypes"
            test -s "${blockchainUiLgx}/qmltypes/qmldir"
            grep -q 'package: logos-blockchain-ui 0.5.0' "${blockchainUiLgx}/verify-report.txt"
            grep -q 'module: blockchain_ui_backend' "${blockchainUiLgx}/verify-report.txt"
            grep -q 'name: "BlockchainUiBackendReplica"' "${blockchainUiLgx}/qmltypes/blockchain_ui_backend.qmltypes"
            grep -q 'name: "BlockchainUiBackendAccountsListModel"' "${blockchainUiLgx}/qmltypes/blockchain_ui_backend.qmltypes"
            grep -q 'name: "BlockchainUiBackendBlocksListModel"' "${blockchainUiLgx}/qmltypes/blockchain_ui_backend.qmltypes"
            grep -q 'name: "BlockchainUiBackendClaimsListModel"' "${blockchainUiLgx}/qmltypes/blockchain_ui_backend.qmltypes"
            grep -q 'name: "BlockchainUiBackendPendingSpendsListModel"' "${blockchainUiLgx}/qmltypes/blockchain_ui_backend.qmltypes"
            {
              echo "blockchain_ui_backend.root: $(cat ${contractRoot}/blockchain_ui_backend.root)"
              cat "${blockchainUiLgx}/verify-report.txt"
              echo "---"
              cat "${blockchainUiLgx}/conform-report.txt"
              echo "PASSED blockchain-ui-lgx-verify-check"
            } | tee "$out/report.txt"
          '';
          # Phase 5 B2 multi-module `.lgx` verification: signed `.lgx` (`lcn-pkg verify`),
          # `lcn-conform`, untouched format-1 stub digest, mandatory `<view>/backend.{lcnbd,schema.cbor}`
          # [B2-C1], sandbox cleanup (zero QtQuick.Dialogs/QtCore/FileDialog/Onboarding/restartModule),
          # zero `_sensitive`/password fields in `blockchain_ui_backend.cddl`, and `logos-qml-check --view-dir`.
          appLgxVerifyCheck = pkgs.runCommand "blockchain-ui-app-lgx-verify-check"
            {
              nativeBuildInputs = [
                blockchainAppLgx.lcnViewKit
                blockchainAppLgx.lcnViewStub
                pkgs.b3sum
              ];
            }
            ''
              set -euo pipefail
              mkdir -p $out
              test -s "${blockchainAppLgx}/logos-blockchain-ui-0.5.0.lgx"
              test -s "${blockchainAppLgx}/verify-report.txt"
              test -s "${blockchainAppLgx}/conform-report.txt"
              grep -q 'package: logos-blockchain-ui 0.5.0' "${blockchainAppLgx}/verify-report.txt"
              grep -q 'module: blockchain_ui_backend' "${blockchainAppLgx}/verify-report.txt"
              grep -q 'module: blockchain_ui_view' "${blockchainAppLgx}/verify-report.txt"
              ! grep -q '^\[FAIL\]' "${blockchainAppLgx}/conform-report.txt"

              vdir="$(find "${blockchainAppLgx}/staged/variants" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
              vid="$(basename "$vdir")"
              case "$vid" in
                linux-x86_64) stubPlat="linux-x86_64"; stubExt="so" ;;
                linux-aarch64) stubPlat="linux-aarch64"; stubExt="so" ;;
                darwin-aarch64) stubPlat="darwin-arm64"; stubExt="dylib" ;;
                *) echo "unexpected variant id: $vid" >&2; exit 1 ;;
              esac

              want="$(lcn-viewstub digest --format 1 --platform "$stubPlat" blockchain_ui_view)"
              got="$(b3sum --no-names "$vdir/lib/libblockchain_ui_view.view.$stubExt")"
              [ "$want" = "$got" ] || { echo "stub digest mismatch: $got != $want" >&2; exit 1; }

              cmp "$vdir/blockchain_ui_view/backend.lcnbd" "${blockchainAppLgx.generated}/blockchain_ui_backend.lcnbd"
              cmp "$vdir/blockchain_ui_view/backend.schema.cbor" "${blockchainAppLgx.generated}/blockchain_ui_backend.schema.cbor"
              test -f "$vdir/blockchain_ui_view/Main.qml"
              test -f "$vdir/blockchain_ui_view/blockchain.png"
              test -f "$vdir/blockchain_ui_view/view.cbor"

              # [G1285, B2-C5] Ensure forbidden legacy dialogs/onboarding/restartModule are gone.
              if find "$vdir/blockchain_ui_view" -maxdepth 2 -name 'Onboarding*' | grep -q .; then
                echo "FAIL: legacy Onboarding* files present in blockchain_ui_view" >&2
                exit 1
              fi
              if grep -rnE 'QtQuick\.Dialogs|QtCore|FileDialog|StandardPaths|restartModule|\blogos\.(module|model|watch|request|isViewModuleReady)' "$vdir/blockchain_ui_view"; then
                echo "FAIL: forbidden legacy import/type/call present in blockchain_ui_view" >&2
                exit 1
              fi

              # [O4 audit §3.1] Assert blockchain_ui_backend.cddl has zero password / _sensitive declarations.
              if sed 's/;.*//' ${./contracts/blockchain_ui_backend.cddl} | grep -qiE '_sensitive|password|passphrase'; then
                echo "FAIL: unexpected password/_sensitive declaration in blockchain_ui_backend.cddl" >&2
                exit 1
              fi

              logos-qml-check --view-dir "$vdir/blockchain_ui_view"

              {
                echo "blockchain_ui_view stub digest ($stubPlat): $got"
                cat "${blockchainAppLgx}/verify-report.txt"
                echo "---"
                cat "${blockchainAppLgx}/conform-report.txt"
                echo "PASSED blockchain-ui-app-lgx-verify-check"
              } | tee "$out/report.txt"
            '';
        in
        {
          packages = {
            logos-blockchain-ui = blockchainUiLgx;
            app-lgx = blockchainAppLgx;
            default = blockchainUiLgx;
            inherit clientHeaders contractRoot;
          };
          checks = {
            lgx-verify = lgxVerifyCheck;
            app-lgx-verify = appLgxVerifyCheck;
            lcn-conform = blockchainUiLgx.backendModule.conformCheck;
            unit-and-contract-tests = unitAndContractTests;
            default = pkgs.runCommand "logos-blockchain-ui-all-checks" { } ''
              mkdir -p $out
              cat "${lgxVerifyCheck}/report.txt" > "$out/report.txt"
              cat "${appLgxVerifyCheck}/report.txt" >> "$out/report.txt"
              cat "${unitAndContractTests}/report.txt" >> "$out/report.txt"
            '';
          };
        };

      bySystem = forAllSystems perSystem;
    in
    {
      packages = forAllSystems (s: bySystem.${s}.packages);
      checks = forAllSystems (s: bySystem.${s}.checks);
    };
}
