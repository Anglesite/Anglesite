# Windows container proof

This program answers one question for the Windows app ([#569](https://github.com/Anglesite/Anglesite/issues/569)): can a preview run on a Windows PC, in the same container image that the Mac and Linux apps use, and is it fast enough for a large site?

It calls Microsoft's API for [WSL containers](https://learn.microsoft.com/windows/wsl/wsl-container) from Swift. It is not part of the app. The app's own version of this code comes later, with tests.

## What it does

1. It makes a site from the app's template, with 1,900 made-up posts and 2 GB of made-up photos.
2. It starts a virtual machine and gets the container image.
3. It opens the site the first time: it copies the site into the container, starts Astro and the MCP server, and waits for the home page.
4. It changes nine posts on Windows, and measures the time until each change is on its page.
5. It stops the virtual machine, and opens the site a second time. The copy of the site is still on the container's disk.

## Results

Three runs on GitHub's `windows-2025` machine (4 processors, 16 GB of memory), January 1, 2027:

| Step | Limit | Result |
| --- | --- | --- |
| Get the container image, one time | | 29 to 35 seconds |
| First open | 5 minutes | 86 to 134 seconds |
| Later opens | 30 seconds | 10 to 16 seconds |
| An edit on the page, the middle one | 2 seconds | 1.4 to 2.1 seconds |
| An edit on the page, the slowest one | | 2.4 seconds |
| Memory that Windows gave away | | up to 3.7 GB |
| Space for the container | | 6.8 GB |

The edit is near its limit. The change is in the container after 0.1 seconds, and the rest of the time is Astro's own. Astro waits 0.5 seconds before it saves changed posts. The run with the edits above 2 seconds asked Astro for the page 30 times a second, which slowed it. The run after it asked 10 times a second, and its slowest edit was 1.5 seconds.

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
