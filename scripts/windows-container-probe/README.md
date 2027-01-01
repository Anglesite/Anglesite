# Windows container probe

This program opens a large site on Windows in the same way as the app will ([#569](https://github.com/Anglesite/Anglesite/issues/569)): through `LocalContainerSiteRuntime`, with `WslContainerControl` for [WSL containers](https://learn.microsoft.com/windows/wsl/wsl-container). It checks what an owner does, and measures it. `swift test` can't do this, because only some of GitHub's Windows machines can run a virtual machine.

## What it does

1. It makes a site from the app's template, with 1,900 made-up posts and 2 GB of made-up photos.
2. It opens the site. The first time, this also gets the container image.
3. It changes nine posts on Windows, and measures the time until each change is on its page.
4. It makes a commit in a second copy of the site, as a teammate would, and pulls it while the site is open.
5. It runs commands in the container: with an environment, with a cancel, and with input.
6. It builds the site and runs the safety check that comes before each publish. Then it puts a made-up key into a page, which must stop the check.
7. It closes the site, pulls one more commit, and opens the site again. The copy of the site is still on its disk, and must have the new commit.

## Results

On GitHub's `windows-2025` machine (4 processors, 16 GB), January 1, 2027:

| Step | Result of five runs |
| --- | --- |
| Get the container image (only once) | 22 to 34 s |
| First open, without the image | 61 to 126 s |
| Second open, with a commit that came in between | 13 to 21 s |
| An edit on the page, middle of 9 | 1.9 to 2.7 s |
| An edit on the page, slowest | 3.3 s |
| A teammate's commit on the page, after the pull | 3.3 to 5.8 s |
| Build the site | 107 to 227 s |
| Safety check | passes a good site in 2 to 5 s, stops a made-up key |
| Memory in use in Linux | 1.1 to 1.2 GB |
| Disk | 8.8 GB |

The goal for an edit is less than 2 seconds, and this misses it by up to 0.7 seconds on the slower machines. Most of the time is Astro's own: the app needs about 0.5 seconds to see a change and to copy it into the container.

## Open fault

On January 1, 2027, one close of a site in 85 never came to its end, and one start in a test that did the same again and again. Each was a request of `URLSession` to the container that had no end, not even at its time limit, and no thread was waiting for it. So the app asks the container with a small client of its own on Windows (`LocalHTTP`). If the probe writes nothing for four minutes, `run.ps1` shows where each of its threads is, and fails.

## Run it

On GitHub: start the `Windows container` workflow. The results are on the run's page.

On a PC with Windows 11: you need [WSL](https://learn.microsoft.com/windows/wsl/install) 2.9.3 or later (`wsl --update`), [Swift 6.4+](https://www.swift.org/install/windows/), [Git for Windows](https://gitforwindows.org), and 20 GB of free space.

```powershell
git config --global core.longpaths true
scripts\windows-container-probe\run.ps1 -Work C:\anglesite-probe
```

Delete the folder when you finish.

## What it does not show

- GitHub's machine has Windows Server 2025, not Windows 11, and it has a fast disk. An old laptop is slower.
- It starts with an installed WSL. It does not test the first setup of a PC.
- The photos have random bytes after a small picture. Git and the disk see 2 GB, but the browser does not decode large pictures.
- An edit in the app's own editor is not in this test. Saving one into the site's history needs a part that is not on Windows yet.

## Packages

| Package | License | Use |
| --- | --- | --- |
| [Microsoft.WSL.Containers](https://www.nuget.org/packages/Microsoft.WSL.Containers) 3.0.5 | MIT | The API. `packaging/windows/get-wslc-sdk.ps1` downloads it and checks its checksum. It is not in this repository. |
