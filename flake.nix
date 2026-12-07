{
  description = "logos-blockchain-ui v2 — Sandboxed Qt-free C++20 blockchain_ui_backend + QML UI (.lgx v1) for Logos Basecamp";

  inputs = {
    logos-sdk-common.url = "github:logos-co/logos-sdk-common/e701e580de3b497ed4d1d22a11bc7292c000124c";
    logos-sdk-cpp = {
      url = "github:logos-co/logos-sdk-cpp/25e33c3eb0cb4cb97b3d798373dee7a791fa68ff";
      inputs.logos-sdk-common.follows = "logos-sdk-common";
    };
    logos-core-nim = {
      url = "github:logos-co/logos-core-nim/d8f754ccd553f42e6cd0d87668da932daf3e7cbb";
      inputs.logos-sdk-common.follows = "logos-sdk-common";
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
      url = "github:logos-co/logos-module-builder/logos-core-nim";
      inputs.logos-sdk-cpp.follows = "logos-sdk-cpp";
      inputs.logos-sdk-common.follows = "logos-sdk-common";
      inputs.logos-core-nim.follows = "logos-core-nim";
      inputs.logos-view-module-v2.follows = "logos-view-module";
      inputs.logos-view-module-runtime-v2.follows = "logos-view-module-runtime";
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

          metricsSourceCddl = "${logos-sdk-common}/logos_sdk_common/contracts/lcn_metrics_source.cddl";
          lcnUiModelCddl = "${logos-view-module}/contracts/lcn_ui_model.cddl";

          # Frozen `blockchain_module` v3 client headers + embedded `logos.schema_response` CBOR
          # (asserts frozen root `fb776fef9a6b27cf6ecc646dbf7af82dd243321908bac4394c3a92adc5be6fc2`).
          clientHeaders = pkgs.runCommand "blockchain-ui-client-headers"
            {
              nativeBuildInputs = [
                lcnCommon
                logosSdkCpp
                pkgs.python3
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

              python3 - "$out/blockchain_module_types.h" "LOGOS_DOCUMENT_blockchain_ROOT" "$out/blockchain_module.root" <<'PY'
              import re, sys
              text = open(sys.argv[1]).read()
              prefix = sys.argv[2]
              words = [re.search(rf"#define {prefix}_{i} 0x([0-9a-fA-F]+)ULL", text).group(1).zfill(16) for i in range(4)]
              root = "".join(words).lower()
              open(sys.argv[3], "w").write(root)
              expected = "fb776fef9a6b27cf6ecc646dbf7af82dd243321908bac4394c3a92adc5be6fc2"
              assert root == expected, f"blockchain_module v3 root mismatch: {root} != {expected}"
              PY

              python3 ${./tools/embed_schema_cbor.py} \
                ${./contracts/external/blockchain_module.cddl} \
                $out/blockchain_module_schema.hpp \
                --namespace blockchain_ui_schemas \
                --symbol kBlockchainModuleSchemaCbor \
                --guard LOGOS_BLOCKCHAIN_UI_BLOCKCHAIN_MODULE_SCHEMA_HPP \
                --interface lcn.metrics_source:3ada1c27f23d15cce47a06364185cf528b5131f94025a5ba4e66434b4b381cd3:${metricsSourceCddl}

              test -s $out/blockchain_module_client.hpp
              test -s $out/blockchain_module_schema.hpp
            '';

          # Canonical signed `.lgx` v1 package built via `mkLogosUiLgxPackage`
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
              echo "blockchain_module.root: $(cat ${clientHeaders}/blockchain_module.root)"
              cat "${blockchainUiLgx}/verify-report.txt"
              echo "---"
              cat "${blockchainUiLgx}/conform-report.txt"
              echo "PASSED blockchain-ui-lgx-verify-check"
            } | tee "$out/report.txt"
          '';
        in
        {
          packages = {
            logos-blockchain-ui = blockchainUiLgx;
            default = blockchainUiLgx;
            inherit clientHeaders contractRoot;
          };
          checks = {
            lgx-verify = lgxVerifyCheck;
            lcn-conform = blockchainUiLgx.backendModule.conformCheck;
            unit-and-contract-tests = unitAndContractTests;
            default = pkgs.runCommand "logos-blockchain-ui-all-checks" { } ''
              mkdir -p $out
              cat "${lgxVerifyCheck}/report.txt" > "$out/report.txt"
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
