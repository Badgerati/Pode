# Linux VPS

Using Pode's Docker image, you can host your Pode server on any Linux VPS.

The server runs in a container as a normal user, its state is saved in a folder on the VPS, and [Caddy](https://caddyserver.com) sits in front of it to deal with HTTPS. Your Pode server only needs to bind onto HTTP within the container.

## Requirements

You'll need:

* A Linux VPS, with root access
* [Docker Engine](https://docs.docker.com/engine/install/) and its Compose plugin
* [Caddy](https://caddyserver.com/docs/install), installed as a service on the VPS
* A domain name which points to the IP address of your VPS, with ports 80 and 443 open

## Server

On your VPS, create a directory for your server, and a `data` directory which the container's user can write to:

```bash
mkdir -p /opt/pode/data
cd /opt/pode
chown 1000:1000 data
```

Then, create the following three files in `/opt/pode`.

The server script, `server.ps1`, could look as follows. It counts the visits, and keeps the count in a state file so that it survives restarts and updates:

```powershell
Start-PodeServer {
    # listen on all addresses, so the server can be reached from outside of the container
    Add-PodeEndpoint -Address 0.0.0.0 -Port 8085 -Protocol Http

    # log errors to the terminal, so they appear in the container's logs
    New-PodeLoggingMethod -Terminal | Enable-PodeErrorLogging

    # restore the state from the mounted directory, or start a new one
    Restore-PodeState -Path '/app/data/state.json'
    if (!(Test-PodeState -Name 'visits')) {
        Set-PodeState -Name 'visits' -Value 0 | Out-Null
    }

    Add-PodeRoute -Method Get -Path '/' -ScriptBlock {
        $visits = Lock-PodeObject -Return -ScriptBlock {
            $count = (Get-PodeState -Name 'visits') + 1
            Set-PodeState -Name 'visits' -Value $count | Out-Null
            Save-PodeState -Path '/app/data/state.json'
            return $count
        }

        Write-PodeJsonResponse -Value @{ Response = 'Hello, world!'; Visits = $visits }
    }
}
```

The `Dockerfile` uses a numbered version of the Pode image, and runs the server as a user without privileges:

```dockerfile
# pull down the pode image
FROM badgerati/pode:2.14.2-alpine
ENV POWERSHELL_TELEMETRY_OPTOUT=1 HOME=/tmp

# copy over the server script to the container
WORKDIR /app
COPY server.ps1 .

# run as a normal user
USER 1000:1000

# expose the port
EXPOSE 8085

# run the server
CMD [ "pwsh", "-NoProfile", "-File", "server.ps1" ]
```

And `compose.yaml` mounts the `data` directory, and restarts the server after a reboot:

```yaml
services:
  pode:
    build: .
    image: my-pode-server
    restart: unless-stopped
    init: true
    ports:
      - 127.0.0.1:8085:8085
    volumes:
      - ./data:/app/data
```

!!! important
    Keep `127.0.0.1` in the port mapping. Without it, Docker publishes the port on every address of the VPS, and your server could be reached over plain HTTP without going through Caddy.

## Deploy

Build the image, and start the server:

```bash
docker compose build
docker compose up -d
```

PowerShell takes a few seconds to load. After that, `curl http://127.0.0.1:8085` should return the "Hello, world!" response.

### HTTPS

Add the following to `/etc/caddy/Caddyfile`, with your own domain name:

```text
pode.example.com {
    reverse_proxy 127.0.0.1:8085
}
```

Then reload Caddy, which will obtain the certificate and renew it for you:

```bash
systemctl reload caddy
```

Now try navigating to `https://pode.example.com`, and you should see the same response over HTTPS.

## Update

To deploy a new version of your `server.ps1`, build the image and start the server again:

```bash
docker compose build
docker compose up -d
```

To update Pode, change the version of the image in your `Dockerfile` first, then run the same two commands. The state in the `data` directory is kept in both cases.

!!! tip
    The `data` directory is the only thing that lives solely on the VPS, so include it in your backups.

## Useful Links

* [Docker](../Docker)
* [Shared State](../../Tutorials/SharedState)
* [Automatic HTTPS \| Caddy](https://caddyserver.com/docs/automatic-https)

## Providers

The steps above work on any Linux VPS. The following providers have a guide for hosting Pode on theirs:

* [Simafri](https://www.simafri.com/en/guides/self-host-pode/)
