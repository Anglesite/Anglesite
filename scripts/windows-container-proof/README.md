# Windows container proof

This program answers one question for the Windows app ([#569](https://github.com/Anglesite/Anglesite/issues/569)): can a preview run on a Windows PC, in the same container image that the Mac and Linux apps use, and is it fast enough for a large site?

It calls Microsoft's API for [WSL containers](https://learn.microsoft.com/windows/wsl/wsl-container) from Swift. It is not part of the app. The app's own version of this code comes later, with tests.

## What it does

1. It makes a site from the app's template, with 1,900 made-up posts and 2 GB of made-up photos.
2. It starts a virtual machine and gets the container image.
3. It opens the site the first time: it copies the site into the container, starts Astro and the MCP server, and waits for the home page.
4. It changes nine posts on Windows, and measures the time until each change is on its page.
5. It stops the virtual machine, and opens the site a second time. The copy of the site is still on the container's disk.

## Limits

| Step | Limit |
| --- | --- |
| First open, without the download of the image | 5 minutes |
| Later opens | 30 seconds |
| An edit on the page | 2 seconds |

## Run it

On GitHub: start the `Windows container proof` workflow. The results are on the run's page.

On a PC with Windows 11: you need [WSL](https://learn.microsoft.com/windows/wsl/install) 2.9.3 or later (`wsl --update`), [Swift 6.4+](https://www.swift.org/install/windows/), [Git for Windows](https://gitforwindows.org), and 20 GB of free space.

```powershell
git config --global core.longpaths true
scripts\windows-container-proof\run.ps1 -Work C:\anglesite-proof
```

Delete the folder when you finish.

## What it does not show

- GitHub's machine has Windows Server 2025, not Windows 11, and it has a fast disk. An old laptop is slower.
- It starts with an installed WSL. It does not test the first setup of a PC.
- The photos have random bytes after a small picture. Git and the disk see 2 GB, but the browser does not decode large pictures.

## Packages

| Package | License | Use |
| --- | --- | --- |
| [Microsoft.WSL.Containers](https://www.nuget.org/packages/Microsoft.WSL.Containers) 3.0.5 | MIT | The API. `run.ps1` downloads it and checks its checksum. |
