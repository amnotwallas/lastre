# Lastre

![Lastre storage analyzer, with a Mac mini beneath a pixel storage map](design/banner-lastre-mac-v2.jpg)

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-202222?style=flat-square)
![Built with SwiftUI](https://img.shields.io/badge/SwiftUI-087f83?style=flat-square)

Lastre shows what's taking up space on your Mac. Explore your startup disk, see how much individual folders use, and review what to move to the Trash.

[Quickstart](#quickstart) · [Features](#features) · [Tests](#tests)

## Quickstart

Open [Lastre.xcodeproj](Lastre.xcodeproj), select the **Lastre** scheme, and run it in Xcode. From **Home**, click **Analyze Storage**.

<details>
<summary>Build and open from the terminal</summary>

```sh
xcodebuild -project Lastre.xcodeproj -scheme Lastre -configuration Release -derivedDataPath build build
open build/Build/Products/Release/Lastre.app
```

</details>

## Features

| View | What you can do |
| --- | --- |
| **Home** | Explore apps, projects, caches, local models, and downloads on an interactive map. Switch to **Scanned** to zoom in on measured storage. |
| **Clean** | Review Node dependencies, Python environments, and recognized caches. Check the paths and effects before moving items to the Trash. |
| **AI Models** | Find models from Ollama, LM Studio, or Hugging Face in **Clean**. Inspect their estimated sizes and locate them in Finder. |
| **Apps** | Review app bundles and associated files. Personal data and preferences require explicit selection. |
| **System** | Check free space, memory pressure, and CPU use. Review stale Xcode module caches when eligible. |

![Lastre’s Clean view with a color-coded storage map and the node_modules inspector, using sample data](design/ui-preview.png)

> [!TIP]
> Press **⌘K** to jump between views. Scans run on demand and their results stay on your Mac.

## Tests

Run `Tests/verify.sh` for filesystem checks with temporary fixtures. See the [verification notes](Tests/VERIFICATION.md) for native window tests and the Mac mini baseline.
