{ lib
, stdenv
, fetchFromGitHub
, fetchurl
, gzip
, alsa-utils
, libnotify
, python3
, rofi
, rustPlatform
, util-linux
, wl-clipboard
, wtype
, writeText
, ydotool
}:

let
  version = "0-unstable-2026-12-29";

  finishIcon = writeText "tinyasr-dictation-finish.svg" ''
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 96 96">
      <path d="M18 50 38 70 78 26" fill="none" stroke="#ffffff" stroke-linecap="round" stroke-linejoin="round" stroke-width="10"/>
    </svg>
  '';

  discardIcon = writeText "tinyasr-dictation-discard.svg" ''
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 96 96">
      <path d="m24 24 48 48M72 24 24 72" fill="none" stroke="#ffffff" stroke-linecap="round" stroke-width="10"/>
    </svg>
  '';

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
    pname = "tinyasr-dictation-models";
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
stdenv.mkDerivation {
  pname = "tinyasr-dictation";
  inherit version;
  dontUnpack = true;

  installPhase = ''
    mkdir -p "$out/bin" "$out/libexec"
    install -Dm644 ${./tinyasr-dictation.py} "$out/libexec/tinyasr-dictation.py"
    cat > "$out/bin/tinyasr-dictation" <<'EOF'
#!/bin/sh
set -eu

runtime_dir="''${XDG_RUNTIME_DIR:-}"
if [ -z "$runtime_dir" ] || [ ! -d "$runtime_dir" ]; then
  printf '%s\n' 'tinyasr-dictation requires XDG_RUNTIME_DIR' >&2
  exit 1
fi
pid_path="$runtime_dir/tinyasr-dictation.pid"
menu_pid_path="$runtime_dir/tinyasr-dictation-rofi.pid"
menu_result_path="$runtime_dir/tinyasr-dictation-rofi.result"
recording_menu_theme='window { width: 30em; } inputbar { enabled: false; } message { enabled: true; padding: 0 0 1em; } listview { columns: 2; lines: 1; fixed-height: true; fixed-columns: true; spacing: 0.55em; border: 0; } element { orientation: vertical; padding: 1em 0.7em; spacing: 0.45em; } element-icon { size: 2.8em; horizontal-align: 0.5; vertical-align: 0.5; } element-text { horizontal-align: 0.5; vertical-align: 0.5; }'

if [ -r "$pid_path" ]; then
  pid=""
  read -r pid < "$pid_path" || true
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    exit 0
  fi
  rm -f "$pid_path" "$menu_pid_path" "$menu_result_path"
fi

lock_path="$runtime_dir/tinyasr-dictation.lock"
exec 9>"$lock_path"
if ! ${util-linux}/bin/flock --nonblock 9; then
  printf '%s\n' 'tinyasr-dictation is already recording' >&2
  exit 1
fi

printf '%s\n' "$$" > "$pid_path"
python_pid=""
stop_requested=0
cancel_requested=0

close_menu() {
  menu_pid=""
  if [ -r "$menu_pid_path" ]; then
    read -r menu_pid < "$menu_pid_path" || true
  fi
  if [ -n "$menu_pid" ]; then
    kill -TERM "$menu_pid" 2>/dev/null || true
  fi
  rm -f "$menu_pid_path"
}

forward_stop() {
  close_menu
  if [ -n "$python_pid" ]; then
    kill -USR1 "$python_pid" 2>/dev/null || true
  else
    stop_requested=1
  fi
}
forward_cancel() {
  close_menu
  if [ -n "$python_pid" ]; then
    kill -USR2 "$python_pid" 2>/dev/null || true
  else
    cancel_requested=1
  fi
}
cleanup() {
  close_menu
  rm -f "$pid_path" "$menu_result_path"
}
trap 'forward_stop' USR1
trap 'forward_cancel' USR2
trap 'cleanup' EXIT

export TINYASR_ARECORD="${alsa-utils}/bin/arecord"
export TINYASR_WL_COPY="${wl-clipboard}/bin/wl-copy"
export TINYASR_WTYPE="${wtype}/bin/wtype"
export TINYASR_YDOTOOL="${ydotool}/bin/ydotool"
export YDOTOOL_SOCKET="/run/ydotoold/socket"
export TINYASR_NOTIFY="${libnotify}/bin/notify-send"

${python3}/bin/python3 "$out/libexec/tinyasr-dictation.py" \
  --library ${tinyasr}/lib/libtinyasr.so \
  --model-en ${models}/en-es-it-pt.tzf \
  --model-vi ${models}/vi.tzf \
  --vad ${models}/silero_vad.onnx \
  --lid ${models}/tinylid.bin \
  "$@" &
python_pid=$!

start_recording_menu() {
  parent_pid=$$
  (
    rofi_pid=""
    close_rofi() {
      if [ -n "$rofi_pid" ]; then
        kill -TERM "$rofi_pid" 2>/dev/null || true
      fi
    }
    trap 'close_rofi; exit 0' TERM INT

    printf '%s\0icon\037%s\n' \
      'Finish & insert' '${finishIcon}' \
      'Discard recording' '${discardIcon}' |
      ${rofi}/bin/rofi -dmenu -show-icons -no-custom -format i -hover-select \
        -me-select-entry "" -me-accept-entry MousePrimary -steal-focus \
        -p 'TinyASR' -mesg 'Recording in progress — click Finish or Discard (Esc cancels)' \
        -theme-str "$recording_menu_theme" > "$menu_result_path" 2>/dev/null &
    rofi_pid=$!
    printf '%s\n' "$rofi_pid" > "$menu_pid_path"

    rofi_status=0
    if wait "$rofi_pid"; then :; else rofi_status=$?; fi
    rm -f "$menu_pid_path"
    choice=""
    read -r choice < "$menu_result_path" || true
    rm -f "$menu_result_path"
    if [ "$rofi_status" -ne 0 ]; then
      kill -USR2 "$parent_pid" 2>/dev/null || true
    else
      case "$choice" in
        0) kill -USR1 "$parent_pid" 2>/dev/null || true ;;
        1) kill -USR2 "$parent_pid" 2>/dev/null || true ;;
        *) kill -USR2 "$parent_pid" 2>/dev/null || true ;;
      esac
    fi
  ) &
}

if [ "$cancel_requested" -eq 1 ]; then
  kill -USR2 "$python_pid" 2>/dev/null || true
elif [ "$stop_requested" -eq 1 ]; then
  kill -USR1 "$python_pid" 2>/dev/null || true
else
  start_recording_menu
fi

status=0
while true; do
  if wait "$python_pid"; then
    status=0
    break
  fi
  status=$?
  if kill -0 "$python_pid" 2>/dev/null; then
    continue
  fi
  break
done
exit "$status"
EOF
    chmod 755 "$out/bin/tinyasr-dictation"
  '';

  meta = {
    description = "Wayland dictation application using TinyASR";
    homepage = "https://github.com/dkaraush/tinyasr";
    license = lib.licenses.asl20;
    mainProgram = "tinyasr-dictation";
    platforms = [ "x86_64-linux" ];
  };
}
