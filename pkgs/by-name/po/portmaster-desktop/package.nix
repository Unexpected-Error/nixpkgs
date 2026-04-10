{
  lib,
  stdenv,
  rustPlatform,
  fetchFromGitHub,
  fetchNpmDeps,

  cargo-tauri,
  makeBinaryWrapper,
  nodejs,
  npmHooks,
  pkg-config,
  wrapGAppsHook3,

  glib-networking,
  libsoup_3,
  openssl,
  udev,
  webkitgtk_4_1,
}:

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "portmaster-desktop";
  version = "2.1.7";

  src = fetchFromGitHub {
    owner = "safing";
    repo = "portmaster";
    tag = "v${finalAttrs.version}";
    hash = "sha256-DUDfeSdIH3e5yx1KKW6h6+HKKQ3WNllsdairjAkTdJs=";
  };

  # The Tauri crate lives in desktop/tauri/src-tauri/.
  cargoRoot = "desktop/tauri/src-tauri";
  buildAndTestSubdir = "desktop/tauri/src-tauri";

  cargoHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";

  # Pre-fetch npm dependencies for the Angular frontend (desktop/angular/).
  npmDeps = fetchNpmDeps {
    name = "portmaster-desktop-${finalAttrs.version}-npm-deps";
    inherit (finalAttrs) src;
    sourceRoot = "${finalAttrs.src.name}/desktop/angular";
    hash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
  };

  postPatch = ''
    # The assets/ entry in desktop/angular is a symlink to ../../assets/data.
    # Replace it with a real directory so the Angular build can read icons, etc.
    rm -f desktop/angular/assets
    cp -r assets/data desktop/angular/assets
  '';

  nativeBuildInputs = [
    # cargo-tauri.hook runs `cargo tauri build --bundles deb` on Linux and
    # installs the resulting deb data tree into $out.
    cargo-tauri.hook
    nodejs
    npmHooks.npmConfigHook
  ]
  ++ lib.optionals stdenv.hostPlatform.isLinux [
    pkg-config
    wrapGAppsHook3
  ]
  ++ lib.optionals stdenv.hostPlatform.isDarwin [
    makeBinaryWrapper
  ];

  buildInputs = lib.optionals stdenv.hostPlatform.isLinux [
    glib-networking # image loading inside WebView
    libsoup_3
    openssl
    udev
    webkitgtk_4_1
  ];

  # npmHooks.npmConfigHook installs node_modules into the npmRoot directory.
  npmRoot = "desktop/angular";

  # Build the Angular "tauri-builtin" project (base-href="/") before Tauri
  # compiles the Rust shell.  Tauri reads the frontend from the path declared
  # in desktop/tauri/src-tauri/tauri.conf.json5 (frontendDist).
  preBuild = ''
    pushd desktop/angular
    npm run build-tauri
    popd
  '';

  # The project has no unit tests.
  doCheck = false;

  postInstall = lib.optionalString stdenv.hostPlatform.isDarwin ''
    makeWrapper "$out/Applications/Portmaster.app/Contents/MacOS/Portmaster" \
      "$out/bin/portmaster"
  '';

  meta = {
    description = "Desktop GUI application for the Portmaster application firewall";
    longDescription = ''
      The Portmaster desktop application provides a native Tauri/WebKit window
      around the Portmaster web UI.  It requires the portmaster-core daemon to
      be running (see services.portmaster in NixOS).
    '';
    homepage = "https://safing.io/portmaster";
    changelog = "https://github.com/safing/portmaster/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.gpl3Only;
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
    mainProgram = "portmaster";
    maintainers = [ ];
  };
})
