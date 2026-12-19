# Docker

Pode has a Docker image that you can use to host your server, for instructions on pulling these images you can [look here](../../Installation).

The images use .NET SDK 10.0 with PowerShell v7.6 bundled, on either an Ubuntu Resolute (default), Alpine 3.23, or ARM32 image.

## Server

The Dockerfiles below run a server script called `server.ps1`, which should be in the same directory as your Dockerfile. A simple example of this script could be as follows:

```powershell
Start-PodeServer {
    # listen on all addresses, so the server can be reached from outside of the container
    Add-PodeEndpoint -Address 0.0.0.0 -Port 8085 -Protocol Http

    Add-PodeRoute -Method Get -Path '/' -ScriptBlock {
        Write-PodeTextResponse -Value 'Hello, world!'
    }
}
```

## Images

### Default

The default Pode image is an Ubuntu Resolute image, and Pode installed. An example of using this image in your Dockerfile could be as follows:

```dockerfile
# pull down the pode image
FROM badgerati/pode:latest

# or use the following for GitHub
# FROM docker.pkg.github.com/badgerati/pode/pode:latest

# copy over the local files to the container
COPY . /usr/src/app/

# expose the port
EXPOSE 8085

# run the server
CMD [ "pwsh", "-c", "cd /usr/src/app; ./server.ps1" ]
```

### Alpine

Pode also has an image for Alpine 3.23, an example of using this image in your Dockerfile could be as follows:

```dockerfile
# pull down the pode image
FROM badgerati/pode:latest-alpine

# or use the following for GitHub
# FROM docker.pkg.github.com/badgerati/pode/pode:latest-alpine

# copy over the local files to the container
COPY . /usr/src/app/

# expose the port
EXPOSE 8085

# run the server
CMD [ "pwsh", "-c", "cd /usr/src/app; ./server.ps1" ]
```

### ARM32

Pode also has an image for ARM32, meaning you can run Pode on Raspberry Pis. An example of using this image in your Dockerfile could be as follows:

```dockerfile
# pull down the pode image
FROM badgerati/pode:latest-arm32

# or use the following for GitHub
# FROM docker.pkg.github.com/badgerati/pode/pode:latest-arm32

# copy over the local files to the container
COPY . /usr/src/app/

# expose the port
EXPOSE 8085

# run the server
CMD [ "pwsh", "-c", "cd /usr/src/app; ./server.ps1" ]
```

## Build and Run

To build and run the above Dockerfiles, you can use the following commands:

```bash
docker build -t pode/example .
docker run -p 8085:8085 -d pode/example
```

Now try navigating to `http://localhost:8085` (or calling `curl http://localhost:8085`) and you should be greeted with a "Hello, world!" page.

!!! warning
    The ARM32 images will likely only work on Raspberry Pis, or an Operating System that supports ARM.
