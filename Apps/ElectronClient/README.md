# Sloppy for Electron

The desktop client in this directory bundles the React app from `Dashboard/`. The connection window, Work layout, project inspector, chat composer and settings use desktop-specific views and styles. [SCREENS.md](SCREENS.md) tracks the screens, intermediate states and transitions used for the visual review.

## Run locally

Use Node.js 22.12 or newer. Building the Relay helper on macOS and Linux requires Swift 6.2 or newer. The Mac helpers target macOS 15 or newer. From the repository root, run

```sh
npm ci --prefix Dashboard
npm ci --prefix Apps/ElectronClient
npm start --prefix Apps/ElectronClient
```

The first build resolves Swift dependencies, bundles the renderer into `Apps/ElectronClient/dashboard/` and builds the helpers into `Apps/ElectronClient/bin/`. To rebuild just the renderer, run `npm run build --prefix Apps/ElectronClient`.

## Connect

- **Connect to Sloppy → Sign in to Console** uses a device code in the system browser. The picker shows all visible personal and shared instances with their binding status. Select an active instance and request access if needed. After an owner approves the device, refresh the list and confirm the server fingerprint or paste the Console connection link. The app checks the selected host before switching workspaces. Console sessions and Relay device credentials use Electron's protected storage. A saved device requires an available operating-system key store.
- **Connect to a self-hosted server** accepts a local Core address such as `http://127.0.0.1:25101` or a remote HTTPS address. A separate Core can run via `sloppy run --no-gui`. A self-hosted login and a Console session are independent. Core controls which login methods and settings are available.
- **Set up a local backend** on macOS uses the same installer implementation as ClientNative. Download and installation start on explicit action. Closing the app stops a backend that it launched.
- To switch instances, use the bottom-left **Instances** menu. **Connection → Change Server** also works with Command/Ctrl+Shift+K. A self-hosted server has its own renderer storage. Relay workspaces are scoped by account and instance. Use **Settings → Remote** for linked instances, devices and pairing.
- **Browse** opens a separate browser window. Web content runs in isolated views without the desktop IPC bridge. General settings control search, link handling, zoom and macOS window behavior. Some provider flows that require a browser popup may need the server-hosted Dashboard.

## Check the client

Run these commands after building the renderer and helpers. Electron UI checks need a graphical desktop and the Playwright dependency from Dashboard.

```sh
npm test --prefix Apps/ElectronClient
swift test --package-path Apps/ElectronClient/Bridge -j 4
npm run test:desktop --prefix Apps/ElectronClient
npm run test:connection --prefix Apps/ElectronClient
SLOPPY_TEST_CORE=/absolute/path/to/sloppy npm run test:identity --prefix Apps/ElectronClient
```

The tests use temporary profiles and loopback servers. The identity test starts its own Core and verifies the process ID before creating test users. The desktop and connection suites use fixtures for external services, devices, writes and updates. Swift's debug tests exercise a signed grant and HTTP and stream frames over a pair of local TLS peers. A live, approved Console account remains a separate integration check.

For a narrower check, append `-- --settings` or `-- --navigation` to the desktop test command. Set `SLOPPY_TEST_EXECUTABLE` to the absolute path of a packaged executable to test the app bundle.

## Visual review

[Download the offline storyboard](../docs/storyboards/sloppy-electron-review.zip) and open `Sloppy Electron/index.html` after extracting the archive. It includes 293 Electron screenshots, 55 ClientNative references and 12 walkthroughs. Start with screens 01 and 02 for the import prompt and Work, or choose the Console walkthrough to follow sign-in and instance switching.

### Rebuild the storyboard

Set `SLOPPY_SCREENSHOTS` to a directory to record numbered PNGs from the Electron scenarios. Additional project, agent, browser and device states in the full review were captured on a temporary demo workspace. Include such captures in the same folder using names like `45-kanban.png`. Use disposable data for captures, including expiring pairing codes and configuration fields.

```sh
npm run storyboard --prefix Apps/ElectronClient -- /absolute/path/to/screens /absolute/path/to/native
```

The command writes `index.html` in the screenshot folder, copies matching `mac-*.png` references to its `clientnative/` subdirectory and reports missing checked captures. The reference argument is optional. The result works offline. Use the list, arrow keys or transition links to navigate, and choose a side-by-side or slider comparison when a matching native reference exists.

## Package locally

```sh
npm run package --prefix Apps/ElectronClient
```

The host-platform app is created in `Apps/ElectronClient/out/`. Set `ELECTRON_ZIP_DIR` to a directory containing the matching official Electron ZIP to package from a local download. The Mac output is for local use. Release signing, notarization and distribution are separate steps.

Client update checks are manual. They look for stable GitHub releases containing a matching `Sloppy-Electron-<platform>-<arch>` archive, optionally suffixed with the release version, and open the project releases page on request. The client never installs a Core archive as a desktop update.
