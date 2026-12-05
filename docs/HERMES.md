# Hermes Agent gateway setup

Nemo can use a Hermes Agent gateway as a remote agent through its OpenAI-compatible API. Hermes' web dashboard and API server are separate services.

For password-free access, enable the API server with `API_SERVER_ENABLED=true` and a strong `API_SERVER_KEY` in Hermes' configuration, then start or restart `hermes gateway`. Its default endpoint is `http://127.0.0.1:8642/v1`.

In Nemo, choose **Hermes Agent Gateway**, enter the API server's `/v1` base URL and matching `API_SERVER_KEY`, then choose **Fetch Models** and **Test Connection**. This key is not the model-provider key Hermes uses internally. Nemo requires the gateway key; username/password login and session-cookie authentication are not supported.

Remote HTTP endpoints are allowed with a warning in Settings. HTTP does not encrypt API keys or conversations, so use a trusted network or HTTPS.

If the dashboard and API share a hostname, configure the reverse proxy to send `/v1/*` to the API server, normally port 8642, preserving the `/v1` path and `Authorization` header. Sending those requests to the dashboard produces a web-login redirect even with an API key. Never expose an unauthenticated API or disable dashboard authentication to fix routing.

If Nemo cannot connect, check that Hermes listens on the address and port in the base URL. A server bound to `127.0.0.1` is reachable only on that machine. If Nemo and Hermes run on the same Mac, use `http://127.0.0.1:8642/v1`. For another Mac, use a secure forwarding setup such as Tailscale.

## Forward the API over Tailscale

On the Mac running Hermes, keep its API bound to `127.0.0.1:8642` and enable Tailscale on both Macs. Check `tailscale serve status` first so you do not overwrite an existing service on that port. Then run:

```bash
tailscale serve --bg --tcp=8642 tcp://127.0.0.1:8642
tailscale serve status
tailscale ip -4
```

In Nemo on the other Mac, use `http://<hermes-tailscale-ip>:8642/v1` and the existing `API_SERVER_KEY`, then fetch models and test the connection. Tailscale encrypts traffic between devices; its access controls determine which devices can reach the API. Keep the API key enabled and restrict tailnet access to trusted devices.

This forwards only the API port and does not change Hermes' web dashboard or its public URL. To remove the forwarding, run `tailscale serve --tcp=8642 off` on the Hermes Mac. If the connection still fails, check Tailscale connectivity, the Serve status and whether the local API is running.

See the [Hermes API server guide](https://hermes-agent.nousresearch.com/docs/user-guide/features/api-server).
