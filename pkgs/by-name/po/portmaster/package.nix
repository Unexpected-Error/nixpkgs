{
  lib,
  buildGoModule,
  buildNpmPackage,
  fetchFromGitHub,
  makeWrapper,
  iptables,
  zip,
  nix-update-script,
  nixosTests,
}:

let
  version = "2.1.7";

  src = fetchFromGitHub {
    owner = "safing";
    repo = "portmaster";
    tag = "v${version}";
    hash = "sha256-DUDfeSdIH3e5yx1KKW6h6+HKKQ3WNllsdairjAkTdJs=";
  };

  # Build the Angular web UI served by the Portmaster daemon on localhost.
  # The daemon discovers the zip via its updater's GenerateIndexFromDir fallback.
  portmaster-ui = buildNpmPackage {
    pname = "portmaster-ui";
    inherit version src;
    sourceRoot = "${src.name}/desktop/angular";

    postPatch = ''
      # The assets/ entry is a symlink to ../../assets/data in the git repo.
      # Replace it with a real directory so the Angular build can read it.
      rm -f assets
      cp -r ../../assets/data ./assets
    '';

    npmDepsHash = "sha256-yoEGoeXcJIGjjD+r+dQoAdeY7mX3VWOt3LAAO+B0bhA=";

    # The "build" npm script chains build-libs (two shared Angular libraries)
    # then ng build with the correct base-href for the daemon's web UI path.
    npmBuildScript = "build";

    # Angular production builds can be memory-intensive.
    env.NODE_OPTIONS = "--max-old-space-size=4096";

    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      # The portmaster Angular project outputs directly to dist/ (not dist/portmaster/).
      cp -r dist/. "$out"/
      runHook postInstall
    '';
  };

in
buildGoModule (finalAttrs: {
  pname = "portmaster";
  inherit version src;

  patches = [ ./disable-auto-updates.patch ];

  vendorHash = "sha256-uPo1tRUfl4kY1sMlLoc0y6ctygRN5MJPrR5TTgERk6U=";

  env.CGO_ENABLED = 0;

  subPackages = [ "cmds/portmaster-core" ];

  ldflags = [
    "-s"
    "-w"
    # Version metadata injected at link time (upstream base/info package).
    "-X github.com/safing/portmaster/base/info.version=${finalAttrs.version}"
    "-X github.com/safing/portmaster/base/info.buildSource=nixpkgs"
    # Fixed timestamp for reproducible builds.
    "-X github.com/safing/portmaster/base/info.buildTime=1970-01-01T00:00:00Z"
  ];

  nativeBuildInputs = [
    makeWrapper
    zip
  ];

  # Upstream installs the binary to /usr/lib/portmaster/portmaster-core and
  # co-locates the UI and asset zip files there.  We mirror this layout under
  # $out/lib/portmaster/ so the daemon can discover everything via --bin-dir.
  postInstall = ''
    mkdir -p "$out/lib/portmaster"
    mv "$out/bin/portmaster-core" "$out/lib/portmaster/portmaster-core"

    # Bundle the web UI.  The daemon serves these files via its built-in HTTP
    # server; the updater's GenerateIndexFromDir fallback locates the zip.
    pushd "${portmaster-ui}"
    zip -r "$out/lib/portmaster/portmaster.zip" .
    popd

    # Bundle static data assets (GeoIP seed, filter-list seeds, etc.).
    pushd "${src}/assets/data"
    zip -r "$out/lib/portmaster/assets.zip" .
    popd

    # Wrap the binary so iptables (called via go-iptables / os/exec) is on PATH.
    makeWrapper "$out/lib/portmaster/portmaster-core" "$out/bin/portmaster-core" \
      --prefix PATH : ${lib.makeBinPath [ iptables ]}
  '';

  passthru = {
    # Expose the UI derivation for downstream consumers (e.g. tests).
    ui = portmaster-ui;
    tests.nixos = nixosTests.portmaster;
    updater = nix-update-script { };
  };

  meta = {
    description = "Application firewall that monitors all network connections per-application";
    longDescription = ''
      Portmaster is an open-source application firewall that monitors and
      controls all network connections on a per-application basis.  It provides
      DNS-over-TLS resolution, a privacy filter (ad and tracker blocking),
      per-application firewall rules, and optional integration with the Safing
      Privacy Network (SPN).

      Binary updates are disabled in this package; upgrade via Nix.  Intel and
      filter-list updates remain enabled and download automatically.
    '';
    homepage = "https://safing.io/portmaster";
    changelog = "https://github.com/safing/portmaster/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.gpl3Only;
    platforms = lib.platforms.linux;
    mainProgram = "portmaster-core";
    maintainers = [ ];
  };
})
