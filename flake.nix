{
  description = "Shōsai (書斎) — Ebook Reader";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      ...
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs {
          inherit system;
          config = {
            allowUnfree = true;
            android_sdk.accept_license = true;

            # The pinned bmake archive was removed upstream. Rewrite its URL
            # even in Darwin bootstrap fetchers, keeping the original hash and
            # cached outputs. Drop this when the nixpkgs pin no longer needs it.
            rewriteURL =
              url:
              if url == "https://www.crufty.net/ftp/pub/sjg/bmake-20251111.tar.gz" then
                "https://distfiles.alpinelinux.org/distfiles/v3.23/bmake-20251111.tar.gz"
              else
                url;
          };
        };
        inherit (pkgs) lib stdenv;

        androidSdk =
          (pkgs.androidenv.composeAndroidPackages {
            platformVersions = [
              "35"
              "36"
            ];
            buildToolsVersions = [
              "35.0.0"
              "36.0.0"
            ];
            includeCmake = true;
            cmakeVersions = [ "3.22.1" ];
            includeNDK = true;
            ndkVersion = "28.2.13676358";
          }).androidsdk;

        androidJdk = pkgs.jdk17;

        # The Dart VM in libflutter_linux_gtk.so dlopens native assets (SQLite,
        # PDFium) by bare name, so it needs its upstream RUNPATH `$ORIGIN` to
        # find them beside it in the bundle's lib/. The pinned nixpkgs patches
        # the engine artifacts with auto-patchelf, which drops `$ORIGIN`.
        # Backport nixpkgs 90cf442 (#574475); drop this once the pin includes it.
        flutter =
          if stdenv.isLinux then
            pkgs.flutter.override (prev: {
              callPackage =
                path: args:
                let
                  package = prev.callPackage path args;
                in
                if baseNameOf path == "prepare-artifacts.nix" then
                  package.overrideAttrs { autoPatchelfFlags = [ "--preserve-origin" ]; }
                else
                  package;
            })
          else
            pkgs.flutter;

        # CI builds and tests the host desktop only. The engine artifacts for
        # Android alone are 757 MiB on Linux.
        ciFlutter = flutter.override {
          supportedTargetFlutterPlatforms = [
            "universal"
          ]
          ++ lib.optional stdenv.isLinux "linux"
          ++ lib.optional stdenv.isDarwin "macos";
        };

        hostXcrun = pkgs.writeShellScriptBin "xcrun" ''
          exec /usr/bin/xcrun "$@"
        '';

        # Fetch the upstream archives without patching their library bytes:
        # app bundles must not acquire runtime references to the Nix store.
        pdfiumPins = builtins.fromJSON (
          builtins.readFile ./third_party/pdfium_dart/hook/pdfium_archives.json
        );
        pdfiumHostTarget =
          (if stdenv.isDarwin then "mac" else "linux")
          + "-"
          + (if stdenv.hostPlatform.isAarch64 then "arm64" else "x64");
        pdfiumArchivesFor =
          targets:
          pkgs.linkFarm "shosai-pdfium-archives" (
            map (target: {
              name = "pdfium-${target}.tgz";
              path = pkgs.fetchurl {
                url = "https://github.com/bblanchon/pdfium-binaries/releases/download/${pdfiumPins.release}/pdfium-${target}.tgz";
                sha256 = pdfiumPins.sha256.${target};
              };
            }) targets
          );
        pdfiumHostArchives = pdfiumArchivesFor [ pdfiumHostTarget ];
        pdfiumDevArchives = pdfiumArchivesFor (
          lib.unique (
            [
              pdfiumHostTarget
              "android-arm"
              "android-arm64"
              "android-x64"
            ]
            ++ lib.optionals stdenv.isDarwin [
              "mac-arm64"
              "mac-x64"
            ]
          )
        );

        # openssl3's and sqlite3's prebuilt libraries, fetched like PDFium's
        # archives and named as their build hooks look them up. The Darwin
        # development shell also carries the sources the iOS builds compile.
        openssl3Pins = builtins.fromJSON (
          builtins.readFile ./third_party/openssl3/hook/openssl3_archives.json
        );
        sqlite3Pins = builtins.fromJSON (
          builtins.readFile ./third_party/sqlite3/hook/sqlite3_archives.json
        );
        nativeHostTarget =
          (if stdenv.hostPlatform.isAarch64 then "arm64" else "x64")
          + "."
          + (if stdenv.isDarwin then "macos" else "linux");
        nativeDevTargets = lib.unique (
          [
            nativeHostTarget
            "arm.android"
            "arm64.android"
            "x64.android"
          ]
          ++ lib.optionals stdenv.isDarwin [
            "arm64.macos"
            "x64.macos"
          ]
        );
        nativeLibrary =
          base: target: "${base}.${target}.${if lib.hasSuffix "macos" target then "dylib" else "so"}";
        openssl3Source = {
          name = "openssl-${openssl3Pins.source.version}.tar.gz";
          path = pkgs.fetchurl {
            url = "https://github.com/openssl/openssl/releases/download/openssl-${openssl3Pins.source.version}/openssl-${openssl3Pins.source.version}.tar.gz";
            sha256 = openssl3Pins.source.sha256;
          };
        };
        openssl3ArchivesFor =
          targets: extra:
          pkgs.linkFarm "shosai-openssl3-archives" (
            map (
              target:
              let
                name = nativeLibrary "libopenssl3_crypto" target;
              in
              {
                inherit name;
                path = pkgs.fetchurl {
                  url = "https://github.com/cconstab/openssl3/releases/download/${openssl3Pins.release}/${name}";
                  sha256 = openssl3Pins.sha256.${name};
                };
              }
            ) targets
            ++ extra
          );
        sqlite3Amalgamation = {
          name = baseNameOf sqlite3Pins.amalgamation.url;
          path = pkgs.fetchurl {
            inherit (sqlite3Pins.amalgamation) url sha256;
          };
        };
        sqlite3ArchivesFor =
          targets: extra:
          pkgs.linkFarm "shosai-sqlite3-archives" (
            map (
              target:
              let
                name = nativeLibrary "libsqlite3" target;
              in
              {
                inherit name;
                path = pkgs.fetchurl {
                  url = "https://github.com/simolus3/sqlite3.dart/releases/download/${sqlite3Pins.release}/${name}";
                  sha256 = sqlite3Pins.sha256.${name};
                };
              }
            ) targets
            ++ extra
          );
        openssl3HostArchives = openssl3ArchivesFor [ nativeHostTarget ] [ ];
        openssl3DevArchives = openssl3ArchivesFor nativeDevTargets (
          lib.optional stdenv.isDarwin openssl3Source
        );
        sqlite3HostArchives = sqlite3ArchivesFor [ nativeHostTarget ] [ ];
        sqlite3DevArchives = sqlite3ArchivesFor nativeDevTargets (
          lib.optional stdenv.isDarwin sqlite3Amalgamation
        );

        # What building and testing the application needs: all that CI installs
        buildDeps = with pkgs; [
          # Flutter Linux host build deps
          pkg-config
          cmake
          clang

          # PDFium for `flutter test` (see SHOSAI_PDFIUM_LIBRARY below)
          pdfium-binaries
          # Synthetic password/permission PDF fixtures for the engine tests
          qpdf

          python3
          # Offline catalog import and scheduled refresh automation
          gzip
          bzip2
          gnutar
          curl
          git
          gh
        ];

        # Android, release and editor tools for local development. CI builds no
        # Android target, and the Android SDK and NDK are unfree, so the public
        # binary cache does not carry them: every CI job would build them.
        devDeps = with pkgs; [
          androidJdk
          androidSdk
          git-cliff
          jujutsu

          # Identity-based release configuration; CI needs no cloud credentials.
          google-cloud-sdk

          # LSP
          nodePackages.yaml-language-server
        ];

        androidEnv = {
          ANDROID_HOME = "${androidSdk}/libexec/android-sdk";
          ANDROID_SDK_ROOT = "${androidSdk}/libexec/android-sdk";
          ANDROID_NDK_HOME = "${androidSdk}/libexec/android-sdk/ndk-bundle";
          ANDROID_NDK_ROOT = "${androidSdk}/libexec/android-sdk/ndk-bundle";
          JAVA_HOME = androidJdk.home;
          GRADLE_OPTS = "-Dorg.gradle.project.android.aapt2FromMavenOverride=${androidSdk}/libexec/android-sdk/build-tools/36.0.0/aapt2";
        };

        # Linux-specific dependencies
        linuxDeps =
          with pkgs;
          lib.optionals stdenv.isLinux [
            # Flutter Linux desktop build deps
            gtk3
            ninja
            # Platform credential storage (Secret Service)
            libsecret
            # Restores the engine library's $ORIGIN RUNPATH in release bundles
            patchelf

            # Native windowing and GPU development files for the Flutter Linux
            # host and the tools that run under Xvfb below
            libxkbcommon
            wayland
            libx11
            libxcursor
            libxrandr
            libxi
            vulkan-loader
            vulkan-headers

            # Headless desktop E2E and screenshot verification
            xvfb
            xvfb-run
            xwininfo
            xdotool
            imagemagick
          ];

        macosDevDeps =
          with pkgs;
          lib.optionals stdenv.isDarwin [
            cocoapods
            hostXcrun
            # Flutter 3.41 relies on GNU rsync's --chmod before in-place lipo.
            rsync
          ];

        mkDevShell =
          {
            flutter,
            extraDeps ? [ ],
            env ? { },
            pdfiumArchives ? pdfiumDevArchives,
            openssl3Archives ? openssl3DevArchives,
            sqlite3Archives ? sqlite3DevArchives,
          }:
          pkgs.mkShell (
            {
              nativeBuildInputs = [ flutter ] ++ buildDeps ++ linuxDeps ++ macosDevDeps ++ extraDeps;
              # Dart hooks forward NIX_* and track changes for invalidation.
              NIX_SHOSAI_PDFIUM_ARCHIVES = "${pdfiumArchives}";
              NIX_SHOSAI_OPENSSL3_ARCHIVES = "${openssl3Archives}";
              NIX_SHOSAI_SQLITE3_ARCHIVES = "${sqlite3Archives}";
            }
            // env
            // (lib.optionalAttrs stdenv.isLinux {
              # Linux: LD_LIBRARY_PATH for shared libraries
              LD_LIBRARY_PATH = lib.makeLibraryPath (
                with pkgs;
                [
                  libxkbcommon
                  wayland
                  libx11
                  libxcursor
                  libxrandr
                  libxi
                  vulkan-loader
                  # libEGL for the Flutter Linux host; it fails to start without one
                  libGL
                ]
              );

              # Mesa as libglvnd's only EGL vendor, for headless runs under Xvfb
              # (`make test-packaged-linux`). Not set shell-wide: it would
              # hide every other vendor, such as a desktop's NVIDIA driver.
              SHOSAI_TEST_EGL_VENDOR = "${pkgs.mesa}/share/glvnd/egl_vendor.d/50_mesa.json";

              # The Flutter PDF engine tests load PDFium from here: `flutter test`
              # does not link pdfrx's native asset. Application bundles carry
              # pdfrx's own PDFium.
              SHOSAI_PDFIUM_LIBRARY = "${pkgs.pdfium-binaries}/lib/libpdfium.so";
            })
            // (lib.optionalAttrs stdenv.isDarwin {
              SHOSAI_PDFIUM_LIBRARY = "${pkgs.pdfium-binaries}/lib/libpdfium.dylib";

              # Builds use the host Apple SDK and system libraries rather than
              # embedding dependencies from the Nix SDK or store.
              shellHook = ''
                export DEVELOPER_DIR="$(env -u DEVELOPER_DIR /usr/bin/xcode-select --print-path)"
                export SDKROOT="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
                export PATH="${hostXcrun}/bin:$PATH"
                export MACOSX_DEPLOYMENT_TARGET=13.0
              '';
            })
          );
      in
      {
        devShells.default = mkDevShell {
          inherit flutter;
          extraDeps = devDeps;
          env = androidEnv;
        };

        # The shell CI uses: `nix develop .#ci`
        devShells.ci = mkDevShell {
          flutter = ciFlutter;
          pdfiumArchives = pdfiumHostArchives;
          openssl3Archives = openssl3HostArchives;
          sqlite3Archives = sqlite3HostArchives;
        };

        packages.pdfium-archives = pdfiumHostArchives;
        packages.openssl3-archives = openssl3HostArchives;
        packages.sqlite3-archives = sqlite3HostArchives;
      }
    );
}
