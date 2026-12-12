# Trust just the private test CA, including for the LiveKit WebSocket.
mode:
"NODE_EXTRA_CA_CERTS=/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt timeout 75 node /etc/fluxer-client.mjs ${mode}"
