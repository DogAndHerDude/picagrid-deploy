# Checking the network split

Services were split across the `web`, `app`, `data` and `outbound` networks on 2026-12-30 (see the comment above `networks:` in `compose.yaml`). Health checks run inside each container, so they pass even when a connection between services is broken. Go through this on `test/up.sh` before the change reaches the server, and again after any change to the networks.

## Start the stack

1. Start Docker, and stop the dev stack (`make down` in `dev-environment/`), as this needs ports 80 and 443.
2. In `deploy/`, run `test/up.sh`. It should finish with every service healthy.
3. Open https://app.picagrid.localhost, https://api.picagrid.localhost/healthz, https://s3.picagrid.localhost, https://auth.picagrid.localhost/health/ready, https://mcp.picagrid.localhost/healthz and https://picagrid.localhost, accepting the certificate warning for each. Storage then shows an error, which is fine. Without accepting it, uploads fail with "We couldn’t reach Picagrid", as the browser sends files there directly.

## What must still work

Each line says which connection it proves.

1. **Sign in** as first@paper.test through the mock Google. Proves the browser reaching Kratos through Traefik, Kratos reaching the mock provider and the API's signup check (`/internal/kratos/check-signup`), and the API reaching Kratos and Postgres.
2. **Two-factor**, if asked: a wrong code then a right one. Proves Traefik's `two-factor-limit` check reaching the API.
3. **Send an invite** from Organisation, Members, and find it in Mailpit at http://localhost:8025. Proves the API reaching mail.
4. **Reset a password** from the sign-in page, and find the code in Mailpit. Proves Kratos reaching mail.
5. **Upload a photo** in a project's Assets tab, and see its thumbnail. Proves the browser reaching storage at `s3.picagrid.localhost`, and the API reaching storage.
6. **Place the photo** on a page in a release, save, reload. Proves the API reading from storage.
7. **The homepage** at https://picagrid.localhost shows, and its sign-in link goes to the app.
8. **A backup**: in `deploy/`, run `scripts/backup.sh`, and check `backups/` has today's databases and assets. Proves rclone reaching storage, and Postgres being reached through `docker compose exec`.
9. **Connect an assistant**: https://auth.picagrid.localhost/.well-known/oauth-authorization-server names `https://auth.picagrid.localhost/oauth2/register`, and Settings, Connected assistants loads without "isn’t set up here". Proves Traefik reaching Hydra, Hydra reaching Postgres, and the API reaching Hydra's admin API. `api/e2e/oauth_test.go` goes through a whole connection, against development.
10. **The MCP server answers**: https://mcp.picagrid.localhost/.well-known/oauth-protected-resource names `https://mcp.picagrid.localhost/mcp` and `https://auth.picagrid.localhost/`, and a POST to https://mcp.picagrid.localhost/mcp without a token gives 401 with a `WWW-Authenticate` header naming that metadata. Calling its tools takes a token, which `api/e2e/oauth_test.go` shows how to get.

## What must now fail

Run these in `deploy/`. Each should fail or time out, not answer.

```sh
# The app and the homepage reach nothing but Traefik.
docker compose exec ui wget -T 3 -qO- http://kratos:4434/admin/health/ready
docker compose exec ui wget -T 3 -qO- http://hydra:4445/health/ready
docker compose exec ui wget -T 3 -qO- http://api:8080/healthz
docker compose exec ui wget -T 3 -qO- http://garage:3900
docker compose exec website wget -T 3 -qO- http://kratos:4434/admin/health/ready

# Hydra's admin API isn't routed: this gives 404.
curl -sk -o /dev/null -w '%{http_code}\n' https://auth.picagrid.localhost/admin/clients

# Nor the internet.
docker compose exec ui wget -T 3 -qO- https://example.com
docker compose exec website wget -T 3 -qO- https://example.com
```

And these should answer, to show the checks themselves work:

```sh
docker compose exec api wget -T 3 -qO- http://kratos:4434/admin/health/ready
docker compose exec api wget -T 3 -qO- https://example.com
```

Postgres has no `wget`. To check it can't reach the internet: `docker compose exec postgres sh -c 'nc -w 3 -z 1.1.1.1 443 && echo reached || echo blocked'`, which should say blocked.

## The MCP server's network

The MCP server's image has no shell, so another container joins its network namespace to look around as it would. Only Traefik's `mcp-api` entrypoint should answer, and never `/internal`:

```sh
docker run --rm --network container:picagridprod-mcp-1 alpine:3.22 sh -c '
  wget -T 3 -qO- http://traefik:8000/healthz                     # ok
  wget -T 3 -qO- http://traefik:8000/internal/kratos/check-signup # 404
  wget -T 3 -qO- http://api:8080/healthz                         # bad address
  wget -T 3 -qO- http://kratos:4434/admin/health/ready           # bad address
  wget -T 3 -qO- http://hydra:4445/health/ready                  # bad address
  wget -T 3 -qO- http://postgres:5432/                           # bad address
  wget -T 3 -qO- http://1.1.1.1/                                 # network unreachable'
```

On the server, use a stand-in on its network under gVisor instead. Joining `picagrid-mcp-1`'s namespace there shows every address as unreachable, Traefik too, as gVisor keeps the container's network inside its own stack, so that check says nothing. gVisor can't reach Docker's DNS either, so no name resolves there and the MCP server has Traefik's fixed address in `/etc/hosts` (`extra_hosts` in `compose.yaml`). The stand-in gets the same, and tries the API by its address on the `app` network, as a name would prove nothing:

```sh
api_ip=$(docker inspect picagrid-api-1 --format '{{(index .NetworkSettings.Networks "picagrid_app").IPAddress}}')
docker run --rm --runtime=runsc --network picagrid_mcp --add-host traefik:10.250.0.2 --read-only --cap-drop ALL --security-opt no-new-privileges:true --user 65532:65532 -e api_ip="$api_ip" alpine:3.22 sh -c '
  wget -T 3 -qO- http://traefik:8000/healthz                     # ok
  wget -T 3 -qO- http://traefik:8000/internal/kratos/check-signup # 404
  wget -T 3 -qO- http://$api_ip:8080/healthz                     # network unreachable
  wget -T 3 -qO- http://1.1.1.1/                                 # network unreachable'
```

`docker inspect picagrid-mcp-1 --format '{{.HostConfig.Runtime}}'` should say `runsc`.

## On the server

Downtime doesn't matter yet, so after committing, let `scripts/deploy.sh` pick it up. Every container is recreated once. Then:

1. Go through "What must still work" on the real addresses, with a real inbox for the invite.
2. Run "What must now fail" as the `deploy` user in `/opt/picagrid`.
3. Remove the old network: `docker network rm picagrid_default`.
