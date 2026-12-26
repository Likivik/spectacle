# TorrServe gst build — the "MatriX" release binary that embeds GStreamer
# (built_in=true). The nixpkgs build from the torrserver flake input has no
# gstreamer, so its /gst HLS endpoints answer 502/404 and Lampa (webOS) cannot
# play MKV HEVC torrents.
#
# MatriX.153 (2026-12-25). Bumping: change version + hash.
{ lib, stdenv, fetchurl, autoPatchelfHook, glibc, ... }:

stdenv.mkDerivation {
  pname = "torrserver-gst";
  version = "MatriX.153";

  src = fetchurl {
    url = "https://github.com/YouROK/TorrServer/releases/download/MatriX.153/TorrServer-gst-linux-amd64";
    hash = "sha256-zErCPnOXAc1kcMWVfiIFwoOz4+e8YSKwMOWgsosW6jA=";
  };

  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [ glibc ];

  dontUnpack = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 $src $out/bin/torrserver
    runHook postInstall
  '';

  meta = {
    description = "TorrServer (MatriX gst build) — torrent streamer with HLS transcoding";
    homepage = "https://github.com/YouROK/TorrServer";
    license = lib.licenses.gpl3Only;
    platforms = [ "x86_64-linux" ];
    mainProgram = "torrserver";
  };
}
