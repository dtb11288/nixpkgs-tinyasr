{ lib
, stdenv
, fetchFromGitHub
, fetchurl
, gzip
, rustPlatform
}:

let
  version = "0-unstable-2026-12-29";

  tinyasr = rustPlatform.buildRustPackage {
    pname = "tinyasr";
    inherit version;

    src = fetchFromGitHub {
      owner = "dkaraush";
      repo = "tinyasr";
      rev = "c2e03f26442ab2e4b9e14c3919a85eede2f86d84";
      hash = "sha256-8jUS5RIQDTKAw7uI62+yPXsKlNElJyXKREMPZa+gKt8=";
      sparseCheckout = [ "Cargo.toml" "include" "src" "LICENSE" ];
    };

    cargoLock.lockFileContents = builtins.readFile ./Cargo.lock;

    postPatch = ''
      install -m644 ${./Cargo.lock} Cargo.lock

      substituteInPlace Cargo.toml \
        --replace-fail 'crate-type = ["rlib", "staticlib"]' \
                       'crate-type = ["cdylib"]'
    '';

    postInstall = ''
      install -Dm644 include/tinyasr.h include/tinylid.h -t "$out/include/tinyasr"
    '';

    buildFeatures = [ "c-api" ];

    meta = {
      description = "Tiny Automatic Speech Recognition library";
      homepage = "https://github.com/dkaraush/tinyasr";
      license = lib.licenses.asl20;
    };
  };

  fetchModel = { name, hash }:
    fetchurl {
      url = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models/${name}?download=true";
      inherit hash;
    };

  models = stdenv.mkDerivation {
    pname = "tinyasr-models";
    inherit version;
    dontUnpack = true;
    nativeBuildInputs = [ gzip ];

    installPhase = ''
      mkdir -p "$out"
      gzip -dc ${fetchModel {
        name = "en-es-it-pt.tzf.gz";
        hash = "sha256-fy3Pzxar0HZ2kpGv9TivpIrghpfB7Gm5DHuYlvKLLiA=";
      }} > "$out/en-es-it-pt.tzf"
      gzip -dc ${fetchModel {
        name = "vi.tzf.gz";
        hash = "sha256-V0NcsMzAOqvVcbFf5VDctUdPerx11Of1Qaqn1c9tJf4=";
      }} > "$out/vi.tzf"
      gzip -dc ${fetchModel {
        name = "silero_vad.onnx.gz";
        hash = "sha256-T0/QlPfQWoUtA3xcGQyR/SwLhwR/T3iNpjrXMi5/vBM=";
      }} > "$out/silero_vad.onnx"
      gzip -dc ${fetchModel {
        name = "tinylid.bin.gz";
        hash = "sha256-QCN5Y9YBKzGsimKj7+iH8KGhoH7W3Zm/Cz5ItzkCmHY=";
      }} > "$out/tinylid.bin"
    '';
  };
in
{
  inherit tinyasr models;
}
