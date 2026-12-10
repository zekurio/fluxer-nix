# The realtime gateway: a Gleam/Erlang shipment with a Rust NIF.
{
  lib,
  stdenv,
  beam,
  gleam,
  cargo,
  rustc,
  cacert,
  coreutils,
  gawk,
  makeWrapper,
  fluxerRelease,
}:

let
  erlang = beam.interpreters.erlang_29;

  # Hex packages locked in fluxer_gateway/manifest.toml.
  gleamDeps = stdenv.mkDerivation {
    name = "fluxer-gateway-gleam-deps-${fluxerRelease.version}";
    inherit (fluxerRelease) src;
    nativeBuildInputs = [
      cacert
      gleam
    ];
    dontConfigure = true;
    buildPhase = ''
      cd fluxer_gateway
      HOME=$TMPDIR XDG_CACHE_HOME=$TMPDIR/.cache gleam deps download
    '';
    installPhase = ''
      cp -r build/packages $out
      # Gleam writes packages.toml from a HashMap, so key order varies per run.
      # Sort entries within each TOML section so the FOD hash is deterministic.
      awk '
        function flush() {
          if (buf != "") {
            printf "%s", buf | "LC_ALL=C sort"
            close("LC_ALL=C sort")
            buf = ""
          }
        }
        /^\[/ || /^[[:space:]]*$/ { flush(); print; next }
        { buf = buf $0 "\n" }
        END { flush() }
      ' build/packages/packages.toml >"$out/packages.toml"
    '';
    dontFixup = true;
    impureEnvVars = lib.fetchers.proxyImpureEnvVars;
    outputHashMode = "recursive";
    outputHash = fluxerRelease.hashes.gatewayGleamDeps;
    outputHashAlgo = if fluxerRelease.hashes.gatewayGleamDeps == "" then "sha256" else null;
  };

  nifCargoDeps = fluxerRelease.cargoDepsFor "gatewayNifCargoDeps" "fluxer_gateway/rust";
in
stdenv.mkDerivation {
  pname = "fluxer-gateway";
  inherit (fluxerRelease) version src;

  inherit gleamDeps nifCargoDeps;

  nativeBuildInputs = [
    cargo
    erlang
    gleam
    makeWrapper
    rustc
  ];

  patches = [
    # The entrypoint writes the cookie to $HOME/.erlang.cookie in place of
    # vm.args, whose contents end up on the command line, where ps shows it.
    ./cookie-file.patch
    # FLUXER_ERLANG_DIST_INTERFACE, the address of the distribution port,
    # which defaults to every address as before.
    ./dist-interface.patch
    # The status/metrics server listens on FLUXER_GATEWAY_BIND_HOST too, like
    # the gateway listener. Upstream has it listen on every address.
    ./status-bind-host.patch
  ];

  configurePhase = ''
    runHook preConfigure

    # Not cargoSetupHook: zstd-safe uses experimental APIs that require
    # building the vendored static libzstd rather than linking pkg-config zstd.
    export CARGO_HOME="$NIX_BUILD_TOP/cargo-home"
    mkdir -p "$CARGO_HOME"
    cat >"$CARGO_HOME/config.toml" <<EOF
    [source.crates-io]
    replace-with = "vendored"

    [source.vendored]
    directory = "$nifCargoDeps/source-registry-0"

    [net]
    offline = true
    EOF

    mkdir -p fluxer_gateway/build
    cp -r $gleamDeps fluxer_gateway/build/packages
    chmod -R u+w fluxer_gateway/build/packages

    runHook postConfigure
  '';

  buildPhase = ''
    runHook preBuild

    (cd fluxer_gateway/rust && cargo build --locked --release -p gateway_nif)
    mkdir -p fluxer_gateway/priv
    cp fluxer_gateway/rust/target/release/libgateway_nif.so fluxer_gateway/priv/gateway_nif.so

    (cd fluxer_gateway && HOME=$TMPDIR XDG_CACHE_HOME=$TMPDIR/.cache gleam export erlang-shipment)

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    gw=$out/lib/fluxer_gateway
    mkdir -p $out/bin $gw
    cp -r fluxer_gateway/build/erlang-shipment/. $gw/
    rm -f $gw/entrypoint.sh $gw/entrypoint.ps1
    find $gw -depth -type d -name include -exec rm -rf {} +
    find $gw -type f ! -name '*.beam' ! -name '*.app' ! -path "$gw/fluxer_gateway/priv/gateway_nif.so" -delete
    find $gw -depth -type d -empty -delete
    erl -noshell -eval "Files = filelib:wildcard(\"$gw/*/ebin/*.beam\"), {ok, _} = beam_lib:strip_files(Files), halt()."
    test -f $gw/fluxer_gateway/priv/gateway_nif.so

    mkdir -p $gw/config
    install -m644 fluxer_gateway/config/vm.args.src fluxer_gateway/config/sys.config $gw/config/
    install -m755 fluxer_gateway/scripts/docker_entrypoint.sh $out/bin/fluxer-gateway
    patchShebangs $out/bin/fluxer-gateway

    cat >$out/bin/fluxer-gateway-ctl <<'EOF'
    #!/bin/sh
    set -eu

    node="''${FLUXER_ERLANG_NODE_NAME:-fluxer_gateway@127.0.0.1}"
    port="''${FLUXER_ERLANG_DIST_PORT:-8081}"
    host="''${node#*@}"
    ctl_name="ctl_$$@''${host}"

    cmd="''${1:-}"
    if [ -z "$cmd" ]; then
      echo "usage: fluxer-gateway-ctl <ping|pid|rpc <module> <function> [args...]>" >&2
      exit 64
    fi
    shift

    run_erl() {
      exec erl -noshell -hidden \
        -name "$ctl_name" \
        -dist_listen false \
        -start_epmd false \
        -erl_epmd_port "$port" \
        "$@"
    }

    case "$cmd" in
      ping)
        run_erl -eval '
          [TargetStr] = init:get_plain_arguments(),
          case net_adm:ping(list_to_atom(TargetStr)) of
            pong -> io:format("pong~n"), halt(0);
            pang -> io:format(standard_error, "Node is not responding to pings.~n", []), halt(1)
          end.
        ' -extra "$node"
        ;;
      pid)
        run_erl -eval '
          [TargetStr] = init:get_plain_arguments(),
          case rpc:call(list_to_atom(TargetStr), os, getpid, []) of
            {badrpc, Reason} -> io:format(standard_error, "RPC failed: ~p~n", [Reason]), halt(1);
            Pid -> io:format("~s~n", [Pid]), halt(0)
          end.
        ' -extra "$node"
        ;;
      rpc)
        if [ "$#" -lt 2 ]; then
          echo "usage: fluxer-gateway-ctl rpc <module> <function> [args...]" >&2
          exit 64
        fi
        run_erl -eval '
          [TargetStr, ModStr, FunStr | Args] = init:get_plain_arguments(),
          case rpc:call(list_to_atom(TargetStr), list_to_atom(ModStr), list_to_atom(FunStr), Args) of
            {badrpc, Reason} -> io:format(standard_error, "RPC failed: ~p~n", [Reason]), halt(1);
            Result -> io:format("~p~n", [Result]), halt(0)
          end.
        ' -extra "$node" "$@"
        ;;
      *)
        echo "unknown command: $cmd" >&2
        exit 64
        ;;
    esac
    EOF
    chmod 755 $out/bin/fluxer-gateway-ctl
    patchShebangs $out/bin/fluxer-gateway-ctl

    runHook postInstall
  '';

  postFixup = ''
    wrapProgram $out/bin/fluxer-gateway \
      --set-default FLUXER_GATEWAY_HOME "$out/lib/fluxer_gateway" \
      --prefix PATH : ${
        lib.makeBinPath [
          coreutils
          erlang
          gawk
        ]
      }
    wrapProgram $out/bin/fluxer-gateway-ctl \
      --prefix PATH : ${
        lib.makeBinPath [
          coreutils
          erlang
        ]
      }
  '';

  passthru = {
    inherit erlang;
  };

  meta = {
    description = "Fluxer realtime gateway";
    homepage = "https://fluxer.app";
    license = lib.licenses.agpl3Plus;
    platforms = lib.platforms.linux;
    mainProgram = "fluxer-gateway";
  };
}
