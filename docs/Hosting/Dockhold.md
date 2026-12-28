# Dockhold

Using Pode's Docker image, you can host your Pode server on Dockhold.

Dockhold builds your server from its Dockerfile, and then runs it at a public HTTPS URL. Dockhold deals with HTTPS for you, so your Pode server only needs to bind onto HTTP within the container.

## Requirements

You'll need an account with [Dockhold](https://dockhold.eu/?ref=oss-pode), and then one of the following depending on how you'd like to deploy your server:

* A GitHub repository
* Node.js 18+, to deploy a local directory using the Dockhold CLI

You'll also need Docker if you'd like to test your server locally first.

## Server

Dockhold sets a `PORT` environment variable with the port that your server needs to listen on. Your server also needs to listen on `0.0.0.0`, so that it can be reached from outside of the container.

The server script, `server.ps1`, could look as follows:

```powershell
Start-PodeServer {
    # use the port from Dockhold, or 8085 when running locally
    $port = if ($env:PORT) { $env:PORT } else { 8085 }
    Add-PodeEndpoint -Address 0.0.0.0 -Port $port -Protocol Http

    Add-PodeRoute -Method Get -Path '/' -ScriptBlock {
        Write-PodeJsonResponse -Value @{ Response = 'Hello, world!' }
    }
}
```

Your server will also need a Dockerfile in the same directory, such as the following:

```dockerfile
# pull down the pode image
FROM badgerati/pode:latest AS pode

# copy PowerShell and Pode onto the smaller .NET runtime image
FROM mcr.microsoft.com/dotnet/runtime:10.0
ENV POWERSHELL_TELEMETRY_OPTOUT=1
COPY --from=pode /usr/share/powershell /usr/share/powershell
COPY --from=pode /usr/local/share/powershell /usr/local/share/powershell
RUN ln -s /usr/share/powershell/pwsh /usr/bin/pwsh

# copy over the local files to the container
COPY . /usr/src/app/

# expose the port
EXPOSE 8085

# run the server
CMD [ "pwsh", "-c", "cd /usr/src/app; ./server.ps1" ]
```

The Pode image includes the .NET SDK, which isn't needed to run a server. Using the .NET runtime image instead makes the final image much smaller, and keeps it within the [image size limit](https://dockhold.eu/docs/concepts/dockerfiles) for free Dockhold accounts.

!!! note
    The .NET version of the runtime image needs to match the version in the Pode image, which is currently .NET 10.0.

You can test this locally by building the image, and setting the `PORT` yourself:

```powershell
docker build --platform linux/amd64 -t pode/example .
docker run -p 5000:5000 -e PORT=5000 pode/example
```

Now try navigating to `http://localhost:5000`, and you should see the "Hello, world!" response.

## Deploy

### GitHub

First, push your `server.ps1` and `Dockerfile` to the root of a GitHub repository.

Next, open the [deploy page](https://app.dockhold.eu/new?ref=oss-pode) in Dockhold, connect your GitHub account, and select your repository. Once the build has finished, your server will be available at `https://<app-name>.dockhold.app`.

After this, every push to your main branch will deploy the new version of your server.

### Local Directory

If your server isn't in a GitHub repository, you can deploy it from its directory instead. First, login to Dockhold:

```powershell
npx dockhold login
```

Then, deploy your server:

```powershell
npx dockhold deploy
```

This will return the URL of your server once it's running. To deploy a new version, run the same command again from the same directory.

## Useful Links

* [Dockerfiles and dockhold.json \| Dockhold](https://dockhold.eu/docs/concepts/dockerfiles)
* [Environment Variables & Secrets \| Dockhold](https://dockhold.eu/docs/concepts/environment-variables)
* [Deploy from your Computer \| Dockhold](https://dockhold.eu/docs/concepts/deploy-from-your-computer)
